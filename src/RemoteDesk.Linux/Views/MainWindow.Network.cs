using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Net.Http;
using System.Text.Json;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Media;
using Avalonia.Threading;

namespace RemoteDesk.Linux.Views;

internal sealed record EasyTierPeerViewModel(
    EasyTierPeerInfo Peer,
    string DisplayHostname,
    string DisplayVirtualIpv4,
    string ConnectionType,
    string ConnectionTone,
    string LatencyText,
    string ProtocolText,
    bool IsSelf,
    bool CanAddAsDevice,
    bool IsAlreadyAdded,
    string? ExistingDeviceUniqueKey,
    string? ExistingDeviceName)
{
    public IBrush ToneBackground => ResolveToneBrush(ConnectionTone switch
    {
        "Self" => "AccentSoft",
        "P2P" => "ReadySoft",
        "Relay" => "WarningSoft",
        _ => "SurfaceSubtle",
    });

    public IBrush ToneForeground => ResolveToneBrush(ConnectionTone switch
    {
        "Self" => "Accent",
        "P2P" => "Ready",
        "Relay" => "Warning",
        _ => "Muted",
    });

    private static IBrush ResolveToneBrush(string key)
    {
        if (Application.Current?.TryFindResource(key, out var res) == true && res is IBrush brush)
            return brush;
        return Brushes.Gray;
    }

    public static EasyTierPeerViewModel FromPeer(
        EasyTierPeerInfo peer,
        bool isSelf,
        PeerClassification classification)
    {
        var hostname = string.IsNullOrWhiteSpace(peer.Hostname) ? "未命名节点" : peer.Hostname;
        var isRelayOnly = EasyTierManager.IsRelayOnlyPeer(peer);
        var ipv4 = !string.IsNullOrWhiteSpace(peer.VirtualIpv4)
            ? peer.VirtualIpv4
            : isRelayOnly
                ? "中继节点（无虚拟 IP）"
                : "等待分配 IP";
        var tone = isSelf
            ? "Self"
            : peer.ConnectionType == EasyTierManager.ConnectionTypeP2P
                ? "P2P"
                : peer.ConnectionType == EasyTierManager.ConnectionTypeRelay
                    ? "Relay"
                    : "Unknown";
        var effectiveConnType = isSelf ? EasyTierManager.ConnectionTypeSelf : peer.ConnectionType;
        var latency = peer.LatencyMs is { } ms ? $"{ms:0.#} ms" : "--";
        var protocol = string.IsNullOrWhiteSpace(peer.Protocol) ? "--" : peer.Protocol.ToUpperInvariant();
        var canAdd = classification.State == PeerAddState.CanAdd;
        var isAlreadyAdded = classification.State is PeerAddState.AlreadySynced or PeerAddState.AlreadyLocal;

        return new EasyTierPeerViewModel(
            peer,
            hostname,
            ipv4,
            effectiveConnType,
            tone,
            latency,
            protocol,
            isSelf,
            canAdd,
            isAlreadyAdded,
            classification.ExistingDeviceUniqueKey,
            classification.ExistingDeviceName);
    }
}

public partial class MainWindow
{
    private readonly SyncApiClient syncApiClient = new();
    private readonly AutoPairOrchestrator autoPairOrchestrator = new();
    private readonly DispatcherTimer accountSyncTimer = new() { Interval = TimeSpan.FromSeconds(20) };
    private readonly ObservableCollection<EasyTierPeerViewModel> easyTierPeers = [];

    private IReadOnlyList<SyncedDeviceInfo> syncedDevices = [];
    private long syncMutationVersion;
    private IReadOnlyList<EasyTierPeerInfo> lastRawPeers = [];
    private CancellationTokenSource? easyTierQueryCts;
    private bool isRegisterMode;
    private bool isAccountBusy;
    private bool isSilentBootstrapRunning;
    private bool wasAccountLoggedIn;
    private bool isSyncingEasyTierForm;
    private string? currentEasyTierVirtualIpv4;

    private void InitializeAccount()
    {
        EnsureLocalDeviceKeyPersisted();
        accountSyncTimer.Tick += async (_, _) => await SafeBackgroundSyncTickAsync();

        var savedAccount = settings.Account;
        if (!string.IsNullOrWhiteSpace(savedAccount?.ServerUrl))
        {
            SyncServerUrlInput.Text = savedAccount.ServerUrl;
        }
        else if (!string.IsNullOrWhiteSpace(settings.EasyTier?.PeerUrl) &&
                 Uri.TryCreate(settings.EasyTier.PeerUrl, UriKind.Absolute, out var peerUri) &&
                 !string.IsNullOrWhiteSpace(peerUri.Host))
        {
            SyncServerUrlInput.Text = $"https://{peerUri.Host}:11020";
        }

        if (!string.IsNullOrWhiteSpace(savedAccount?.Username))
            SyncUsernameInput.Text = savedAccount.Username;

        RefreshAccountUi();
        ReconcileLocalPeerHost();
    }

