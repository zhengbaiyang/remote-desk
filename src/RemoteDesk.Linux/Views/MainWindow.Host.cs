using System.ComponentModel;
using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;

namespace RemoteDesk.Linux.Views;

internal sealed class LinuxLocalPeerHost : IDisposable
{
    private sealed record StoredLocalSunshineCreds(string Username, string ProtectedPassword);

    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        WriteIndented = true,
    };

    private readonly SemaphoreSlim _provisionLock = new(1, 1);
    private readonly PeerSessionLeaseTracker _sessionTracker = new();

    private AgentPeerServer? _server;
    private bool _hostModeEnabled;
    private string _deviceKey = "";
    private string _deviceName = Environment.MachineName;
    private string? _authKey;
    private string? _sunshineExe;
    private bool _securityPinRequired;
    private string? _securityPinSalt;
    private string? _securityPinHash;

    public bool IsListening => _server is not null;

    public void SetControllingState(bool isControlling) => _sessionTracker.SetControllingOther(isControlling);

    public void Reconcile(
        bool shouldRun,
        string deviceKey,
        string deviceName,
        string? authKey,
        string? sunshineExe,
        bool securityPinRequired,
        string? securityPinSalt,
        string? securityPinHash)
    {
        _hostModeEnabled = shouldRun;
        _deviceKey = string.IsNullOrWhiteSpace(deviceKey) ? Environment.MachineName : deviceKey;
        _deviceName = string.IsNullOrWhiteSpace(deviceName) ? Environment.MachineName : deviceName;
        _authKey = authKey;
        _sunshineExe = sunshineExe;
        _securityPinRequired = securityPinRequired;
        _securityPinSalt = securityPinSalt;
        _securityPinHash = securityPinHash;

        if (!shouldRun || string.IsNullOrEmpty(authKey))
        {
            Stop();
            return;
        }

        if (_server is null)
        {
            var server = new AgentPeerServer(BuildState, HandlePairPinAsync, new AgentPeerFeatureHandlers(), _sessionTracker);
            try
            {
                server.Start(IPAddress.Any, AgentIpcConstants.DefaultAgentPort);
                _server = server;
            }
            catch
            {
                server.Dispose();
            }
        }
    }

    public void Stop()
    {
        var server = _server;
        _server = null;
        server?.Dispose();
    }

    public void Dispose()
    {
        Stop();
        _provisionLock.Dispose();
    }

    public async Task<(bool Ok, string Message)> EnsureProvisionedAndStartedAsync(
        string? sunshineExeOverride = null,
        CancellationToken ct = default)
    {
        await _provisionLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var exe = sunshineExeOverride ?? _sunshineExe ?? HostServiceManager.FindSunshineExecutable(null, null);
            if (string.IsNullOrEmpty(exe))
                return (false, "未检测到 Sunshine 安装程序。");

            var res = ProvisionAndStartInternal(exe, forceReprovision: false);
            if (!res.Ok)
                return (false, res.Error ?? "本地 Sunshine 托管初始化失败。");

            var probe = await SunshineManager.VerifyLocalCredentialsAsync(res.Username, res.Password, ct: ct).ConfigureAwait(false);
            if (probe.Reachable && !probe.Authorized)
            {
                res = ProvisionAndStartInternal(exe, forceReprovision: true);
                if (!res.Ok)
                    return (false, res.Error ?? "本地 Sunshine 凭据同步失败。");
            }

            return (true, "已自动配置凭据并启动 Sunshine 被控端。");
        }
        finally
        {
            _provisionLock.Release();
        }
    }

    public async Task<(bool Success, string Message)> SubmitLocalPinAsync(
        string pin,
        string clientName,
        CancellationToken ct = default)
    {
        var result = await SunshineManager.SubmitPinWithSelfHealDetailedAsync(
            pin,
            clientName,
            getCredentials: () =>
            {
                var creds = LoadStoredCreds();
                return creds is not null ? (creds.Value.Username, creds.Value.Password) : null;
            },
            reprovisionAndStartAsync: ct2 => ProvisionAndStartAsync(forceReprovision: true, ct2),
            wakeHostAsync: async () =>
            {
                var res = await ProvisionAndStartAsync(forceReprovision: false, ct).ConfigureAwait(false);
                return res.Ok;
            },
            baseUri: null,
            httpClient: null,
            ct: ct,
            remoteClientIp: null).ConfigureAwait(false);

        return (result.Success, result.Message);
    }

    public AgentSunshineCredsDto? TryGetOrProvisionManagedCredentials(string? sunshineExeOverride = null)
    {
        var stored = LoadStoredCreds();
        if (stored is { } existing)
            return new AgentSunshineCredsDto(existing.Username, existing.Password);

        var exe = sunshineExeOverride ?? _sunshineExe ?? HostServiceManager.FindSunshineExecutable(null, null);
        if (string.IsNullOrEmpty(exe))
            return null;

        var res = ProvisionAndStartInternal(exe, forceReprovision: false);
        return res.Ok ? new AgentSunshineCredsDto(res.Username, res.Password) : null;
    }

    private AgentPeerServerState BuildState()
    {
        var exe = _sunshineExe ?? HostServiceManager.FindSunshineExecutable(null, null);
        var hostStatus = HostServiceManager.GetHostStatus(exe);
        return new AgentPeerServerState(
            DeviceKey: _deviceKey,
            Hostname: _deviceName,
            SunshineReady: _hostModeEnabled && hostStatus.SunshineInstalled && hostStatus.SunshineRunning,
            SunshinePort: SunshineManager.DefaultStreamPort,
            AgentAuthKey: _authKey,
            SecurityPinRequired: _securityPinRequired,
            SecurityPinSalt: _securityPinSalt,
            SecurityPinHash: _securityPinHash,
            AgentVersion: typeof(LinuxLocalPeerHost).Assembly.GetName().Version?.ToString(3) ?? "2.1.10");
    }

    private async Task<(bool Success, string Message, string? ErrorCode)> HandlePairPinAsync(
        string pin,
        string clientName,
        string? remoteClientIp,
        CancellationToken ct)
    {
        if (!_hostModeEnabled)
            return (false, "目标电脑未开启「允许本机被控」。", "HOST_MODE_DISABLED");

        var result = await SunshineManager.SubmitPinWithSelfHealDetailedAsync(
            pin,
            clientName,
            getCredentials: () =>
            {
                var creds = LoadStoredCreds();
                return creds is not null ? (creds.Value.Username, creds.Value.Password) : null;
            },
            reprovisionAndStartAsync: ct2 => ProvisionAndStartAsync(forceReprovision: true, ct2),
            wakeHostAsync: async () =>
            {
                var res = await ProvisionAndStartAsync(forceReprovision: false, ct).ConfigureAwait(false);
                return res.Ok;
            },
            baseUri: null,
            httpClient: null,
            ct: ct,
            remoteClientIp: remoteClientIp).ConfigureAwait(false);

        if (result.Success)
            return (true, result.Message, null);

        return result.SunshineRestarted
            ? (false, result.Message, AgentIpcConstants.ErrorSunshineReprovisionedRetry)
            : (false, result.Message, "SUNSHINE_PAIR_FAILED");
    }

    private async Task<(bool Ok, string Username, string Password, string? Error)> ProvisionAndStartAsync(bool forceReprovision, CancellationToken ct)
    {
        await _provisionLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var exe = _sunshineExe ?? HostServiceManager.FindSunshineExecutable(null, null);
            if (string.IsNullOrEmpty(exe))
                return (false, "", "", "未检测到 Sunshine 安装程序。");

            return ProvisionAndStartInternal(exe, forceReprovision);
        }
        finally
        {
            _provisionLock.Release();
        }
    }

    private static (bool Ok, string Username, string Password, string? Error) ProvisionAndStartInternal(string exe, bool forceReprovision)
    {
        var existing = LoadStoredCreds();
        var user = existing?.Username ?? SunshineManager.DefaultAdminUser;
        var pass = existing?.Password ?? SunshineManager.GenerateRandomPassword();

        var needProvision = existing is null || forceReprovision;
        if (needProvision)
        {
            if (forceReprovision)
                pass = SunshineManager.GenerateRandomPassword();

            var (ok, msg) = SunshineManager.ProvisionCredentialsSync(exe, user, pass);
            if (!ok)
                return (false, user, pass, msg);

            SaveStoredCreds(user, pass);
        }
        else
        {
            try
            {
                SunshineManager.EnsureSafeLocalConfig(
                    SunshineManager.ResolveConfigPath(exe),
                    SunshineManager.IsManagedSunshinePath(exe));
            }
            catch
            {
            }
        }

        if (!HostServiceManager.GetHostStatus(exe).SunshineRunning)
        {
            if (!HostServiceManager.StartSunshineHost(exe))
                return (false, user, pass, "无法启动 Sunshine 进程。");
        }

        return (true, user, pass, null);
    }

    private static string GetCredsPath() =>
        Path.Combine(AgentIpcConstants.GetLinuxUserDataDirectory(), "local-sunshine-creds.json");

    private static (string Username, string Password)? LoadStoredCreds()
    {
        try
        {
            var path = GetCredsPath();
            if (!File.Exists(path))
                return null;
            var doc = JsonSerializer.Deserialize<StoredLocalSunshineCreds>(File.ReadAllText(path, Encoding.UTF8), JsonOptions);
            if (doc is null || string.IsNullOrWhiteSpace(doc.Username) || string.IsNullOrWhiteSpace(doc.ProtectedPassword))
                return null;
            if (!SecretProtector.TryUnprotect(doc.ProtectedPassword, out var plain) || string.IsNullOrEmpty(plain))
                return null;
            return (doc.Username, plain);
        }
        catch
        {
            return null;
        }
    }

    private static void SaveStoredCreds(string username, string password)
    {
        var path = GetCredsPath();
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var doc = new StoredLocalSunshineCreds(username, SecretProtector.ProtectCurrentUser(password));
        File.WriteAllText(path, JsonSerializer.Serialize(doc, JsonOptions), Encoding.UTF8);
    }
}

