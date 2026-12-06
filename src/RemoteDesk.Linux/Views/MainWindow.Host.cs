using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Security;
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

    private static readonly TimeSpan WatchdogInterval = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan XrandrCommandTimeout = TimeSpan.FromSeconds(3);
    private const string PrivacyUnsupportedError = "LINUX_PRIVACY_UNSUPPORTED";
    private const string PrivacyUnsupportedMessage =
        "Ubuntu 桌面暂不支持硬件级防窥黑屏（Linux X11/Wayland 缺少类似 Windows WDA_EXCLUDEFROMCAPTURE 的硬件排除捕获接口），为防止远控画面变黑已安全跳过。";

    private readonly SemaphoreSlim _provisionLock = new(1, 1);
    private readonly SemaphoreSlim _displayOpLock = new(1, 1);
    private readonly SemaphoreSlim _hostCleanupLock = new(1, 1);
    private readonly PeerSessionLeaseTracker _sessionTracker = new();
    private readonly string _displayStatePath =
        DisplayOverrideStateStore.GetDefaultStatePath(AgentIpcConstants.GetLinuxUserDataDirectory());

    private AgentPeerServer? _server;
    private CancellationTokenSource? _watchdogCts;
    private Task? _watchdogTask;
    private bool _hostModeEnabled;
    private string _deviceKey = "";
    private string _deviceName = Environment.MachineName;
    private string? _authKey;
    private string? _sunshineExe;
    private bool _securityPinRequired;
    private string? _securityPinSalt;
    private string? _securityPinHash;

    private bool _displayOverrideActive;
    private string? _originalDisplayOutput;
    private DisplayModeInfo? _originalDisplayMode;
    private string? _originalExactRefreshRate;
    private int _disposeStarted;
    private volatile bool _disposed;

    public LinuxLocalPeerHost()
    {
        HydrateDisplayOverrideFromStoreUnsafe();
    }

    public bool IsListening => _server is not null;

    public void SetControllingState(
        bool isControlling,
        int? ownerPid = null,
        long? leaseTtlSeconds = null,
        string? sessionId = null) =>
        _sessionTracker.SetControllingOther(isControlling, ownerPid, leaseTtlSeconds, sessionId);

    public async Task ForceResetLocksAsync(CancellationToken ct = default)
    {
        _sessionTracker.ForceResetAll();
        await RunHostSessionEndedCleanupAsync("manual-reset", ct).ConfigureAwait(false);
    }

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
        if (_disposed || Volatile.Read(ref _disposeStarted) != 0)
            return;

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
            var handlers = new AgentPeerFeatureHandlers(
                GetDisplayStateAsync: GetLocalDisplayStateAsync,
                ApplyDisplayModeAsync: ApplyLocalDisplayModeAsync,
                RestoreDisplayModeAsync: RestoreLocalDisplayModeAsync,
                SetPrivacyScreenAsync: (_, _) => Task.FromResult(new AgentPrivacyResultDto(
                    Ok: false,
                    Enabled: false,
                    Error: PrivacyUnsupportedError,
                    Message: PrivacyUnsupportedMessage)),
                OnSessionEndedAsync: (sessionId, ct) => RunHostSessionEndedCleanupAsync($"session-release:{sessionId}", ct));

            var server = new AgentPeerServer(BuildState, HandlePairPinAsync, handlers, _sessionTracker);
            try
            {
                server.Start(IPAddress.Any, AgentIpcConstants.DefaultAgentPort);
                _server = server;
                StartWatchdog();
            }
            catch
            {
                server.Dispose();
            }
        }
    }

    public void Stop()
    {
        StopWatchdog();

        var server = _server;
        _server = null;
        server?.Dispose();

        try
        {
            Task.Run(async () =>
            {
                using var cts = new CancellationTokenSource(TimeSpan.FromMilliseconds(2000));
                await RestoreLocalDisplayModeAsync(cts.Token).ConfigureAwait(false);
            }).Wait(TimeSpan.FromMilliseconds(2200));
        }
        catch
        {
        }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposeStarted, 1) != 0)
            return;
        Stop();
        _disposed = true;
        _provisionLock.Dispose();
        _displayOpLock.Dispose();
        _hostCleanupLock.Dispose();
    }

    private void StartWatchdog()
    {
        StopWatchdog();
        _watchdogCts = new CancellationTokenSource();
        var ct = _watchdogCts.Token;
        _watchdogTask = Task.Run(async () =>
        {
            while (!ct.IsCancellationRequested)
            {
                try
                {
                    await Task.Delay(WatchdogInterval, ct).ConfigureAwait(false);
                    var expiredSessionId = _sessionTracker.PruneExpiredIncoming();
                    if (!string.IsNullOrEmpty(expiredSessionId))
                        await RunHostSessionEndedCleanupAsync($"lease-expired:{expiredSessionId}", ct).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    break;
                }
                catch
                {
                }
            }
        }, ct);
    }

    private void StopWatchdog()
    {
        var cts = _watchdogCts;
        _watchdogCts = null;
        try { cts?.Cancel(); } catch { }
        try { cts?.Dispose(); } catch { }
        _watchdogTask = null;
    }

    private async Task RunHostSessionEndedCleanupAsync(string reason, CancellationToken ct)
    {
        _ = reason;
        if (_disposed)
            return;

        using var cleanupCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cleanupCts.CancelAfter(TimeSpan.FromSeconds(5));

        var acquired = false;
        try
        {
            await _hostCleanupLock.WaitAsync(cleanupCts.Token).ConfigureAwait(false);
            acquired = true;

            try
            {
                await RestoreLocalDisplayModeAsync(cleanupCts.Token).ConfigureAwait(false);
            }
            catch
            {
            }

            try
            {
                await TryCancelOrphanedSunshineStreamAsync(cleanupCts.Token).ConfigureAwait(false);
            }
            catch
            {
            }
        }
        catch
        {
        }
        finally
        {
            if (acquired)
            {
                try { _hostCleanupLock.Release(); } catch { }
            }
        }
    }

    private static async Task TryCancelOrphanedSunshineStreamAsync(CancellationToken ct)
    {
        var stored = LoadStoredCreds();
        if (stored is null || string.IsNullOrEmpty(stored.Value.Password))
            return;

        var (username, password) = stored.Value;
        var baseUri = new Uri($"https://127.0.0.1:{SunshineManager.DefaultControlPort}");
        using var handler = new SocketsHttpHandler
        {
            UseProxy = false,
            SslOptions = new SslClientAuthenticationOptions
            {
                AllowTlsResume = false,
                RemoteCertificateValidationCallback = (sender, _, _, _) =>
                    sender is SslStream ssl &&
                    (string.Equals(ssl.TargetHostName, "127.0.0.1", StringComparison.OrdinalIgnoreCase) ||
                     string.Equals(ssl.TargetHostName, "localhost", StringComparison.OrdinalIgnoreCase)),
            },
        };
        using var client = new HttpClient(handler, disposeHandler: false)
        {
            Timeout = TimeSpan.FromSeconds(3),
        };

        var csrfToken = await SunshineManager.TryFetchCsrfTokenAsync(username, password, baseUri, client, ct)
            .ConfigureAwait(false);
        var basic = Convert.ToBase64String(Encoding.UTF8.GetBytes($"{username}:{password}"));

        for (var attempt = 0; attempt < 2; attempt++)
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, new Uri(baseUri, "/api/apps/close"));
            request.Headers.Authorization = new AuthenticationHeaderValue("Basic", basic);
            if (!string.IsNullOrWhiteSpace(csrfToken))
                request.Headers.TryAddWithoutValidation("X-CSRF-Token", csrfToken);
            request.Content = new StringContent("{}", Encoding.UTF8, "application/json");

            using var response = await client.SendAsync(request, ct).ConfigureAwait(false);
            if (response.IsSuccessStatusCode)
                return;

            if (response.StatusCode == HttpStatusCode.BadRequest && attempt == 0)
            {
                var body = await response.Content.ReadAsStringAsync(ct).ConfigureAwait(false);
                if (body.Contains("CSRF", StringComparison.OrdinalIgnoreCase))
                {
                    csrfToken = await SunshineManager.TryFetchCsrfTokenAsync(username, password, baseUri, client, ct)
                        .ConfigureAwait(false);
                    if (!string.IsNullOrWhiteSpace(csrfToken))
                        continue;
                }
            }

            return;
        }
    }

    private void HydrateDisplayOverrideFromStoreUnsafe()
    {
        if (_displayOverrideActive && _originalDisplayOutput is not null && _originalDisplayMode is not null)
            return;

        var persisted = DisplayOverrideStateStore.TryLoad(_displayStatePath);
        if (persisted is null || !persisted.IsValid)
            return;

        if (!LinuxXrandrParser.TryValidateOutputName(persisted.OutputName, out var safeOutput))
            return;

        _displayOverrideActive = true;
        _originalDisplayOutput = safeOutput;
        _originalDisplayMode = persisted.ToDisplayModeInfo();
        _originalExactRefreshRate = LinuxXrandrParser.TryValidateExactRefreshRate(persisted.ExactRefreshRate, out var safeRate)
            ? safeRate
            : null;
    }

    private async Task<AgentDisplayStateDto> GetLocalDisplayStateAsync(CancellationToken ct)
    {
        await _displayOpLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            HydrateDisplayOverrideFromStoreUnsafe();

            var session = LinuxDesktopSessionInfo.DetectCurrent();
            if (session.DisplayServer == LinuxDisplayServer.X11 && session.HasXrandr)
            {
                var parsed = await QueryXrandrAsync(ct).ConfigureAwait(false);
                if (parsed.PrimaryOutput is not null && parsed.CurrentMode is not null)
                    return new AgentDisplayStateDto(parsed.CurrentMode, parsed.SupportedModes, _displayOverrideActive, _originalDisplayMode);
            }

            return new AgentDisplayStateDto(new DisplayModeInfo(1920, 1080, 60), [], _displayOverrideActive, _originalDisplayMode);
        }
        finally
        {
            _displayOpLock.Release();
        }
    }

    private async Task<AgentDisplayApplyResultDto> ApplyLocalDisplayModeAsync(AgentDisplayApplyRequestDto req, CancellationToken ct)
    {
        await _displayOpLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            HydrateDisplayOverrideFromStoreUnsafe();

            var session = LinuxDesktopSessionInfo.DetectCurrent();
            if (session.DisplayServer == LinuxDisplayServer.Wayland)
            {
                return new AgentDisplayApplyResultDto(
                    Ok: true,
                    Changed: false,
                    Error: "WAYLAND_DISPLAY_UNSUPPORTED",
                    Message: "当前为 Wayland 桌面会话，暂不支持远程自动切换显示器分辨率（已安全跳过并保持原分辨率）。");
            }

            if (session.DisplayServer != LinuxDisplayServer.X11 || !session.HasXrandr)
            {
                return new AgentDisplayApplyResultDto(
                    Ok: true,
                    Changed: false,
                    Error: "XRANDR_UNAVAILABLE",
                    Message: "当前无可用 X11 显示器输出或 xrandr 工具，已安全跳过分辨率调整。");
            }

            var parsed = await QueryXrandrAsync(ct).ConfigureAwait(false);
            if (parsed.PrimaryOutput is null || parsed.CurrentMode is null)
            {
                return new AgentDisplayApplyResultDto(
                    Ok: true,
                    Changed: false,
                    Error: "NO_CONNECTED_OUTPUT",
                    Message: "未检测到已连接的 X11 显示器输出，已安全跳过分辨率调整。");
            }

            var currentInfo = parsed.CurrentMode;
            var selected = DisplayResolutionPlanner.SelectBestMode(
                req.Width,
                req.Height,
                req.RefreshRate,
                currentInfo,
                parsed.SupportedModes);

            if (selected == currentInfo)
            {
                return new AgentDisplayApplyResultDto(
                    Ok: true,
                    Changed: false,
                    Applied: currentInfo,
                    Original: _originalDisplayMode,
                    Message: "当前显示器分辨率已处于最佳匹配状态。");
            }

            string[] applyArgs;
            try
            {
                applyArgs = LinuxXrandrParser.BuildXrandrApplyArguments(
                    parsed.PrimaryOutput,
                    selected.Width,
                    selected.Height,
                    selected.RefreshRate);
            }
            catch (ArgumentException ex)
            {
                return new AgentDisplayApplyResultDto(false, false, Applied: currentInfo, Error: "INVALID_DISPLAY_MODE", Message: ex.Message);
            }

            var ok = await TryRunXrandrAsync(applyArgs, ct).ConfigureAwait(false);
            if (!ok)
            {
                return new AgentDisplayApplyResultDto(
                    Ok: true,
                    Changed: false,
                    Applied: currentInfo,
                    Original: _originalDisplayMode,
                    Error: "XRANDR_APPLY_FAILED",
                    Message: $"xrandr 切换分辨率 {selected.Width}×{selected.Height} @ {selected.RefreshRate}Hz 失败，已保持原分辨率。");
            }

            if (!_displayOverrideActive)
            {
                var snapshot = new DisplayOverrideSnapshot(
                    Width: currentInfo.Width,
                    Height: currentInfo.Height,
                    RefreshRate: currentInfo.RefreshRate,
                    ExactRefreshRate: parsed.CurrentExactRefreshRate,
                    OutputName: parsed.PrimaryOutput,
                    SessionId: req.SessionId);

                try
                {
                    if (!DisplayOverrideStateStore.SaveIfAbsent(_displayStatePath, snapshot))
                    {
                        var existing = DisplayOverrideStateStore.TryLoad(_displayStatePath);
                        if (existing is { IsValid: true } &&
                            LinuxXrandrParser.TryValidateOutputName(existing.OutputName, out var existingOutput))
                        {
                            _originalDisplayOutput = existingOutput;
                            _originalDisplayMode = existing.ToDisplayModeInfo();
                            _originalExactRefreshRate = LinuxXrandrParser.TryValidateExactRefreshRate(existing.ExactRefreshRate, out var existingRate)
                                ? existingRate
                                : null;
                            _displayOverrideActive = true;
                        }
                    }
                }
                catch
                {
                }

                if (!_displayOverrideActive)
                {
                    _originalDisplayOutput = parsed.PrimaryOutput;
                    _originalDisplayMode = currentInfo;
                    _originalExactRefreshRate = parsed.CurrentExactRefreshRate;
                    _displayOverrideActive = true;
                }
            }

            return new AgentDisplayApplyResultDto(
                Ok: true,
                Changed: true,
                Applied: selected,
                Original: _originalDisplayMode,
                Message: $"已自动适配远程分辨率至 {selected.Width}×{selected.Height} @ {selected.RefreshRate}Hz");
        }
        finally
        {
            _displayOpLock.Release();
        }
    }

    private async Task<AgentDisplayApplyResultDto> RestoreLocalDisplayModeAsync(CancellationToken ct)
    {
        if (_disposed)
            return new AgentDisplayApplyResultDto(Ok: true, Changed: false, Message: "宿主已停止。");

        await _displayOpLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            HydrateDisplayOverrideFromStoreUnsafe();

            if (!_displayOverrideActive || _originalDisplayOutput is null || _originalDisplayMode is null)
            {
                return new AgentDisplayApplyResultDto(
                    Ok: true,
                    Changed: false,
                    Message: "显示器未处于临时适配状态，无需恢复。");
            }

            var output = _originalDisplayOutput;
            var origMode = _originalDisplayMode;
            var rateForRestore = LinuxXrandrParser.TryValidateExactRefreshRate(_originalExactRefreshRate, out var validExact)
                ? validExact
                : origMode.RefreshRate.ToString(CultureInfo.InvariantCulture);

            var restoreChain = LinuxXrandrParser.BuildRestoreArgumentChain(
                output,
                origMode.Width,
                origMode.Height,
                rateForRestore);

            foreach (var args in restoreChain)
            {
                if (await TryRunXrandrAsync(args, ct).ConfigureAwait(false))
                {
                    DisplayOverrideStateStore.Clear(_displayStatePath);
                    _displayOverrideActive = false;
                    _originalDisplayOutput = null;
                    _originalDisplayMode = null;
                    _originalExactRefreshRate = null;

                    return new AgentDisplayApplyResultDto(
                        Ok: true,
                        Changed: true,
                        Applied: origMode,
                        Original: origMode,
                        Message: $"已恢复原分辨率 {origMode.Width}×{origMode.Height} @ {origMode.RefreshRate}Hz");
                }
            }

            return new AgentDisplayApplyResultDto(
                Ok: false,
                Changed: false,
                Error: "XRANDR_RESTORE_FAILED",
                Message: "xrandr 恢复原分辨率失败。");
        }
        catch (Exception ex)
        {
            return new AgentDisplayApplyResultDto(
                Ok: false,
                Changed: false,
                Error: "DISPLAY_RESTORE_FAILED",
                Message: $"恢复原分辨率异常：{ex.Message}");
        }
        finally
        {
            try { _displayOpLock.Release(); } catch (ObjectDisposedException) { }
        }
    }

    private static async Task<XrandrParseResult> QueryXrandrAsync(CancellationToken ct)
    {
        try
        {
            var si = new ProcessStartInfo("xrandr")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            si.ArgumentList.Add("--query");
            using var proc = Process.Start(si);
            if (proc is null)
                return new XrandrParseResult(null, null, []);

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(XrandrCommandTimeout);
            var stdout = await proc.StandardOutput.ReadToEndAsync(timeoutCts.Token).ConfigureAwait(false);
            await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            return proc.ExitCode == 0 ? LinuxXrandrParser.Parse(stdout) : new XrandrParseResult(null, null, []);
        }
        catch
        {
            return new XrandrParseResult(null, null, []);
        }
    }

    private static async Task<bool> TryRunXrandrAsync(string[] args, CancellationToken ct)
    {
        try
        {
            var si = new ProcessStartInfo("xrandr")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            foreach (var arg in args)
                si.ArgumentList.Add(arg);

            using var proc = Process.Start(si);
            if (proc is null)
                return false;

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(XrandrCommandTimeout);
            await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            return proc.ExitCode == 0;
        }
        catch
        {
            return false;
        }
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
            AgentVersion: typeof(LinuxLocalPeerHost).Assembly.GetName().Version?.ToString(3) ?? "2.2.1");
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

    private async void ResetHostSessionLocksClicked(object? sender, RoutedEventArgs e)
    {
        ResetHostSessionLocksButton.IsEnabled = false;
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(5));
            if (activeStreamWindows.Count == 0)
            {
                Volatile.Write(ref activeStreamCount, 0);
                await UpdateLocalControllingStateAsync(isControlling: false, timeout: TimeSpan.FromSeconds(2));
            }

            var daemonResetOk = false;
            if (isSystemdDaemonActive)
            {
                try
                {
                    daemonResetOk = await LinuxAgentIpcClient.TryResetSessionLocksAsync(cts.Token);
                }
                catch
                {
                }
            }

            if (localHostPeerHost is not null)
            {
                try
                {
                    await localHostPeerHost.ForceResetLocksAsync(cts.Token);
                }
                catch
                {
                }
            }

            await RefreshHostStatusAsync();
            if (IsAccountLoggedIn())
                _ = SafeBackgroundSyncTickAsync();

            ShowStatus(isSystemdDaemonActive && !daemonResetOk
                ? "已重置本地远控状态，但守护服务 IPC 暂未响应，请确认 remotedesk-agent 正在运行。"
                : "已重置本机远控状态、清理残留会话锁并尝试恢复显示器分辨率。",
                warning: isSystemdDaemonActive && !daemonResetOk);
        }
        finally
        {
            ResetHostSessionLocksButton.IsEnabled = true;
        }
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