    private void InitializeNetwork()
    {
        EasyTierPeersList.ItemsSource = easyTierPeers;
        SyncEasyTierFormFromSettings();
    }

    private string EnsureLocalDeviceKeyPersisted()
    {
        if (!string.IsNullOrWhiteSpace(settings.LocalDeviceKey))
            return settings.LocalDeviceKey;

        var key = $"dev-{Guid.NewGuid().ToString("N")[..16]}";
        try
        {
            SaveSettings(settings with { LocalDeviceKey = key });
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
        }
        return key;
    }

    private bool IsAccountLoggedIn() =>
        settings.Account is { ServerUrl.Length: > 0, ProtectedSessionToken.Length: > 0, UserId.Length: > 0 };

    private async Task TryAutoSyncOnLaunchAsync()
    {
        if (!IsAccountLoggedIn())
        {
            await RefreshDaemonAndEasyTierAsync();
            return;
        }

        accountSyncTimer.Start();
        await SyncWithServerAndApplyAsync(userInitiated: false);
        _ = EnsureRequiredEnginesSilentlyAsync();
    }

    private void SelectAccountLoginModeClicked(object? sender, RoutedEventArgs e)
    {
        isRegisterMode = false;
        AccountModeLoginBtn.Tag = "Selected";
        AccountModeRegisterBtn.Tag = null;
        SyncInviteCodePanel.IsVisible = false;
        SyncAuthSubmitButton.Content = "登录并自动组网";
        SyncAccountFeedback.IsVisible = false;
    }

    private void SelectAccountRegisterModeClicked(object? sender, RoutedEventArgs e)
    {
        isRegisterMode = true;
        AccountModeLoginBtn.Tag = null;
        AccountModeRegisterBtn.Tag = "Selected";
        SyncInviteCodePanel.IsVisible = true;
        SyncAuthSubmitButton.Content = "注册并自动组网";
        SyncAccountFeedback.IsVisible = false;
    }

    private async void SyncAuthSubmitClicked(object? sender, RoutedEventArgs e)
    {
        if (isAccountBusy)
            return;

        var rawServerUrl = (SyncServerUrlInput.Text ?? "").Trim();
        var username = (SyncUsernameInput.Text ?? "").Trim();
        var password = SyncPasswordBox.Text ?? "";
        var inviteCode = (SyncInviteCodeInput.Text ?? "").Trim();

        if (string.IsNullOrWhiteSpace(username))
        {
            ShowSyncFeedback("请输入账号用户名。", warning: true);
            SyncUsernameInput.Focus();
            return;
        }
        if (string.IsNullOrEmpty(password))
        {
            ShowSyncFeedback("请输入账号密码。", warning: true);
            SyncPasswordBox.Focus();
            return;
        }
        if (isRegisterMode && string.IsNullOrWhiteSpace(inviteCode))
        {
            ShowSyncFeedback("邀请码注册模式下必须填写服务器邀请码。", warning: true);
            SyncInviteCodeInput.Focus();
            return;
        }

        isAccountBusy = true;
        SyncAuthSubmitButton.IsEnabled = false;
        ResetTlsTrustButton.IsVisible = false;

        try
        {
            var normalizedUrl = SyncApiClient.NormalizeServerUrl(rawServerUrl);
            var existingThumb = string.Equals(settings.Account?.ServerUrl, normalizedUrl, StringComparison.OrdinalIgnoreCase)
                ? settings.Account?.ServerCertThumbprint
                : null;
            var allowTofu = string.IsNullOrEmpty(existingThumb);

            ShowSyncFeedback(isRegisterMode ? "正在注册账号并分配隔离虚拟网络…" : "正在登录并拉取虚拟组网配置…", warning: false);

            var auth = isRegisterMode
                ? await syncApiClient.RegisterAsync(normalizedUrl, username, password, inviteCode, existingThumb, allowTofu)
                : await syncApiClient.LoginAsync(normalizedUrl, username, password, existingThumb, allowTofu);

            var protectedMesh = auth.MeshConfig with
            {
                NetworkSecret = SecretProtector.ProtectCurrentUser(auth.MeshConfig.NetworkSecret),
                AgentAuthKey = SecretProtector.ProtectCurrentUser(auth.MeshConfig.AgentAuthKey),
            };

            var account = new AccountSettings
            {
                ServerUrl = normalizedUrl,
                ServerCertThumbprint = auth.ObservedCertThumbprint ?? existingThumb,
                UserId = auth.User.Id,
                Username = auth.User.Username,
                ProtectedSessionToken = SecretProtector.ProtectCurrentUser(auth.Token),
                MeshConfig = protectedMesh,
                AssignedVirtualIpv4 = null,
                AutoSyncEnabled = true,
            };

            var autoMesh = new EasyTierConfig
            {
                Enabled = true,
                PeerUrl = auth.MeshConfig.PeerUrl,
                FallbackPeerUrl = string.IsNullOrWhiteSpace(auth.MeshConfig.FallbackWsUrl) ? null : auth.MeshConfig.FallbackWsUrl.Trim(),
                NetworkName = auth.MeshConfig.NetworkName,
                NetworkSecret = auth.MeshConfig.NetworkSecret,
                AutoAssignIpv4 = true,
                VirtualIpv4 = null,
                EnableRelayFallback = true,
                AutoStartWithApp = true,
            };

            SaveSettings(settings with
            {
                Account = account,
                EasyTier = autoMesh,
                HostModeEnabled = true,
            });

            SyncPasswordBox.Text = "";
            SyncInviteCodeInput.Text = "";

            accountSyncTimer.Start();
            await SyncWithServerAndApplyAsync(userInitiated: true);
            RefreshAccountUi();
            SyncEasyTierFormFromSettings();
            await RefreshHostStatusAsync();
            ShowSyncFeedback($"已登录账号 {auth.User.Username}，已自动同步虚拟网络与设备列表。", warning: false);
            ShowStatus($"已登录 {auth.User.Username} 并自动完成跨网组网配置。");

            _ = EnsureRequiredEnginesSilentlyAsync();
        }
        catch (SyncCertificateMismatchException certErr)
        {
            ResetTlsTrustButton.IsVisible = true;
            ShowSyncFeedback(certErr.Message, warning: true);
        }
        catch (SyncApiException apiErr)
        {
            ShowSyncFeedback(apiErr.Message, warning: true);
        }
        catch (Exception error) when (error is ArgumentException or HttpRequestException or IOException or InvalidDataException or TaskCanceledException)
        {
            ShowSyncFeedback($"连接同步服务器失败：{error.Message}", warning: true);
        }
        finally
        {
            isAccountBusy = false;
            SyncAuthSubmitButton.IsEnabled = true;
        }
    }