public partial class MainWindow
{
    private bool isSyncingSecurityPinToggle;
    private bool isSystemdDaemonActive;

    private void ReconcileLocalPeerHost()
    {
        if (localHostPeerHost is null)
            return;

        if (!IsAccountLoggedIn() || !settings.HostModeEnabled || isSystemdDaemonActive)
        {
            localHostPeerHost.Stop();
            return;
        }

        string? authKey = null;
        if (!string.IsNullOrEmpty(settings.Account?.MeshConfig?.AgentAuthKey))
            SecretProtector.TryUnprotect(settings.Account.MeshConfig.AgentAuthKey, out authKey);

        localHostPeerHost.Reconcile(
            shouldRun: !string.IsNullOrEmpty(authKey),
            deviceKey: EnsureLocalDeviceKeyPersisted(),
            deviceName: GetEffectiveLocalDeviceName(),
            authKey: authKey,
            sunshineExe: ResolveSunshineExecutable(),
            securityPinRequired: settings.SecurityPinRequired,
            securityPinSalt: settings.SecurityPinSalt,
            securityPinHash: settings.SecurityPinHash);
    }

    private void RefreshSessionTypeBanner()
    {
        var tools = new List<string>();
        if (desktopSession.HasXclip) tools.Add("xclip");
        if (desktopSession.HasXsel) tools.Add("xsel");
        if (desktopSession.HasWlClipboard) tools.Add("wl-clipboard");
        if (desktopSession.HasXrandr) tools.Add("xrandr");
        var toolsText = tools.Count > 0 ? $" · 可用工具: {string.Join(", ", tools)}" : "";

        switch (desktopSession.DisplayServer)
        {
            case LinuxDisplayServer.X11:
                SetBadge(SessionTypeBadge, SessionTypeBadgeText, "X11", "ReadySoft", "Ready");
                SessionTypeDetailText.Text =
                    $"桌面环境：{desktopSession.DesktopEnvironment ?? "X11"} · 支持游戏模式指针锁定（XWarpPointer）、X11 抓屏与剪贴板同步{toolsText}";
                break;

            case LinuxDisplayServer.Wayland:
                SetBadge(SessionTypeBadge, SessionTypeBadgeText, "Wayland", "WarningSoft", "Warning");
                SessionTypeDetailText.Text =
                    $"桌面环境：{desktopSession.DesktopEnvironment ?? "Wayland"} · Wayland 下游戏模式光标回中受限，如被控端黑屏建议在登录屏切换至 Ubuntu on Xorg{toolsText}";
                break;

            default:
                SetBadge(SessionTypeBadge, SessionTypeBadgeText, desktopSession.DisplayServer.ToString(), "SurfaceSubtle", "Muted");
                SessionTypeDetailText.Text = $"未检测到典型图形会话（DISPLAY={desktopSession.Display ?? "空"}）{toolsText}";
                break;
        }
    }