    private void ResetTlsTrustClicked(object? sender, RoutedEventArgs e)
    {
        if (settings.Account is { } acc)
            SaveSettings(settings with { Account = acc with { ServerCertThumbprint = null } });
        ResetTlsTrustButton.IsVisible = false;
        ShowSyncFeedback("已重置旧服务器 TLS 指纹信任，请重新点击登录。", warning: false);
    }

    private async void SyncNowClicked(object? sender, RoutedEventArgs e)
    {
        await SyncWithServerAndApplyAsync(userInitiated: true);
    }

    private async void LogoutAccountClicked(object? sender, RoutedEventArgs e)
    {
        accountSyncTimer.Stop();
        var acc = settings.Account;
        if (acc is not null && SecretProtector.TryUnprotect(acc.ProtectedSessionToken, out var token) && !string.IsNullOrEmpty(token))
        {
            try { await syncApiClient.LogoutAsync(acc.ServerUrl, token, acc.ServerCertThumbprint); } catch { }
        }

        syncedDevices = [];
        SaveSettings(settings with
        {
            Account = acc is null
                ? null
                : new AccountSettings
                {
                    ServerUrl = acc.ServerUrl,
                    ServerCertThumbprint = acc.ServerCertThumbprint,
                    Username = acc.Username,
                },
        });

        await PushConfigToDaemonIfRunningAsync();
        ReconcileLocalPeerHost();
        RefreshAccountUi();
        RefreshDevices(0);
        ShowStatus("已退出当前同步账号。");
    }

    private async Task SafeBackgroundSyncTickAsync()
    {
        if (!IsAccountLoggedIn() || isAccountBusy)
            return;

        try
        {
            await SyncWithServerAndApplyAsync(userInitiated: false);
        }
        catch
        {
        }
    }