    private void RefreshHostAndNetworkInfo()
    {
        _ = RefreshHostStatusAsync();
        RefreshLocalNetworkAndGpus();
    }

    private void RefreshHostStatusClicked(object? sender, RoutedEventArgs e)
    {
        RefreshHostAndNetworkInfo();
        ShowStatus("已刷新本机守护服务、Sunshine、网卡与 GPU 编码器状态。");
    }

    private async Task RefreshHostStatusAsync()
    {
        isSyncingHostToggle = true;
        try
        {
            HostModeToggle.IsChecked = settings.HostModeEnabled;
        }
        finally
        {
            isSyncingHostToggle = false;
        }

        isSyncingSecurityPinToggle = true;
        try
        {
            HostSecurityPinToggle.IsChecked = settings.SecurityPinRequired;
            HostSecurityPinEditRow.IsVisible = settings.SecurityPinRequired;
        }
        finally
        {
            isSyncingSecurityPinToggle = false;
        }

        await RefreshDaemonServiceUiAsync();

        var sunshineExe = ResolveSunshineExecutable();
        var status = HostServiceManager.GetHostStatus(sunshineExe);

        if (status.SunshineRunning)
        {
            SetBadge(HostSunshineBadge, HostSunshineBadgeText, "运行中", "ReadySoft", "Ready");
            HostSunshinePathText.Text = status.SunshineExecutablePath ?? "Sunshine 服务正在运行";
        }
        else if (status.SunshineInstalled)
        {
            SetBadge(HostSunshineBadge, HostSunshineBadgeText, "已安装 · 未运行", "WarningSoft", "Warning");
            HostSunshinePathText.Text = status.SunshineExecutablePath ?? "";
        }
        else
        {
            SetBadge(HostSunshineBadge, HostSunshineBadgeText, "未安装", "SurfaceSubtle", "Muted");
            HostSunshinePathText.Text = "未检测到 Sunshine，请前往「引擎与设置」一键安装或导入。";
        }

        StartSunshineButton.IsEnabled = status.SunshineInstalled && !status.SunshineRunning;
        StopSunshineButton.IsEnabled = status.SunshineRunning;
        OpenSunshineUiButton.IsEnabled = status.SunshineInstalled || status.SunshineRunning;

        HostNavDot.Fill = ResolveBrush(status.SunshineRunning ? "Ready" : (settings.HostModeEnabled ? "Accent" : "Muted"));
        HostNavDot.Opacity = status.SunshineRunning || settings.HostModeEnabled ? 1.0 : 0.4;
    }