    private async Task SyncWithServerAndApplyAsync(bool userInitiated)
    {
        if (!IsAccountLoggedIn() || settings.Account is not { } acc)
            return;

        if (!SecretProtector.TryUnprotect(acc.ProtectedSessionToken, out var token) || string.IsNullOrEmpty(token))
            return;

        var startMutationVersion = syncMutationVersion;
        try
        {
            var profile = await syncApiClient.GetProfileAsync(acc.ServerUrl, token, acc.ServerCertThumbprint);
            var net = HostServiceManager.GetLocalNetworkInfo();
            var gpus = HostServiceManager.DetectGpuEncoders();
            var sunshineExe = ResolveSunshineExecutable();
            var hostStatus = HostServiceManager.GetHostStatus(sunshineExe);
            var deviceKey = EnsureLocalDeviceKeyPersisted();
            var localName = GetEffectiveLocalDeviceName();

            var checkinReq = new SyncCheckinRequest(
                DeviceKey: deviceKey,
                Name: localName,
                Hostname: net.HostName,
                LanIpv4: net.IPv4Addresses.FirstOrDefault(),
                LanIpv6: net.IPv6Addresses.FirstOrDefault(),
                SunshineReady: hostStatus.SunshineInstalled && hostStatus.SunshineRunning,
                SunshinePort: SunshineManager.DefaultStreamPort,
                AgentPort: AgentIpcConstants.DefaultAgentPort,
                SecurityPinRequired: settings.SecurityPinRequired,
                GpuEncoder: gpus.FirstOrDefault()?.EncoderName,
                OsVersion: AgentIpcConstants.GetOsVersionDisplay(),
                Controllable: true,
                DeviceRole: "host");

            var checkin = await syncApiClient.CheckinDeviceAsync(
                acc.ServerUrl, token, checkinReq, acc.ServerCertThumbprint);

            var protectedMesh = profile.MeshConfig with
            {
                NetworkSecret = SecretProtector.ProtectCurrentUser(profile.MeshConfig.NetworkSecret),
                AgentAuthKey = SecretProtector.ProtectCurrentUser(profile.MeshConfig.AgentAuthKey),
            };

            var assignedIp = checkin.Device.VirtualIpv4;
            var updatedAccount = acc with
            {
                Username = profile.User.Username,
                MeshConfig = protectedMesh,
                AssignedVirtualIpv4 = assignedIp,
            };

            var updatedEasyTier = new EasyTierConfig
            {
                Enabled = true,
                PeerUrl = profile.MeshConfig.PeerUrl,
                FallbackPeerUrl = string.IsNullOrWhiteSpace(profile.MeshConfig.FallbackWsUrl) ? null : profile.MeshConfig.FallbackWsUrl.Trim(),
                NetworkName = profile.MeshConfig.NetworkName,
                NetworkSecret = profile.MeshConfig.NetworkSecret,
                AutoAssignIpv4 = string.IsNullOrWhiteSpace(assignedIp),
                VirtualIpv4 = string.IsNullOrWhiteSpace(assignedIp) ? null : $"{assignedIp}/24",
                EnableRelayFallback = true,
                AutoStartWithApp = true,
            };

            var adoptedLocalName = settings.LocalDeviceName;
            if (string.IsNullOrWhiteSpace(adoptedLocalName) &&
                !string.IsNullOrWhiteSpace(checkin.Device.Name) &&
                !string.Equals(checkin.Device.Name.Trim(), net.HostName, StringComparison.OrdinalIgnoreCase))
            {
                adoptedLocalName = checkin.Device.Name.Trim();
            }

            if (syncMutationVersion == startMutationVersion)
                syncedDevices = checkin.Devices;
            SaveSettings(settings with
            {
                Account = updatedAccount,
                EasyTier = updatedEasyTier,
                LocalDeviceName = adoptedLocalName,
            });

            await PushConfigToDaemonOrApplyLocallyAsync(autoStartMesh: true);
            ReconcileLocalPeerHost();
            RefreshAccountUi();
            SyncEasyTierFormFromSettings();

            var selectedKey = SelectedListItem?.UniqueKey;
            RefreshDevices(DeviceList.SelectedIndex, selectedKey, preserveTransientUi: !userInitiated);
            await RefreshEasyTierStatusAsync();

            if (userInitiated)
            {
                ShowSyncFeedback($"同步成功：本机已分配固定虚拟 IP {assignedIp}，共发现 {syncedDevices.Count} 台同账号设备。", warning: false);
                ShowStatus($"账号设备已同步（虚拟 IP：{assignedIp}）。");
            }
        }
        catch (SyncApiException apiErr) when (apiErr.StatusCode == 401)
        {
            accountSyncTimer.Stop();
            ShowSyncFeedback("账号会话已过期，请重新登录。", warning: true);
            if (userInitiated)
                ShowStatus("账号登录状态已过期，请在「网络节点」重新登录。", warning: true);
        }
        catch (Exception ex) when (ex is SyncApiException or SyncCertificateMismatchException or HttpRequestException or TaskCanceledException or IOException or JsonException)
        {
            if (userInitiated)
                ShowSyncFeedback($"同步失败：{ex.Message}", warning: true);
        }
    }