    private async Task RefreshDaemonServiceUiAsync()
    {
        var agentStatus = await LinuxAgentIpcClient.TryGetStatusAsync();
        isSystemdDaemonActive = agentStatus is { ServiceRunning: true };
        ReconcileLocalPeerHost();

        if (agentStatus is { ServiceRunning: true })
        {
            var modeLabel = agentStatus.IsSystemService ? "运行中 (Systemd)" : "运行中 (User)";
            SetBadge(HostDaemonBadge, HostDaemonBadgeText, modeLabel, "ReadySoft", "Ready");
            ToggleDaemonServiceButton.Content = "停用系统守护服务";
            HostDaemonDetailText.Text = "remotedesk-agent 正在后台托管 EasyTier 虚拟网卡、Sunshine 与同账号免 PIN 自动配对。";
        }
        else
        {
            SetBadge(HostDaemonBadge, HostDaemonBadgeText, "未运行 · 回退本地模式", "WarningSoft", "Warning");
            ToggleDaemonServiceButton.Content = "启用系统守护服务 (pkexec)";
            HostDaemonDetailText.Text = "守护服务未运行：当前使用应用内本地回退模式。启用 remotedesk-agent systemd 服务可免密管理虚拟网卡与锁屏直连。";
        }
    }

    private async void ToggleDaemonServiceClicked(object? sender, RoutedEventArgs e)
    {
        if (!OperatingSystem.IsLinux())
        {
            ShowStatus("systemd 守护服务控制仅在 Linux Ubuntu 系统下可用。", warning: true);
            return;
        }

        ToggleDaemonServiceButton.IsEnabled = false;
        try
        {
            var action = isSystemdDaemonActive ? "disable" : "enable";
            ShowStatus(isSystemdDaemonActive
                ? "正在请求授权停用 remotedesk-agent 系统服务…"
                : "正在请求授权启用并启动 remotedesk-agent 系统服务…");

            var (ok, output) = await RunSystemctlWithPkexecAsync(action, "remotedesk-agent");
            if (!ok)
            {
                ShowStatus($"systemd 操作未完成：{output}", warning: true);
                return;
            }

            if (!isSystemdDaemonActive)
            {
                await Task.Delay(600);
                await PushConfigToDaemonIfRunningAsync();
            }

            await RefreshHostStatusAsync();
            await RefreshEasyTierStatusAsync();
            ShowStatus(action == "enable" ? "已启用并启动 remotedesk-agent 系统守护服务。" : "已停用 remotedesk-agent 系统守护服务。");
        }
        finally
        {
            ToggleDaemonServiceButton.IsEnabled = true;
        }
    }