    private async Task EnsureRequiredEnginesSilentlyAsync()
    {
        if (isSilentBootstrapRunning)
            return;

        isSilentBootstrapRunning = true;
        try
        {
            var needEasyTier = ResolveEasyTierExecutable() is null;
            var needSunshine = settings.HostModeEnabled && ResolveSunshineExecutable() is null;
            if (!needEasyTier && !needSunshine)
                return;

            var installedAny = false;
            if (needEasyTier)
            {
                try
                {
                    await engineManager.InstallFromGitHubAsync(EngineKind.EasyTier, settings.DownloadMirrorPrefix);
                    installedAny = true;
                }
                catch { }
            }

            if (needSunshine)
            {
                try
                {
                    await engineManager.InstallFromGitHubAsync(EngineKind.Sunshine, settings.DownloadMirrorPrefix);
                    installedAny = true;
                }
                catch { }
            }

            if (installedAny)
            {
                RefreshAllEngines();
                await PushConfigToDaemonOrApplyLocallyAsync(autoStartMesh: true);
                await RefreshHostStatusAsync();
                await RefreshEasyTierStatusAsync();
            }
        }
        finally
        {
            isSilentBootstrapRunning = false;
        }
    }

    private AgentApplyConfigPayload BuildAgentConfigPayload()
    {
        var acc = settings.Account;
        string? authKey = null;
        if (!string.IsNullOrEmpty(acc?.MeshConfig?.AgentAuthKey))
            SecretProtector.TryUnprotect(acc.MeshConfig.AgentAuthKey, out authKey);

        string? sessionToken = null;
        if (!string.IsNullOrEmpty(acc?.ProtectedSessionToken))
            SecretProtector.TryUnprotect(acc.ProtectedSessionToken, out sessionToken);

        return new AgentApplyConfigPayload(
            EasyTierExecutablePath: ResolveEasyTierExecutable(),
            SunshineExecutablePath: ResolveSunshineExecutable(),
            EasyTier: settings.EasyTier,
            HostModeEnabled: settings.HostModeEnabled,
            DeviceKey: EnsureLocalDeviceKeyPersisted(),
            DeviceName: GetEffectiveLocalDeviceName(),
            AccountId: IsAccountLoggedIn() ? acc?.UserId : null,
            AgentAuthKey: authKey,
            AgentPort: AgentIpcConstants.DefaultAgentPort,
            SecurityPinRequired: settings.SecurityPinRequired,
            SecurityPinSalt: settings.SecurityPinSalt,
            SecurityPinHash: settings.SecurityPinHash,
            SyncServerUrl: IsAccountLoggedIn() ? acc?.ServerUrl : null,
            SyncServerCertThumbprint: acc?.ServerCertThumbprint,
            SyncSessionToken: sessionToken);
    }

    private async Task<bool> PushConfigToDaemonIfRunningAsync()
    {
        try
        {
            var status = await LinuxAgentIpcClient.TryGetStatusAsync();
            if (status is not { ServiceRunning: true })
                return false;

            var (ok, _, _) = await LinuxAgentIpcClient.ApplyConfigAsync(BuildAgentConfigPayload());
            return ok;
        }
        catch
        {
            return false;
        }
    }

    private async Task PushConfigToDaemonOrApplyLocallyAsync(bool autoStartMesh)
    {
        if (await PushConfigToDaemonIfRunningAsync())
            return;

        if (!autoStartMesh || settings.EasyTier is not { Enabled: true } etCfg)
            return;

        var coreExe = ResolveEasyTierExecutable();
        if (coreExe is null)
            return;

        try
        {
            var validated = EasyTierConfig.Validate(etCfg);
            if (!EasyTierManager.IsMeshRunning())
                EasyTierManager.StartMesh(coreExe, validated);
        }
        catch
        {
        }
    }

    private void RefreshAccountUi()
    {
        var loggedIn = IsAccountLoggedIn();
        var acc = settings.Account;

        AccountLoggedOutPanel.IsVisible = !loggedIn;
        AccountLoggedInPanel.IsVisible = loggedIn;

        if (loggedIn && acc is not null)
        {
            SetBadge(AccountStatusBadge, AccountStatusBadgeText, "已登录同步", "ReadySoft", "Ready");
            AccountProfileNameText.Text = acc.Username;
            AccountVirtualIpText.Text = string.IsNullOrWhiteSpace(acc.AssignedVirtualIpv4) ? "等待分配…" : acc.AssignedVirtualIpv4;
            AccountNetworkNameText.Text = acc.MeshConfig?.NetworkName ?? "--";
            AccountServerText.Text = acc.ServerUrl;

            RailAccountTitle.Text = acc.Username;
            RailAccountSubtitle.Text = string.IsNullOrWhiteSpace(acc.AssignedVirtualIpv4)
                ? "已开启云同步"
                : $"虚拟 IP {acc.AssignedVirtualIpv4}";
            RailAccountDot.Fill = ResolveBrush("Ready");
            RailAccountDot.Opacity = 1.0;

            if (loggedIn && !wasAccountLoggedIn)
                ManualEasyTierExpander.IsExpanded = false;
        }
        else
        {
            SetBadge(AccountStatusBadge, AccountStatusBadgeText, "未登录", "SurfaceSubtle", "Muted");
            RailAccountTitle.Text = "登录同步账号";
            RailAccountSubtitle.Text = "免配置自动组网";
            RailAccountDot.Fill = ResolveBrush("Muted");
            RailAccountDot.Opacity = 0.5;
        }

        wasAccountLoggedIn = loggedIn;
    }