    private static async Task<(bool Ok, string Message)> RunSystemctlWithPkexecAsync(string action, string serviceName)
    {
        try
        {
            var psi = new ProcessStartInfo("pkexec")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            psi.ArgumentList.Add("systemctl");
            psi.ArgumentList.Add(action);
            psi.ArgumentList.Add("--now");
            psi.ArgumentList.Add(serviceName);

            using var proc = Process.Start(psi);
            if (proc is null)
                return (false, "无法启动 pkexec。");

            var stderrTask = proc.StandardError.ReadToEndAsync();
            await proc.WaitForExitAsync();
            var stderr = (await stderrTask).Trim();

            if (proc.ExitCode == 0)
                return (true, "OK");
            if (proc.ExitCode == 126 || proc.ExitCode == 127)
                return (false, "已取消管理员授权或未安装 remotedesk-agent.service。");

            return (false, string.IsNullOrEmpty(stderr) ? $"退出码 {proc.ExitCode}" : stderr);
        }
        catch (Exception ex) when (ex is Win32Exception or IOException)
        {
            return (false, ex.Message);
        }
    }

    private async void HostModeToggled(object? sender, RoutedEventArgs e)
    {
        if (isSyncingHostToggle)
            return;

        var enabled = HostModeToggle.IsChecked == true;
        try
        {
            SaveSettings(settings with { HostModeEnabled = enabled });
            await PushConfigToDaemonIfRunningAsync();
            ReconcileLocalPeerHost();

            if (enabled)
            {
                var sunshineExe = ResolveSunshineExecutable();
                if (sunshineExe is not null)
                {
                    if (isSystemdDaemonActive)
                    {
                        var (ok, _, err) = await LinuxAgentIpcClient.StartSunshineAsync();
                        ShowStatus(ok ? "已开启本机被控模式，已由守护服务启动 Sunshine。" : (err ?? "启动 Sunshine 失败。"), warning: !ok);
                    }
                    else if (localHostPeerHost is not null)
                    {
                        var (ok, msg) = await localHostPeerHost.EnsureProvisionedAndStartedAsync(sunshineExe);
                        ShowStatus(msg, warning: !ok);
                    }
                }
                else
                {
                    ShowStatus("已开启本机被控模式，请前往「引擎与设置」安装 Sunshine。", warning: true);
                }
            }
            else
            {
                ShowStatus("已关闭本机被控开关。");
            }

            await RefreshHostStatusAsync();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowStatus($"无法保存本机被控状态：{error.Message}", warning: true);
        }
    }