    private void ShowSyncFeedback(string message, bool warning)
    {
        var target = IsAccountLoggedIn() ? SyncAccountFeedbackLoggedIn : SyncAccountFeedback;
        target.Text = message;
        target.Foreground = ResolveBrush(warning ? "Warning" : "Ready");
        target.IsVisible = !string.IsNullOrWhiteSpace(message);
    }

    // ==================== EASYTTER MESH ====================

    private void SyncEasyTierFormFromSettings()
    {
        isSyncingEasyTierForm = true;
        try
        {
            var cfg = settings.EasyTier ?? new EasyTierConfig();
            EasyTierPeerUrlInput.Text = cfg.PeerUrl ?? "";
            EasyTierNetworkNameInput.Text = cfg.NetworkName ?? "";
            EasyTierSecretBox.Text = cfg.NetworkSecret ?? "";
            EasyTierVirtualIpv4Input.Text = cfg.VirtualIpv4 ?? "";
            EasyTierAutoAssignToggle.IsChecked = cfg.AutoAssignIpv4;
            EasyTierAutoStartToggle.IsChecked = cfg.AutoStartWithApp;
            EasyTierVirtualIpv4Input.IsEnabled = !cfg.AutoAssignIpv4;
        }
        finally
        {
            isSyncingEasyTierForm = false;
        }
    }

    private void EasyTierAutoAssignToggled(object? sender, RoutedEventArgs e)
    {
        if (!isSyncingEasyTierForm)
            EasyTierVirtualIpv4Input.IsEnabled = !(EasyTierAutoAssignToggle.IsChecked ?? true);
    }

    private bool TryBuildAndSaveEasyTierConfig(bool enabled, out EasyTierConfig validated)
    {
        var raw = new EasyTierConfig
        {
            Enabled = enabled,
            PeerUrl = (EasyTierPeerUrlInput.Text ?? "").Trim(),
            FallbackPeerUrl = settings.EasyTier?.FallbackPeerUrl,
            NetworkName = (EasyTierNetworkNameInput.Text ?? "").Trim(),
            NetworkSecret = EasyTierSecretBox.Text ?? "",
            AutoAssignIpv4 = EasyTierAutoAssignToggle.IsChecked ?? true,
            VirtualIpv4 = (EasyTierVirtualIpv4Input.Text ?? "").Trim(),
            EnableRelayFallback = true,
            AutoStartWithApp = EasyTierAutoStartToggle.IsChecked ?? true,
        };

        try
        {
            validated = EasyTierConfig.Validate(raw);
            SaveSettings(settings with { EasyTier = validated });
            return true;
        }
        catch (ArgumentException ex)
        {
            validated = raw;
            ShowEasyTierConfigFeedback(ex.Message, warning: true);
            return false;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            validated = raw;
            ShowEasyTierConfigFeedback($"无法保存组网配置：{ex.Message}", warning: true);
            return false;
        }
    }

    private void SaveEasyTierConfigClicked(object? sender, RoutedEventArgs e)
    {
        if (!TryBuildAndSaveEasyTierConfig(enabled: true, out _))
            return;

        ShowEasyTierConfigFeedback("已保存 EasyTier 组网配置。若正在运行，请停止后重新启动以应用新参数。", warning: false);
        ShowStatus("已保存 EasyTier 跨网组网配置。");
    }

    private async void StartEasyTierClicked(object? sender, RoutedEventArgs e)
    {
        try
        {
            var coreExe = ResolveEasyTierExecutable();
            if (coreExe is null)
            {
                NavigateTo(AppPage.Engines);
                ShowStatus("尚未安装 EasyTier 引擎，请在「引擎与设置」点击「一键安装」或「导入本地包」。", warning: true);
                return;
            }

            if (!TryBuildAndSaveEasyTierConfig(enabled: true, out var validated))
                return;

            StartEasyTierButton.IsEnabled = false;

            var agentStatus = await LinuxAgentIpcClient.TryGetStatusAsync();
            if (agentStatus is { ServiceRunning: true })
            {
                await PushConfigToDaemonIfRunningAsync();
                var (ok, _, err) = await LinuxAgentIpcClient.StartEasyTierAsync();
                ShowStatus(ok ? $"守护服务已启动 EasyTier 组网（网络：{validated.NetworkName}）。" : (err ?? "守护服务启动 EasyTier 失败。"), warning: !ok);
                await Task.Delay(400);
                await RefreshEasyTierStatusAsync();
                return;
            }

            bool started;
            if (EasyTierManager.IsCurrentProcessElevated())
                started = EasyTierManager.StartMesh(coreExe, validated);
            else
                started = EasyTierManager.StartMeshElevated(coreExe, validated);

            ShowStatus(started ? $"已启动 EasyTier 组网（网络：{validated.NetworkName}）。" : "EasyTier 启动失败，请检查引擎或提权授权。", warning: !started);
            await Task.Delay(500);
            await RefreshEasyTierStatusAsync();
        }
        catch (Exception error) when (error is ArgumentException or IOException or Win32Exception or InvalidOperationException)
        {
            ShowEasyTierConfigFeedback($"启动组网失败：{error.Message}", warning: true);
            ShowStatus($"启动 EasyTier 失败：{error.Message}", warning: true);
            await RefreshEasyTierStatusAsync();
        }
        finally
        {
            StartEasyTierButton.IsEnabled = true;
        }
    }

    private async void StopEasyTierClicked(object? sender, RoutedEventArgs e)
    {
        try
        {
            var agentStatus = await LinuxAgentIpcClient.TryGetStatusAsync();
            if (agentStatus is { ServiceRunning: true })
            {
                var (ok, _, err) = await LinuxAgentIpcClient.StopEasyTierAsync();
                await RefreshEasyTierStatusAsync();
                ShowStatus(ok ? "后台守护服务已停止 EasyTier 虚拟组网。" : (err ?? "停止 EasyTier 失败。"), warning: !ok);
                return;
            }

            var stopped = EasyTierManager.StopMesh();
            await RefreshEasyTierStatusAsync();
            ShowStatus(stopped ? "已停止本机 EasyTier 虚拟组网。" : "未能完全停止 EasyTier 进程（可能需要启用守护服务停止）。", warning: !stopped);
        }
        catch (Exception error)
        {
            ShowStatus($"停止 EasyTier 失败：{error.Message}", warning: true);
        }
    }

    private async void RefreshEasyTierClicked(object? sender, RoutedEventArgs e)
    {
        await RefreshEasyTierStatusAsync();
        ShowStatus("已刷新 EasyTier 组网状态与在线节点。");
    }

    private async void CopyEasyTierIpClicked(object? sender, RoutedEventArgs e)
    {
        if (!string.IsNullOrWhiteSpace(currentEasyTierVirtualIpv4))
            await CopyTextToClipboardAsync(currentEasyTierVirtualIpv4, "虚拟 IPv4");
    }