    private async void HostSecurityPinToggled(object? sender, RoutedEventArgs e)
    {
        if (isSyncingSecurityPinToggle)
            return;

        var required = HostSecurityPinToggle.IsChecked == true;
        HostSecurityPinEditRow.IsVisible = required;

        if (!required)
        {
            SaveSettings(settings with
            {
                SecurityPinRequired = false,
                SecurityPinSalt = null,
                SecurityPinHash = null,
            });
            HostSecurityPinInput.Text = "";

            if (isSystemdDaemonActive)
                await LinuxAgentIpcClient.SetSecurityPinAsync(required: false, newPin: null);

            ReconcileLocalPeerHost();
            _ = SyncWithServerAndApplyAsync(userInitiated: false);
            ShowStatus("已关闭独立安全密码验证。");
        }
        else
        {
            HostSecurityPinInput.Focus();
            ShowStatus("请输入 4 位及以上独立安全密码并点击「保存安全密码」。");
        }
    }

    private async void SaveHostSecurityPinClicked(object? sender, RoutedEventArgs e)
    {
        var pin = HostSecurityPinInput.Text ?? "";
        try
        {
            var (salt, hash) = SecurityPinHasher.HashPin(pin);
            SaveSettings(settings with
            {
                SecurityPinRequired = true,
                SecurityPinSalt = salt,
                SecurityPinHash = hash,
            });

            if (isSystemdDaemonActive)
                await LinuxAgentIpcClient.SetSecurityPinAsync(required: true, newPin: pin);

            HostSecurityPinInput.Text = "";
            ReconcileLocalPeerHost();
            _ = SyncWithServerAndApplyAsync(userInitiated: false);
            ShowStatus("已保存独立被控安全密码。");
        }
        catch (ArgumentException ex)
        {
            ShowStatus(ex.Message, warning: true);
            HostSecurityPinInput.Focus();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            ShowStatus($"无法保存安全密码：{ex.Message}", warning: true);
        }
    }