    private void AddPeerAsDeviceClicked(object? sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: EasyTierPeerViewModel vm } && vm.CanAddAsDevice && !string.IsNullOrWhiteSpace(vm.Peer.VirtualIpv4))
            OpenAddDeviceFromPeer(vm.DisplayHostname, vm.Peer.VirtualIpv4);
    }

    private void ViewExistingPeerDeviceClicked(object? sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: EasyTierPeerViewModel vm })
            return;

        NavigateTo(AppPage.Remote);
        var items = DeviceList.ItemsSource as IList<DeviceListItem>;
        var target = items?.FirstOrDefault(i =>
            (!string.IsNullOrEmpty(vm.ExistingDeviceUniqueKey) && string.Equals(i.UniqueKey, vm.ExistingDeviceUniqueKey, StringComparison.Ordinal)) ||
            (!string.IsNullOrWhiteSpace(vm.Peer.VirtualIpv4) && string.Equals(i.HostAddress, vm.Peer.VirtualIpv4, StringComparison.OrdinalIgnoreCase)));

        if (target is not null)
        {
            DeviceList.SelectedItem = target;
            ShowStatus($"「{target.Name}」已在设备列表中，已为你定位。");
        }
    }

    private async Task TryAutoStartEasyTierOnLaunchAsync()
    {
        var agentStatus = await LinuxAgentIpcClient.TryGetStatusAsync();
        if (agentStatus is { ServiceRunning: true })
        {
            await PushConfigToDaemonIfRunningAsync();
            await RefreshEasyTierStatusAsync();
            return;
        }

        var cfg = settings.EasyTier;
        if (cfg is { AutoStartWithApp: true })
        {
            var coreExe = ResolveEasyTierExecutable();
            if (coreExe is not null && !EasyTierManager.IsMeshRunning())
            {
                var validated = EasyTierConfig.Validate(cfg);
                EasyTierManager.StartMesh(coreExe, validated);
                await Task.Delay(400);
            }
        }

        await RefreshEasyTierStatusAsync();
    }

    private async Task RefreshDaemonAndEasyTierAsync()
    {
        await RefreshDaemonServiceUiAsync();
        await RefreshEasyTierStatusAsync();
    }

    private async Task RefreshEasyTierStatusAsync()
    {
        easyTierQueryCts?.Cancel();
        easyTierQueryCts?.Dispose();
        var cts = new CancellationTokenSource();
        easyTierQueryCts = cts;

        try
        {
            var coreExe = ResolveEasyTierExecutable();
            var cfg = settings.EasyTier ?? new EasyTierConfig();

            EasyTierStatus? status = null;
            var agentStatus = await LinuxAgentIpcClient.TryGetStatusAsync(cts.Token);
            if (agentStatus is { ServiceRunning: true })
            {
                var peers = agentStatus.EasyTierPeers ?? [];
                status = new EasyTierStatus(
                    Installed: coreExe is not null,
                    Running: agentStatus.EasyTierRunning,
                    CoreExecutablePath: coreExe,
                    VirtualIpv4: agentStatus.EasyTierVirtualIpv4,
                    NetworkName: cfg.NetworkName,
                    PeerUrl: cfg.PeerUrl,
                    Peers: peers,
                    DetailMessage: agentStatus.EasyTierDetail ?? (agentStatus.EasyTierRunning ? "守护服务托管运行中" : "EasyTier 未启动"));
            }

            status ??= await EasyTierManager.QueryStatusAsync(coreExe, cfg, cts.Token);
            if (cts.Token.IsCancellationRequested)
                return;

            currentEasyTierVirtualIpv4 = status.VirtualIpv4;
            lastRawPeers = status.Peers;
            EasyTierDetailText.Text = status.DetailMessage;

            if (status.Running)
            {
                SetBadge(EasyTierStatusBadge, EasyTierStatusBadgeText,
                    string.IsNullOrWhiteSpace(status.VirtualIpv4) ? "运行中 · 等待 IP" : "已组网",
                    string.IsNullOrWhiteSpace(status.VirtualIpv4) ? "WarningSoft" : "ReadySoft",
                    string.IsNullOrWhiteSpace(status.VirtualIpv4) ? "Warning" : "Ready");
            }
            else if (status.Installed)
            {
                SetBadge(EasyTierStatusBadge, EasyTierStatusBadgeText, "已安装 · 未启动", "SurfaceSubtle", "Muted");
            }
            else
            {
                SetBadge(EasyTierStatusBadge, EasyTierStatusBadgeText, "未安装", "SurfaceSubtle", "Muted");
            }

            EasyTierVirtualIpText.Text = string.IsNullOrWhiteSpace(status.VirtualIpv4) ? "未分配" : status.VirtualIpv4;
            CopyEasyTierIpButton.IsEnabled = !string.IsNullOrWhiteSpace(status.VirtualIpv4);
            StartEasyTierButton.IsEnabled = status.Installed && !status.Running;
            StopEasyTierButton.IsEnabled = status.Running;

            RefreshEasyTierPeerViews();
            RefreshLocalIdentityBadges();
        }
        catch (OperationCanceledException)
        {
        }
    }

    private void RefreshEasyTierPeerViews()
    {
        var localHostName = HostServiceManager.GetLocalNetworkInfo().HostName;
        var localVirtual = currentEasyTierVirtualIpv4;
        var assignedVirtual = settings.Account?.AssignedVirtualIpv4;

        easyTierPeers.Clear();
        foreach (var peer in lastRawPeers)
        {
            var isSelf = DeviceIdentityHelper.IsLocalPeer(peer, localVirtual, assignedVirtual, localHostName);
            var classification = DeviceIdentityHelper.ClassifyPeer(peer, isSelf, syncedDevices, settings.Devices);
            easyTierPeers.Add(EasyTierPeerViewModel.FromPeer(peer, isSelf, classification));
        }

        EasyTierPeersCountText.Text = $"{easyTierPeers.Count} 个节点";
        EasyTierPeersEmpty.IsVisible = easyTierPeers.Count == 0;
    }

    private void ShowEasyTierConfigFeedback(string message, bool warning)
    {
        EasyTierConfigFeedback.Text = message;
        EasyTierConfigFeedback.Foreground = ResolveBrush(warning ? "Warning" : "Ready");
        EasyTierConfigFeedback.IsVisible = !string.IsNullOrWhiteSpace(message);
    }
}