    private async void StartSunshineClicked(object? sender, RoutedEventArgs e)
    {
        var sunshineExe = ResolveSunshineExecutable();
        if (sunshineExe is null)
        {
            NavigateTo(AppPage.Engines);
            ShowStatus("未找到 Sunshine 程序，请先在「引擎与设置」一键安装或导入本地包。", warning: true);
            return;
        }

        try
        {
            if (!settings.HostModeEnabled)
                SaveSettings(settings with { HostModeEnabled = true });

            if (isSystemdDaemonActive)
            {
                await PushConfigToDaemonIfRunningAsync();
                var (ok, _, err) = await LinuxAgentIpcClient.StartSunshineAsync();
                await RefreshHostStatusAsync();
                ShowStatus(ok ? "守护服务已启动 Sunshine。" : (err ?? "守护服务启动 Sunshine 失败。"), warning: !ok);
                return;
            }

            if (localHostPeerHost is not null)
            {
                var (ok, msg) = await localHostPeerHost.EnsureProvisionedAndStartedAsync(sunshineExe);
                await RefreshHostStatusAsync();
                ShowStatus(msg, warning: !ok);
                return;
            }

            var started = HostServiceManager.StartSunshineHost(sunshineExe);
            await RefreshHostStatusAsync();
            ShowStatus(started ? "已启动 Sunshine 被控进程。" : "Sunshine 进程未能启动。", warning: !started);
        }
        catch (Exception error) when (error is IOException or Win32Exception or InvalidOperationException)
        {
            ShowStatus($"启动 Sunshine 失败：{error.Message}", warning: true);
        }
    }

    private async void StopSunshineClicked(object? sender, RoutedEventArgs e)
    {
        try
        {
            if (isSystemdDaemonActive)
            {
                var (ok, _, err) = await LinuxAgentIpcClient.StopSunshineAsync();
                await RefreshHostStatusAsync();
                ShowStatus(ok ? "守护服务已停止 Sunshine。" : (err ?? "停止 Sunshine 失败。"), warning: !ok);
                return;
            }

            var stopped = HostServiceManager.StopSunshineHost();
            await RefreshHostStatusAsync();
            ShowStatus(stopped ? "已停止本机 Sunshine 被控进程。" : "未能完全停止 Sunshine。", warning: !stopped);
        }
        catch (Exception error) when (error is Win32Exception or InvalidOperationException)
        {
            ShowStatus($"停止 Sunshine 失败：{error.Message}", warning: true);
        }
    }

    private void OpenSunshineWebUiClicked(object? sender, RoutedEventArgs e)
    {
        var url = HostServiceManager.GetSunshineWebUiUrl();
        if (TryOpenExternalTarget(url, out var err))
            ShowStatus($"已在浏览器打开 Sunshine 控制台（用户名 {SunshineManager.DefaultAdminUser}）。");
        else
            ShowStatus($"无法打开浏览器，请手动访问 {url}（{err}）。", warning: true);
    }

    private async void CopySunshineCredsClicked(object? sender, RoutedEventArgs e)
    {
        var sunshineExe = ResolveSunshineExecutable();
        if (sunshineExe is null)
        {
            ShowStatus("未检测到 Sunshine 安装程序，请先安装。", warning: true);
            return;
        }

        CopySunshineCredsButton.IsEnabled = false;
        try
        {
            AgentSunshineCredsDto? creds = null;
            if (isSystemdDaemonActive)
                creds = await LinuxAgentIpcClient.TryGetSunshineCredentialsAsync();

            creds ??= localHostPeerHost?.TryGetOrProvisionManagedCredentials(sunshineExe);
            if (creds is null || string.IsNullOrEmpty(creds.Password))
            {
                ShowStatus("未能获取或初始化 Sunshine 面板凭据，请先开启被控服务后重试。", warning: true);
                return;
            }

            await CopyTextToClipboardAsync(creds.Password, $"Sunshine 面板密码（用户名 {creds.Username}）");
        }
        finally
        {
            CopySunshineCredsButton.IsEnabled = true;
        }
    }

    private async void SubmitHostQuickPinClicked(object? sender, RoutedEventArgs e)
    {
        var pin = (HostQuickPinInput.Text ?? "").Trim();
        if (pin.Length != 4 || !pin.All(char.IsAsciiDigit))
        {
            ShowStatus("请输入控制端显示的 4 位数字配对 PIN 码。", warning: true);
            HostQuickPinInput.Focus();
            return;
        }

        if (ResolveSunshineExecutable() is null)
        {
            ShowStatus("未检测到 Sunshine 安装程序。", warning: true);
            return;
        }

        SubmitHostQuickPinButton.IsEnabled = false;
        try
        {
            (bool ok, string msg) result;
            if (isSystemdDaemonActive)
                result = await LinuxAgentIpcClient.SubmitLocalPinAsync(pin, "LAN-Client");
            else if (localHostPeerHost is not null)
                result = await localHostPeerHost.SubmitLocalPinAsync(pin, "LAN-Client");
            else
                result = (false, "本地托管组件未就绪，请先开启被控服务。");

            if (result.ok)
            {
                HostQuickPinInput.Text = "";
                await RefreshHostStatusAsync();
                ShowStatus(result.msg);
            }
            else
            {
                ShowStatus(result.msg, warning: true);
            }
        }
        finally
        {
            SubmitHostQuickPinButton.IsEnabled = true;
        }
    }

    private void RefreshLocalNetworkAndGpus()
    {
        var netInfo = HostServiceManager.GetLocalNetworkInfo();
        RefreshLocalIdentityBadges();

        LocalIpv4List.ItemsSource = netInfo.IPv4Addresses;
        LocalIpv4Empty.IsVisible = netInfo.IPv4Addresses.Count == 0;

        LocalIpv6List.ItemsSource = netInfo.IPv6Addresses;
        LocalIpv6Empty.IsVisible = netInfo.IPv6Addresses.Count == 0;

        var gpus = HostServiceManager.DetectGpuEncoders();
        GpuEncodersList.ItemsSource = gpus;
        GpuEncodersEmpty.IsVisible = gpus.Count == 0;
    }

    private void BeginLocalHostRenameClicked(object? sender, RoutedEventArgs e)
    {
        LocalHostRenameInput.Text = GetEffectiveLocalDeviceName();
        LocalHostRenameRow.IsVisible = true;
        LocalHostRenameInput.Focus();
    }

    private void CancelLocalHostRenameClicked(object? sender, RoutedEventArgs e)
    {
        LocalHostRenameRow.IsVisible = false;
    }

    private void LocalHostRenameInputKeyDown(object? sender, KeyEventArgs e)
    {
        if (e.Key == Key.Return)
        {
            e.Handled = true;
            ConfirmLocalHostRenameClicked(sender, e);
        }
        else if (e.Key == Key.Escape)
        {
            e.Handled = true;
            CancelLocalHostRenameClicked(sender, e);
        }
    }

    private async void ConfirmLocalHostRenameClicked(object? sender, RoutedEventArgs e)
    {
        string normalizedName;
        try
        {
            normalizedName = DeviceIdentityHelper.NormalizeDeviceName(LocalHostRenameInput.Text);
        }
        catch (ArgumentException ex)
        {
            ShowStatus(ex.Message, warning: true);
            LocalHostRenameInput.Focus();
            return;
        }

        ConfirmLocalHostRenameButton.IsEnabled = false;
        try
        {
            var (_, message, selectKey) = await ApplyLocalDeviceNameAsync(normalizedName);
            LocalHostRenameRow.IsVisible = false;
            RefreshDevices(DeviceList.SelectedIndex, selectKey, preserveTransientUi: true);
            ShowStatus(message);
        }
        finally
        {
            ConfirmLocalHostRenameButton.IsEnabled = true;
        }
    }

    private async void CopyHostNameClicked(object? sender, RoutedEventArgs e) =>
        await CopyTextToClipboardAsync(HostServiceManager.GetLocalNetworkInfo().HostName, "主机名");

    private async void CopyAddressClicked(object? sender, RoutedEventArgs e)
    {
        if (sender is Button { Tag: string address } && !string.IsNullOrWhiteSpace(address))
            await CopyTextToClipboardAsync(address, "直连地址");
    }
}
