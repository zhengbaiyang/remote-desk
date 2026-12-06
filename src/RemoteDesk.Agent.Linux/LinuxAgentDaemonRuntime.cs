using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Security;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace RemoteDesk;

internal sealed class LinuxAgentDaemonRuntime : IDisposable
{
    private static readonly JsonSerializerOptions FileJsonOptions = new(JsonSerializerDefaults.Web)
    {
        WriteIndented = true,
    };

    private static readonly JsonSerializerOptions IpcJsonOptions = new(JsonSerializerDefaults.Web);
    private static readonly TimeSpan HeartbeatInterval = TimeSpan.FromSeconds(25);
    private static readonly TimeSpan SessionWatchdogInterval = TimeSpan.FromSeconds(5);

    private readonly SemaphoreSlim _configLock = new(1, 1);
    private readonly SemaphoreSlim _hostCleanupLock = new(1, 1);
    private readonly SyncApiClient _syncClient = new();
    private readonly bool _isSystemService;
    private readonly string _ipcSocketPath;
    private readonly string _configPath;
    private readonly int? _peerPortOverride;
    private readonly Action? _onStopRequested;
    private readonly LinuxHostSystemOperations _hostOps;
    private readonly PeerSessionLeaseTracker _sessionTracker = new();

    private AgentConfigDocument _config = new();
    private AgentPeerServer? _peerServer;
    private Socket? _ipcListener;
    private CancellationTokenSource? _cts;
    private Task? _ipcLoopTask;
    private Task? _checkinLoopTask;
    private Task? _watchdogLoopTask;
    private string? _lastAppliedEasyTierFingerprint;
    private DateTimeOffset _lastSunshineStartUtc = DateTimeOffset.MinValue;
    private int _sunshineConsecutiveRestarts;
    private volatile bool _sunshineCredsVerified;
    private long? _lastCheckinUtc;
    private string? _lastError;
    private bool _disposed;

    public LinuxAgentDaemonRuntime(
        bool isSystemService,
        string? socketPathOverride = null,
        string? configPathOverride = null,
        string? sessionBridgeSocketOverride = null,
        Action? onStopRequested = null,
        int? peerPortOverride = null)
    {
        _isSystemService = isSystemService;
        _ipcSocketPath = string.IsNullOrWhiteSpace(socketPathOverride)
            ? AgentIpcConstants.GetAgentSocketPath(isSystemService)
            : Path.GetFullPath(socketPathOverride);
        _configPath = string.IsNullOrWhiteSpace(configPathOverride)
            ? AgentIpcConstants.GetAgentConfigPath()
            : Path.GetFullPath(configPathOverride);
        _peerPortOverride = peerPortOverride;
        _onStopRequested = onStopRequested;
        _hostOps = new LinuxHostSystemOperations(isSystemService, Log, sessionBridgeSocketOverride);
    }

    public string IpcSocketPath => _ipcSocketPath;
    public string ConfigPath => _configPath;
    public int PeerBoundPort => _peerServer?.BoundPort ?? 0;

    public async Task StartAsync(CancellationToken externalCt = default)
    {
        ObjectDisposedException.ThrowIf(_disposed, this);

        var configDir = Path.GetDirectoryName(_configPath);
        if (!string.IsNullOrEmpty(configDir))
            Directory.CreateDirectory(configDir);

        var logDir = Path.GetDirectoryName(AgentIpcConstants.GetAgentLogPath());
        if (!string.IsNullOrEmpty(logDir))
            Directory.CreateDirectory(logDir);

        Log($"LinuxAgentDaemonRuntime starting (systemService={_isSystemService}, socket={_ipcSocketPath}).");

        _cts = CancellationTokenSource.CreateLinkedTokenSource(externalCt);
        LoadConfigFromDisk();
        await ReconcileManagedProcessesAsync(forceRestartEasyTier: false, _cts.Token).ConfigureAwait(false);
        StartPeerServer();
        StartIpcServer();

        _ = Task.Run(() => EnsureSunshineCredentialsVerifiedAsync(_cts.Token), _cts.Token);
        _checkinLoopTask = Task.Run(() => RunHeartbeatLoopAsync(_cts.Token), _cts.Token);
        _watchdogLoopTask = Task.Run(() => RunSessionWatchdogLoopAsync(_cts.Token), _cts.Token);
    }

    public async Task StopAsync()
    {
        Log("LinuxAgentDaemonRuntime stopping...");
        try
        {
            _cts?.Cancel();
        }
        catch (ObjectDisposedException)
        {
        }

        _peerServer?.Stop();

        try { _ipcListener?.Close(); } catch { }
        try { _ipcListener?.Dispose(); } catch { }
        _ipcListener = null;

        var tasks = new List<Task>();
        if (_ipcLoopTask is not null) tasks.Add(_ipcLoopTask);
        if (_checkinLoopTask is not null) tasks.Add(_checkinLoopTask);
        if (_watchdogLoopTask is not null) tasks.Add(_watchdogLoopTask);
        if (tasks.Count > 0)
        {
            try
            {
                await Task.WhenAll(tasks).WaitAsync(TimeSpan.FromSeconds(4)).ConfigureAwait(false);
            }
            catch
            {
            }
        }

        await _hostOps.CleanupOnStopAsync().ConfigureAwait(false);
        EasyTierManager.StopMesh();

        var managedSunshineExe = ResolveSunshineExe(_config);
        if (!string.IsNullOrEmpty(managedSunshineExe) && SunshineManager.IsManagedSunshinePath(managedSunshineExe))
        {
            var sunshineDir = Path.GetDirectoryName(managedSunshineExe);
            if (!string.IsNullOrEmpty(sunshineDir))
                HostServiceManager.StopProcessesUnderDirectory("sunshine", sunshineDir);
        }

        DeleteIpcSocketBestEffort();
        Log("LinuxAgentDaemonRuntime stopped.");
    }

    public void Dispose()
    {
        if (_disposed)
            return;
        _disposed = true;

        try { _cts?.Cancel(); } catch { }
        try { _ipcListener?.Dispose(); } catch { }
        _peerServer?.Dispose();
        _hostOps.Dispose();
        _cts?.Dispose();
        _configLock.Dispose();
        _hostCleanupLock.Dispose();
    }

    private void StartPeerServer()
    {
        _peerServer?.Dispose();
        var handlers = _hostOps.CreatePeerFeatureHandlers() with
        {
            OnSessionEndedAsync = (sessionId, ct) => RunHostSessionEndedCleanupAsync($"session-release:{sessionId}", ct),
        };
        _peerServer = new AgentPeerServer(BuildPeerServerState, HandleRemotePairPinAsync, handlers, _sessionTracker);
        try
        {
            var port = _peerPortOverride ?? (_config.AgentPort > 0 ? _config.AgentPort : AgentIpcConstants.DefaultAgentPort);
            _peerServer.Start(IPAddress.Any, port);
            Log($"AgentPeerServer listening on 0.0.0.0:{_peerServer.BoundPort}.");
        }
        catch (Exception ex)
        {
            _lastError = $"节点控制端口启动失败：{ex.Message}";
            Log($"Failed to start AgentPeerServer: {ex}");
        }
    }

    private void StartIpcServer()
    {
        var dir = Path.GetDirectoryName(_ipcSocketPath);
        if (!string.IsNullOrEmpty(dir))
            Directory.CreateDirectory(dir);

        DeleteIpcSocketBestEffort();

        var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        try
        {
            listener.Bind(new UnixDomainSocketEndPoint(_ipcSocketPath));
            listener.Listen(32);

            if (OperatingSystem.IsLinux())
            {
                var mode = _isSystemService
                    ? UnixFileMode.UserRead | UnixFileMode.UserWrite |
                      UnixFileMode.GroupRead | UnixFileMode.GroupWrite |
                      UnixFileMode.OtherRead | UnixFileMode.OtherWrite
                    : UnixFileMode.UserRead | UnixFileMode.UserWrite;
                File.SetUnixFileMode(_ipcSocketPath, mode);
            }
        }
        catch
        {
            listener.Dispose();
            DeleteIpcSocketBestEffort();
            throw;
        }

        _ipcListener = listener;
        _ipcLoopTask = Task.Run(() => RunIpcServerLoopAsync(listener, _cts!.Token));
    }

    private async Task RunIpcServerLoopAsync(Socket listener, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            Socket? client = null;
            try
            {
                client = await listener.AcceptAsync(ct).ConfigureAwait(false);
                var accepted = client;
                client = null;
                _ = Task.Run(() => HandleIpcClientAsync(accepted, ct), ct);
            }
            catch (OperationCanceledException)
            {
                client?.Dispose();
                break;
            }
            catch (ObjectDisposedException)
            {
                client?.Dispose();
                break;
            }
            catch (SocketException ex)
            {
                client?.Dispose();
                if (ct.IsCancellationRequested)
                    break;
                Log($"IPC accept error: {ex.Message}");
                try { await Task.Delay(300, ct).ConfigureAwait(false); } catch { break; }
            }
        }
    }

    private async Task HandleIpcClientAsync(Socket client, CancellationToken ct)
    {
        using (client)
        {
            try
            {
                using var stream = new NetworkStream(client, ownsSocket: false);
                using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);
                using var writer = new StreamWriter(stream, new UTF8Encoding(false), leaveOpen: true) { AutoFlush = true };

                var line = await reader.ReadLineAsync(ct).ConfigureAwait(false);
                if (string.IsNullOrWhiteSpace(line))
                    return;

                AgentIpcRequest? req;
                try
                {
                    req = JsonSerializer.Deserialize<AgentIpcRequest>(line, IpcJsonOptions);
                }
                catch (JsonException)
                {
                    await writer.WriteLineAsync(JsonSerializer.Serialize(new AgentIpcResponse(false, null, "IPC 请求 JSON 无效。"), IpcJsonOptions)).ConfigureAwait(false);
                    return;
                }

                if (req is null)
                {
                    await writer.WriteLineAsync(JsonSerializer.Serialize(new AgentIpcResponse(false, null, "IPC 请求为空。"), IpcJsonOptions)).ConfigureAwait(false);
                    return;
                }

                var response = await ExecuteIpcCommandAsync(req, ct).ConfigureAwait(false);
                await writer.WriteLineAsync(JsonSerializer.Serialize(response, IpcJsonOptions)).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                Log($"IPC client error: {ex.Message}");
            }
        }
    }

    internal async Task<AgentIpcResponse> ExecuteIpcCommandAsync(AgentIpcRequest req, CancellationToken ct)
    {
        switch (req.Command)
        {
            case "get_status":
            {
                var status = await QueryRuntimeStatusAsync(ct).ConfigureAwait(false);
                return new AgentIpcResponse(true, JsonSerializer.Serialize(status, IpcJsonOptions));
            }
            case "apply_config":
            {
                AgentApplyConfigPayload? payload;
                try
                {
                    payload = string.IsNullOrWhiteSpace(req.PayloadJson)
                        ? null
                        : JsonSerializer.Deserialize<AgentApplyConfigPayload>(req.PayloadJson, IpcJsonOptions);
                }
                catch (JsonException)
                {
                    return new AgentIpcResponse(false, null, "配置载荷 JSON 无效。");
                }
                if (payload is null)
                    return new AgentIpcResponse(false, null, "缺少配置载荷。");

                await ApplyConfigPayloadAsync(payload, ct).ConfigureAwait(false);
                var status = await QueryRuntimeStatusAsync(ct).ConfigureAwait(false);
                return new AgentIpcResponse(true, JsonSerializer.Serialize(status, IpcJsonOptions));
            }
            case "start_easytier":
            {
                await _configLock.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    if (_config.EasyTier is null)
                        return new AgentIpcResponse(false, null, "尚未同步或填写 EasyTier 组网配置。");
                    _config = _config with { EasyTier = _config.EasyTier with { Enabled = true } };
                    SaveConfigToDisk(_config);
                    await ReconcileEasyTierAsync(forceRestart: true, ct).ConfigureAwait(false);
                }
                finally
                {
                    _configLock.Release();
                }

                var status = await QueryRuntimeStatusAsync(ct).ConfigureAwait(false);
                return new AgentIpcResponse(true, JsonSerializer.Serialize(status, IpcJsonOptions));
            }
            case "stop_easytier":
            {
                await _configLock.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    if (_config.EasyTier is not null)
                    {
                        _config = _config with { EasyTier = _config.EasyTier with { Enabled = false } };
                        SaveConfigToDisk(_config);
                    }
                    EasyTierManager.StopMesh();
                    _lastAppliedEasyTierFingerprint = null;
                }
                finally
                {
                    _configLock.Release();
                }

                var status = await QueryRuntimeStatusAsync(ct).ConfigureAwait(false);
                return new AgentIpcResponse(true, JsonSerializer.Serialize(status, IpcJsonOptions));
            }
            case "start_sunshine":
            {
                await _configLock.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    _config = _config with { HostModeEnabled = true };
                    SaveConfigToDisk(_config);
                    _sunshineConsecutiveRestarts = 0;
                    _lastSunshineStartUtc = DateTimeOffset.MinValue;
                    _sunshineCredsVerified = false;
                    EnsureSunshineRunning();
                }
                finally
                {
                    _configLock.Release();
                }

                _ = EnsureSunshineCredentialsVerifiedAsync(ct);
                var status = await QueryRuntimeStatusAsync(ct).ConfigureAwait(false);
                return new AgentIpcResponse(true, JsonSerializer.Serialize(status, IpcJsonOptions));
            }
            case "stop_sunshine":
            {
                await _configLock.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    _config = _config with { HostModeEnabled = false };
                    SaveConfigToDisk(_config);
                    StopSunshineProcesses();
                    _sunshineConsecutiveRestarts = 0;
                    _sunshineCredsVerified = false;
                }
                finally
                {
                    _configLock.Release();
                }

                var status = await QueryRuntimeStatusAsync(ct).ConfigureAwait(false);
                return new AgentIpcResponse(true, JsonSerializer.Serialize(status, IpcJsonOptions));
            }
            case "submit_local_pin":
            {
                AgentSubmitLocalPinPayload? pinReq;
                try
                {
                    pinReq = string.IsNullOrWhiteSpace(req.PayloadJson)
                        ? null
                        : JsonSerializer.Deserialize<AgentSubmitLocalPinPayload>(req.PayloadJson, IpcJsonOptions);
                }
                catch (JsonException)
                {
                    return new AgentIpcResponse(false, null, "配对请求 JSON 无效。");
                }

                if (pinReq is null)
                    return new AgentIpcResponse(false, null, "缺少 PIN 配对参数。");

                var (ok, msg, _) = await HandleRemotePairPinAsync(pinReq.Pin, pinReq.ClientName, remoteIp: null, ct).ConfigureAwait(false);
                return ok
                    ? new AgentIpcResponse(true, msg)
                    : new AgentIpcResponse(false, null, msg);
            }
            case "set_security_pin":
            {
                AgentSetSecurityPinPayload? pinPayload;
                try
                {
                    pinPayload = string.IsNullOrWhiteSpace(req.PayloadJson)
                        ? null
                        : JsonSerializer.Deserialize<AgentSetSecurityPinPayload>(req.PayloadJson, IpcJsonOptions);
                }
                catch (JsonException)
                {
                    return new AgentIpcResponse(false, null, "安全密码配置 JSON 无效。");
                }
                if (pinPayload is null)
                    return new AgentIpcResponse(false, null, "缺少安全密码配置。");

                await _configLock.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    if (!pinPayload.Required)
                    {
                        _config = _config with
                        {
                            SecurityPinRequired = false,
                            SecurityPinSalt = null,
                            SecurityPinHash = null,
                        };
                    }
                    else if (!string.IsNullOrEmpty(pinPayload.NewPin))
                    {
                        var (salt, hash) = SecurityPinHasher.HashPin(pinPayload.NewPin);
                        _config = _config with
                        {
                            SecurityPinRequired = true,
                            SecurityPinSalt = salt,
                            SecurityPinHash = hash,
                        };
                    }
                    else if (!string.IsNullOrEmpty(_config.SecurityPinHash))
                    {
                        _config = _config with { SecurityPinRequired = true };
                    }
                    else
                    {
                        return new AgentIpcResponse(false, null, "首次开启独立安全密码时必须设置安全密码。");
                    }

                    SaveConfigToDisk(_config);
                }
                catch (ArgumentException ex)
                {
                    return new AgentIpcResponse(false, null, ex.Message);
                }
                finally
                {
                    _configLock.Release();
                }

                _ = TrySendCheckinAsync(ct);
                var status = await QueryRuntimeStatusAsync(ct).ConfigureAwait(false);
                return new AgentIpcResponse(true, JsonSerializer.Serialize(status, IpcJsonOptions));
            }
            case "get_sunshine_creds":
            {
                await _configLock.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    if (!SecretProtector.TryUnprotect(_config.ProtectedSunshineAdminPassword, out var pass) || string.IsNullOrEmpty(pass))
                    {
                        var prov = ProvisionSunshineAndStartInternal(forceReprovision: true);
                        if (!prov.Ok)
                            return new AgentIpcResponse(false, null, prov.Error ?? "Sunshine 托管凭据尚未初始化。");

                        return new AgentIpcResponse(
                            true,
                            JsonSerializer.Serialize(new AgentSunshineCredsDto(prov.Username, prov.Password), IpcJsonOptions));
                    }

                    var user = string.IsNullOrWhiteSpace(_config.SunshineAdminUser)
                        ? SunshineManager.DefaultAdminUser
                        : _config.SunshineAdminUser;
                    return new AgentIpcResponse(
                        true,
                        JsonSerializer.Serialize(new AgentSunshineCredsDto(user, pass), IpcJsonOptions));
                }
                finally
                {
                    _configLock.Release();
                }
            }
            case AgentIpcConstants.CommandSetControllingState:
            {
                AgentSetControllingStatePayload? payload;
                try
                {
                    payload = string.IsNullOrWhiteSpace(req.PayloadJson)
                        ? null
                        : JsonSerializer.Deserialize<AgentSetControllingStatePayload>(req.PayloadJson, IpcJsonOptions);
                }
                catch (JsonException)
                {
                    return new AgentIpcResponse(false, null, "状态载荷 JSON 无效。");
                }
                if (payload is null)
                    return new AgentIpcResponse(false, null, "缺少状态载荷。");

                _sessionTracker.SetControllingOther(
                    payload.IsControlling,
                    ownerPid: payload.OwnerPid,
                    leaseTtlSeconds: payload.LeaseTtlSeconds,
                    sessionId: payload.SessionId);
                return new AgentIpcResponse(true);
            }
            case AgentIpcConstants.CommandResetSessionLocks:
            {
                Log("Received reset_session_locks command via IPC.");
                _sessionTracker.ForceResetAll();
                await RunHostSessionEndedCleanupAsync("ipc-reset-session-locks", ct).ConfigureAwait(false);
                return new AgentIpcResponse(true);
            }
            case "stop_self":
            {
                Log("Received graceful stop_self command via IPC.");
                _ = Task.Run(async () =>
                {
                    await Task.Delay(80).ConfigureAwait(false);
                    if (_onStopRequested is not null)
                        _onStopRequested();
                    else
                        await StopAsync().ConfigureAwait(false);
                });
                return new AgentIpcResponse(true);
            }
            default:
                return new AgentIpcResponse(false, null, $"未知命令：{req.Command}");
        }
    }

    private AgentPeerServerState BuildPeerServerState()
    {
        var cfg = _config;
        var sunshineExe = ResolveSunshineExe(cfg);
        var hostStatus = HostServiceManager.GetHostStatus(sunshineExe);
        SecretProtector.TryUnprotect(cfg.ProtectedAgentAuthKey, out var authKey);

        if (cfg.HostModeEnabled && hostStatus.SunshineInstalled && !hostStatus.SunshineRunning)
        {
            _ = Task.Run(EnsureSunshineRunning);
        }

        return new AgentPeerServerState(
            DeviceKey: cfg.DeviceKey ?? Environment.MachineName,
            Hostname: cfg.DeviceName ?? Environment.MachineName,
            SunshineReady: hostStatus.SunshineInstalled && hostStatus.SunshineRunning,
            SunshinePort: SunshineManager.DefaultStreamPort,
            AgentAuthKey: string.IsNullOrEmpty(authKey) ? null : authKey,
            SecurityPinRequired: cfg.SecurityPinRequired,
            SecurityPinSalt: cfg.SecurityPinSalt,
            SecurityPinHash: cfg.SecurityPinHash);
    }

    private async Task<(bool Success, string Message, string? ErrorCode)> HandleRemotePairPinAsync(
        string pin,
        string clientName,
        string? remoteIp,
        CancellationToken ct)
    {
        var cfg = _config;
        if (!cfg.HostModeEnabled)
            return (false, "目标电脑未开启「允许本机被控」。", "HOST_MODE_DISABLED");

        var result = await SunshineManager.SubmitPinWithSelfHealDetailedAsync(
            pin,
            clientName,
            getCredentials: () =>
            {
                var cur = _config;
                if (SecretProtector.TryUnprotect(cur.ProtectedSunshineAdminPassword, out var pass) && !string.IsNullOrEmpty(pass))
                {
                    var user = string.IsNullOrWhiteSpace(cur.SunshineAdminUser)
                        ? SunshineManager.DefaultAdminUser
                        : cur.SunshineAdminUser;
                    return (user, pass);
                }
                return null;
            },
            reprovisionAndStartAsync: token => ProvisionSunshineAndStartAsync(forceReprovision: true, token),
            wakeHostAsync: async () =>
            {
                var res = await ProvisionSunshineAndStartAsync(forceReprovision: false, ct).ConfigureAwait(false);
                return res.Ok;
            },
            baseUri: null,
            httpClient: null,
            ct: ct,
            remoteClientIp: remoteIp).ConfigureAwait(false);

        if (result.Success)
        {
            _sunshineCredsVerified = true;
            return (true, result.Message, null);
        }

        if (result.SunshineRestarted)
        {
            _sunshineCredsVerified = true;
            return (false, result.Message, AgentIpcConstants.ErrorSunshineReprovisionedRetry);
        }

        return (false, result.Message, "SUNSHINE_PAIR_FAILED");
    }

    private async Task ApplyConfigPayloadAsync(AgentApplyConfigPayload payload, CancellationToken ct)
    {
        await _configLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var protectedAuthKey = string.IsNullOrEmpty(payload.AgentAuthKey)
                ? null
                : SecretProtector.ProtectLocalMachine(payload.AgentAuthKey);
            var protectedToken = string.IsNullOrEmpty(payload.SyncSessionToken)
                ? null
                : SecretProtector.ProtectLocalMachine(payload.SyncSessionToken);

            EasyTierConfig? storedEasyTier = payload.EasyTier;
            if (storedEasyTier is not null && !string.IsNullOrEmpty(storedEasyTier.NetworkSecret))
            {
                var plainSecret = storedEasyTier.NetworkSecret;
                if (SecretProtector.TryUnprotect(plainSecret, out var unwrapped) && !string.IsNullOrEmpty(unwrapped))
                    plainSecret = unwrapped;

                storedEasyTier = storedEasyTier with
                {
                    NetworkSecret = SecretProtector.ProtectLocalMachine(plainSecret),
                };
            }

            var updated = _config with
            {
                EasyTierExecutablePath = payload.EasyTierExecutablePath ?? _config.EasyTierExecutablePath,
                SunshineExecutablePath = payload.SunshineExecutablePath ?? _config.SunshineExecutablePath,
                EasyTier = storedEasyTier,
                HostModeEnabled = payload.HostModeEnabled,
                DeviceKey = payload.DeviceKey ?? _config.DeviceKey,
                DeviceName = payload.DeviceName ?? _config.DeviceName,
                AccountId = payload.AccountId,
                ProtectedAgentAuthKey = protectedAuthKey,
                AgentPort = payload.AgentPort > 0 ? payload.AgentPort : AgentIpcConstants.DefaultAgentPort,
                SecurityPinRequired = payload.SecurityPinRequired,
                SecurityPinSalt = payload.SecurityPinSalt ?? _config.SecurityPinSalt,
                SecurityPinHash = payload.SecurityPinHash ?? _config.SecurityPinHash,
                SyncServerUrl = payload.SyncServerUrl,
                SyncServerCertThumbprint = payload.SyncServerCertThumbprint,
                ProtectedSyncSessionToken = protectedToken,
            };

            if (!string.Equals(_config.SunshineExecutablePath, updated.SunshineExecutablePath, StringComparison.Ordinal) ||
                (!_config.HostModeEnabled && updated.HostModeEnabled))
            {
                _sunshineCredsVerified = false;
            }

            _config = updated;
            SaveConfigToDisk(updated);
            await ReconcileManagedProcessesAsync(forceRestartEasyTier: false, ct).ConfigureAwait(false);
        }
        finally
        {
            _configLock.Release();
        }
    }

    private async Task ReconcileManagedProcessesAsync(bool forceRestartEasyTier, CancellationToken ct)
    {
        await ReconcileEasyTierAsync(forceRestartEasyTier, ct).ConfigureAwait(false);

        if (_config.HostModeEnabled)
            EnsureSunshineRunning();
    }

    private async Task ReconcileEasyTierAsync(bool forceRestart, CancellationToken ct)
    {
        var etCfg = UnprotectEasyTierConfig(_config.EasyTier);
        var coreExe = ResolveEasyTierExe(_config);
        if (etCfg is not { Enabled: true } || string.IsNullOrEmpty(coreExe))
            return;

        try
        {
            var validated = EasyTierConfig.Validate(etCfg);
            var fingerprint = $"{coreExe}|{validated.NetworkName}|{validated.NetworkSecret}|{validated.PeerUrl}|{validated.FallbackPeerUrl ?? ""}|{validated.AutoAssignIpv4}|{validated.VirtualIpv4}";

            if (forceRestart || (!string.Equals(fingerprint, _lastAppliedEasyTierFingerprint, StringComparison.Ordinal) && EasyTierManager.IsMeshRunning()))
            {
                EasyTierManager.StopMesh();
                await Task.Delay(250, ct).ConfigureAwait(false);
            }

            if (!EasyTierManager.IsMeshRunning())
            {
                if (EasyTierManager.StartMesh(coreExe, validated))
                {
                    Log($"Started EasyTier mesh ({validated.NetworkName}, staticIp={validated.VirtualIpv4 ?? "dhcp"}, fallback={validated.FallbackPeerUrl ?? "none"}).");
                }
                else
                {
                    _lastError = "EasyTier 进程启动失败。";
                }
            }

            _lastAppliedEasyTierFingerprint = fingerprint;
        }
        catch (Exception ex)
        {
            _lastError = $"EasyTier 启动异常：{ex.Message}";
            Log($"EasyTier reconcile failed: {ex.Message}");
        }
    }

    private async Task<(bool Ok, string Username, string Password, string? Error)> ProvisionSunshineAndStartAsync(
        bool forceReprovision,
        CancellationToken ct)
    {
        await _configLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            return ProvisionSunshineAndStartInternal(forceReprovision);
        }
        finally
        {
            _configLock.Release();
        }
    }

    private void EnsureSunshineRunning() => _ = ProvisionSunshineAndStartInternal(forceReprovision: false);

    private (bool Ok, string Username, string Password, string? Error) ProvisionSunshineAndStartInternal(bool forceReprovision)
    {
        var adminUser = string.IsNullOrWhiteSpace(_config.SunshineAdminUser)
            ? SunshineManager.DefaultAdminUser
            : _config.SunshineAdminUser;

        var sunshineExe = ResolveSunshineExe(_config);
        if (string.IsNullOrEmpty(sunshineExe))
            return (false, adminUser, "", "未检测到 Sunshine 安装程序。");

        try
        {
            var activeUser = _isSystemService && AgentIpcConstants.IsLinuxRoot()
                ? LinuxUserSessionDiscovery.DiscoverActiveUserSession()
                : null;

            EnsureSunshineConfigPrepared(sunshineExe, activeUser);

            string? existingPass = null;
            var hasCreds = !string.IsNullOrEmpty(_config.SunshineAdminUser) &&
                           SecretProtector.TryUnprotect(_config.ProtectedSunshineAdminPassword, out existingPass) &&
                           !string.IsNullOrEmpty(existingPass);

            var effectivePass = existingPass ?? "";
            if (forceReprovision || !hasCreds)
            {
                var generatedPass = SunshineManager.GenerateRandomPassword();
                var (ok, message) = ProvisionSunshineCredentials(sunshineExe, SunshineManager.DefaultAdminUser, generatedPass, activeUser);
                if (!ok)
                {
                    _lastError = message;
                    Log($"ProvisionSunshineCredentials failed: {message}");
                    return (false, SunshineManager.DefaultAdminUser, "", message);
                }

                adminUser = SunshineManager.DefaultAdminUser;
                effectivePass = generatedPass;
                _config = _config with
                {
                    SunshineAdminUser = adminUser,
                    ProtectedSunshineAdminPassword = SecretProtector.ProtectLocalMachine(generatedPass),
                };
                SaveConfigToDisk(_config);
                Log(forceReprovision
                    ? "Re-provisioned auto-managed Sunshine admin credentials."
                    : "Initialized auto-managed Sunshine admin credentials.");
            }

            var hostStatus = HostServiceManager.GetHostStatus(sunshineExe);
            if (hostStatus.SunshineRunning)
            {
                if (_lastSunshineStartUtc != DateTimeOffset.MinValue &&
                    DateTimeOffset.UtcNow - _lastSunshineStartUtc >= TimeSpan.FromSeconds(60))
                {
                    _sunshineConsecutiveRestarts = 0;
                }
                return (true, adminUser, effectivePass, null);
            }

            if (forceReprovision)
            {
                _sunshineConsecutiveRestarts = 0;
                _lastSunshineStartUtc = DateTimeOffset.MinValue;
            }

            var backoffSeconds = Math.Min(300, 30 * (1 << Math.Min(_sunshineConsecutiveRestarts, 3)));
            if (_sunshineConsecutiveRestarts > 0 &&
                DateTimeOffset.UtcNow - _lastSunshineStartUtc < TimeSpan.FromSeconds(backoffSeconds))
            {
                return (false, adminUser, effectivePass, "Sunshine 正在重启退避冷却中，请稍后重试。");
            }

            _lastSunshineStartUtc = DateTimeOffset.UtcNow;
            _sunshineConsecutiveRestarts++;

            if (_isSystemService && AgentIpcConstants.IsLinuxRoot())
            {
                if (activeUser is null)
                {
                    Log("Skipped starting Sunshine in system service (no active desktop user session discovered).");
                    return (false, adminUser, effectivePass, "当前处于无活动桌面用户会话状态，暂无法拉起 Sunshine。");
                }

                if (StartSunshineAsUser(sunshineExe, activeUser))
                {
                    Log($"Started Sunshine host process as desktop user '{activeUser.UserName}'.");
                    return (true, adminUser, effectivePass, null);
                }

                _lastError = "以桌面用户身份启动 Sunshine 失败。";
                return (false, adminUser, effectivePass, _lastError);
            }

            HostServiceManager.StartSunshineHost(sunshineExe);
            Log("Started Sunshine host process.");
            return (true, adminUser, effectivePass, null);
        }
        catch (Exception ex) when (ex is IOException or Win32Exception or InvalidOperationException or ArgumentException)
        {
            _lastError = $"Sunshine 自动托管失败：{ex.Message}";
            Log($"EnsureSunshineRunning error: {ex.Message}");
            return (false, adminUser, "", _lastError);
        }
    }

    private void EnsureSunshineConfigPrepared(string sunshineExe, LinuxActiveUserSession? activeUser)
    {
        var isManaged = SunshineManager.IsManagedSunshinePath(sunshineExe);
        if (activeUser is not null)
        {
            var userSunshineDir = Path.Combine(activeUser.HomeDirectory, ".config", "sunshine");
            var userConfigPath = Path.Combine(userSunshineDir, "sunshine.conf");
            SunshineManager.EnsureSafeLocalConfig(userConfigPath, isManaged);
            TryChownRecursiveBestEffort(userSunshineDir, activeUser.Uid, activeUser.Gid);
            return;
        }

        var configPath = SunshineManager.ResolveConfigPath(sunshineExe);
        SunshineManager.EnsureSafeLocalConfig(configPath, isManaged);
    }

    private (bool Ok, string Message) ProvisionSunshineCredentials(
        string sunshineExe,
        string username,
        string password,
        LinuxActiveUserSession? activeUser)
    {
        if (activeUser is null)
            return SunshineManager.ProvisionCredentialsSync(sunshineExe, username, password);

        if (string.IsNullOrWhiteSpace(username) || username.Any(char.IsControl) || username.Any(char.IsWhiteSpace))
            return (false, "Sunshine 用户名格式无效。");
        if (string.IsNullOrWhiteSpace(password) || password.Any(char.IsControl) || password.Any(char.IsWhiteSpace))
            return (false, "Sunshine 密码格式无效。");

        try
        {
            StopSunshineProcesses();

            var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(5);
            while (DateTime.UtcNow < deadline && HostServiceManager.GetHostStatus(sunshineExe).SunshineRunning)
                Thread.Sleep(200);

            var startInfo = BuildRunUserStartInfo(activeUser, sunshineExe, ["--creds", username, password], redirectOutput: true);
            using var proc = Process.Start(startInfo);
            if (proc is null)
                return (false, "无法启动 Sunshine 凭据配置进程。");

            if (!proc.WaitForExit(8000))
            {
                try { proc.Kill(entireProcessTree: true); } catch { }
                return (false, "配置 Sunshine 管理员凭据超时。");
            }

            if (proc.ExitCode != 0)
            {
                var stderr = "";
                try { stderr = proc.StandardError.ReadToEnd().Trim(); } catch { }
                return (false, string.IsNullOrEmpty(stderr)
                    ? $"Sunshine 凭据配置失败（退出码 {proc.ExitCode}）。"
                    : $"Sunshine 凭据配置失败：{stderr}");
            }

            return (true, "已同步 Sunshine 托管凭据。");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidOperationException or Win32Exception)
        {
            return (false, $"配置 Sunshine 凭据失败：{ex.Message}");
        }
    }

    private bool StartSunshineAsUser(string sunshineExe, LinuxActiveUserSession user)
    {
        try
        {
            var si = BuildRunUserStartInfo(user, sunshineExe, [], redirectOutput: false);
            using var proc = Process.Start(si);
            return proc is not null;
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or InvalidOperationException)
        {
            Log($"StartSunshineAsUser failed: {ex.Message}");
            return false;
        }
    }

    private static ProcessStartInfo BuildRunUserStartInfo(
        LinuxActiveUserSession user,
        string executablePath,
        string[] arguments,
        bool redirectOutput)
    {
        var si = new ProcessStartInfo("runuser")
        {
            WorkingDirectory = Path.GetDirectoryName(executablePath) ?? user.HomeDirectory,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = redirectOutput,
            RedirectStandardError = redirectOutput,
        };

        si.ArgumentList.Add("-u");
        si.ArgumentList.Add(user.UserName);
        si.ArgumentList.Add("--");
        si.ArgumentList.Add("env");
        si.ArgumentList.Add($"HOME={user.HomeDirectory}");
        si.ArgumentList.Add($"USER={user.UserName}");
        si.ArgumentList.Add($"LOGNAME={user.UserName}");
        si.ArgumentList.Add($"XDG_RUNTIME_DIR={user.RuntimeDir}");
        si.ArgumentList.Add($"XDG_CONFIG_HOME={Path.Combine(user.HomeDirectory, ".config")}");
        si.ArgumentList.Add($"XDG_DATA_HOME={Path.Combine(user.HomeDirectory, ".local", "share")}");
        si.ArgumentList.Add($"XDG_SESSION_TYPE={user.SessionType}");
        if (!string.IsNullOrEmpty(user.Display))
            si.ArgumentList.Add($"DISPLAY={user.Display}");
        if (!string.IsNullOrEmpty(user.WaylandDisplay))
            si.ArgumentList.Add($"WAYLAND_DISPLAY={user.WaylandDisplay}");
        if (!string.IsNullOrEmpty(user.XAuthority))
            si.ArgumentList.Add($"XAUTHORITY={user.XAuthority}");
        if (!string.IsNullOrEmpty(user.DbusAddress))
            si.ArgumentList.Add($"DBUS_SESSION_BUS_ADDRESS={user.DbusAddress}");
        if (!string.IsNullOrEmpty(user.SessionId))
            si.ArgumentList.Add($"XDG_SESSION_ID={user.SessionId}");

        si.ArgumentList.Add(executablePath);
        foreach (var arg in arguments)
            si.ArgumentList.Add(arg);

        return si;
    }

    private void StopSunshineProcesses()
    {
        HostServiceManager.StopSunshineHost();

        var sunshineExe = ResolveSunshineExe(_config);
        if (!string.IsNullOrEmpty(sunshineExe))
        {
            var fileName = Path.GetFileName(sunshineExe);
            if (fileName.EndsWith(".AppImage", StringComparison.OrdinalIgnoreCase))
            {
                var dir = Path.GetDirectoryName(sunshineExe);
                if (!string.IsNullOrEmpty(dir))
                    HostServiceManager.StopProcessesUnderDirectory(Path.GetFileNameWithoutExtension(fileName), dir);
            }
        }
    }

    private async Task EnsureSunshineCredentialsVerifiedAsync(CancellationToken ct)
    {
        var cfg = _config;
        if (!cfg.HostModeEnabled || _sunshineCredsVerified)
            return;

        var sunshineExe = ResolveSunshineExe(cfg);
        if (string.IsNullOrEmpty(sunshineExe))
            return;

        try
        {
            string? pass = null;
            var hasCreds = !string.IsNullOrWhiteSpace(cfg.SunshineAdminUser) &&
                           SecretProtector.TryUnprotect(cfg.ProtectedSunshineAdminPassword, out pass) &&
                           !string.IsNullOrEmpty(pass);

            if (!hasCreds)
            {
                var prov = await ProvisionSunshineAndStartAsync(forceReprovision: true, ct).ConfigureAwait(false);
                if (!prov.Ok)
                    return;

                pass = prov.Password;
                cfg = _config;
            }

            var user = string.IsNullOrWhiteSpace(cfg.SunshineAdminUser)
                ? SunshineManager.DefaultAdminUser
                : cfg.SunshineAdminUser;

            var probe = await SunshineManager.VerifyLocalCredentialsAsync(user, pass!, ct: ct).ConfigureAwait(false);
            if (!probe.Reachable)
                return;

            if (probe.Authorized)
            {
                _sunshineCredsVerified = true;
                Log("Verified Sunshine local Web API credentials.");
                return;
            }

            Log("Detected stale Sunshine Web API credentials; reprovisioning...");
            var healed = await ProvisionSunshineAndStartAsync(forceReprovision: true, ct).ConfigureAwait(false);
            if (!healed.Ok)
                return;

            var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(12);
            while (DateTime.UtcNow < deadline && !ct.IsCancellationRequested)
            {
                var retryProbe = await SunshineManager.VerifyLocalCredentialsAsync(healed.Username, healed.Password, ct: ct).ConfigureAwait(false);
                if (retryProbe.Reachable && retryProbe.Authorized)
                {
                    _sunshineCredsVerified = true;
                    Log("Re-provisioned and verified Sunshine local Web API credentials.");
                    return;
                }
                await Task.Delay(350, ct).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            Log($"EnsureSunshineCredentialsVerifiedAsync warning: {ex.Message}");
        }
    }

    private async Task<AgentRuntimeStatus> QueryRuntimeStatusAsync(CancellationToken ct)
    {
        var cfg = _config;
        var coreExe = ResolveEasyTierExe(cfg);
        var sunshineExe = ResolveSunshineExe(cfg);
        var etCfg = UnprotectEasyTierConfig(cfg.EasyTier) ?? new EasyTierConfig();
        var etStatus = await EasyTierManager.QueryStatusAsync(coreExe, etCfg, ct).ConfigureAwait(false);
        var hostStatus = HostServiceManager.GetHostStatus(sunshineExe);

        var sunshineManagedReady = hostStatus.SunshineInstalled &&
                                   hostStatus.SunshineRunning &&
                                   !string.IsNullOrEmpty(cfg.ProtectedSunshineAdminPassword);

        return new AgentRuntimeStatus(
            ServiceRunning: true,
            IsSystemService: _isSystemService,
            EasyTierRunning: etStatus.Running,
            EasyTierVirtualIpv4: etStatus.VirtualIpv4,
            EasyTierPeers: etStatus.Peers,
            EasyTierDetail: etStatus.DetailMessage,
            SunshineRunning: hostStatus.SunshineRunning,
            SunshineManagedReady: sunshineManagedReady,
            AgentPort: _peerServer?.BoundPort is > 0 ? _peerServer.BoundPort : cfg.AgentPort,
            HostModeEnabled: cfg.HostModeEnabled,
            SecurityPinRequired: cfg.SecurityPinRequired,
            LastCheckinUtc: _lastCheckinUtc,
            LastError: _lastError);
    }

    private async Task RunSessionWatchdogLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                await Task.Delay(SessionWatchdogInterval, ct).ConfigureAwait(false);
                var expiredSessionId = _sessionTracker.PruneExpiredIncoming();
                if (!string.IsNullOrEmpty(expiredSessionId))
                {
                    Log($"Incoming session lease '{expiredSessionId}' expired; running unified host cleanup.");
                    await RunHostSessionEndedCleanupAsync($"lease-expired:{expiredSessionId}", ct).ConfigureAwait(false);
                }
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (Exception ex)
            {
                Log($"Session watchdog error: {ex.Message}");
            }
        }
    }

    private async Task RunHostSessionEndedCleanupAsync(string reason, CancellationToken ct)
    {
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
                var dispRes = await _hostOps.RestoreDisplayModeAsync(cleanupCts.Token).ConfigureAwait(false);
                if (dispRes.Changed || !dispRes.Ok)
                    Log($"Host cleanup ({reason}) display restore: ok={dispRes.Ok}, changed={dispRes.Changed}, msg={dispRes.Message}");
            }
            catch (Exception ex)
            {
                Log($"Host cleanup ({reason}) display restore warning: {ex.Message}");
            }

            try
            {
                await TryCancelOrphanedSunshineStreamAsync(cleanupCts.Token).ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                Log($"Host cleanup ({reason}) Sunshine close warning: {ex.Message}");
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (ObjectDisposedException)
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

    private async Task TryCancelOrphanedSunshineStreamAsync(CancellationToken ct)
    {
        var cfg = _config;
        if (!SecretProtector.TryUnprotect(cfg.ProtectedSunshineAdminPassword, out var password) ||
            string.IsNullOrEmpty(password))
        {
            return;
        }

        var username = string.IsNullOrWhiteSpace(cfg.SunshineAdminUser)
            ? SunshineManager.DefaultAdminUser
            : cfg.SunshineAdminUser;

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
            Log($"Sunshine /api/apps/close returned HTTP {(int)response.StatusCode}.");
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

    private async Task RunHeartbeatLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                await TrySendCheckinAsync(ct).ConfigureAwait(false);
                await ReconcileManagedProcessesAsync(forceRestartEasyTier: false, ct).ConfigureAwait(false);
                if (_config.HostModeEnabled && !_sunshineCredsVerified)
                    await EnsureSunshineCredentialsVerifiedAsync(ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (Exception ex)
            {
                Log($"Heartbeat error: {ex.Message}");
            }

            try
            {
                await Task.Delay(HeartbeatInterval, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                break;
            }
        }
    }

    private async Task TrySendCheckinAsync(CancellationToken ct)
    {
        var cfg = _config;
        if (string.IsNullOrWhiteSpace(cfg.SyncServerUrl) ||
            string.IsNullOrWhiteSpace(cfg.DeviceKey) ||
            !SecretProtector.TryUnprotect(cfg.ProtectedSyncSessionToken, out var token) ||
            string.IsNullOrEmpty(token))
        {
            return;
        }

        var net = HostServiceManager.GetLocalNetworkInfo();
        var gpus = HostServiceManager.DetectGpuEncoders();
        var hostStatus = HostServiceManager.GetHostStatus(ResolveSunshineExe(cfg));
        var req = new SyncCheckinRequest(
            DeviceKey: cfg.DeviceKey,
            Name: cfg.DeviceName ?? net.HostName,
            Hostname: net.HostName,
            LanIpv4: net.IPv4Addresses.FirstOrDefault(),
            LanIpv6: net.IPv6Addresses.FirstOrDefault(),
            SunshineReady: hostStatus.SunshineInstalled && hostStatus.SunshineRunning,
            SunshinePort: SunshineManager.DefaultStreamPort,
            AgentPort: cfg.AgentPort > 0 ? cfg.AgentPort : AgentIpcConstants.DefaultAgentPort,
            SecurityPinRequired: cfg.SecurityPinRequired,
            GpuEncoder: gpus.FirstOrDefault()?.EncoderName,
            OsVersion: AgentIpcConstants.GetOsVersionDisplay());

        var result = await _syncClient.CheckinDeviceAsync(
            cfg.SyncServerUrl,
            token,
            req,
            cfg.SyncServerCertThumbprint,
            allowTrustOnFirstUse: false,
            ct).ConfigureAwait(false);

        _lastCheckinUtc = result.ServerTimeUtc;
        _lastError = null;

        var assignedIp = result.Device.VirtualIpv4;
        if (!string.IsNullOrWhiteSpace(assignedIp))
        {
            await _configLock.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                var latestCfg = _config;
                if (latestCfg.EasyTier is { } etCfg &&
                    !string.Equals(StripCidr(etCfg.VirtualIpv4), assignedIp, StringComparison.Ordinal))
                {
                    var updatedEt = etCfg with
                    {
                        Enabled = true,
                        AutoAssignIpv4 = false,
                        VirtualIpv4 = $"{assignedIp}/24",
                    };
                    _config = latestCfg with { EasyTier = updatedEt };
                    SaveConfigToDisk(_config);
                    await ReconcileEasyTierAsync(forceRestart: true, ct).ConfigureAwait(false);
                }
            }
            finally
            {
                _configLock.Release();
            }
        }
    }

    private void LoadConfigFromDisk()
    {
        if (!File.Exists(_configPath))
        {
            _config = new AgentConfigDocument();
            return;
        }

        try
        {
            var loaded = JsonSerializer.Deserialize<AgentConfigDocument>(File.ReadAllText(_configPath, Encoding.UTF8), FileJsonOptions);
            _config = loaded ?? new AgentConfigDocument();
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
        {
            Log($"Failed to load agent-config.json: {ex.Message}");
            _config = new AgentConfigDocument();
        }
    }

    private void SaveConfigToDisk(AgentConfigDocument config)
    {
        var dir = Path.GetDirectoryName(_configPath);
        if (!string.IsNullOrEmpty(dir))
            Directory.CreateDirectory(dir);

        var tmp = _configPath + "." + Guid.NewGuid().ToString("N") + ".tmp";
        var json = JsonSerializer.Serialize(config, FileJsonOptions);
        try
        {
            var options = new FileStreamOptions
            {
                Mode = FileMode.CreateNew,
                Access = FileAccess.Write,
                Share = FileShare.None,
            };
            if (OperatingSystem.IsLinux())
                options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;

            using (var fs = new FileStream(tmp, options))
            using (var writer = new StreamWriter(fs, new UTF8Encoding(false)))
            {
                writer.Write(json);
                writer.Flush();
            }

            File.Move(tmp, _configPath, overwrite: true);
            if (OperatingSystem.IsLinux())
                File.SetUnixFileMode(_configPath, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        }
        finally
        {
            if (File.Exists(tmp))
            {
                try { File.Delete(tmp); } catch { }
            }
        }
    }

    private static EasyTierConfig? UnprotectEasyTierConfig(EasyTierConfig? cfg)
    {
        if (cfg is null)
            return null;

        if (!SecretProtector.TryUnprotect(cfg.NetworkSecret, out var plainSecret))
            plainSecret = cfg.NetworkSecret;

        return cfg with { NetworkSecret = plainSecret };
    }

    private string? ResolveEasyTierExe(AgentConfigDocument cfg)
    {
        var found = EasyTierManager.FindCoreExecutable(cfg.EasyTierExecutablePath, null);
        if (found is not null)
            return found;

        if (_isSystemService && AgentIpcConstants.IsLinuxRoot())
        {
            var active = LinuxUserSessionDiscovery.DiscoverActiveUserSession();
            if (active is not null)
            {
                var userCandidate = Path.Combine(active.HomeDirectory, ".local", "share", "remotedesk", "engines", "easytier", "easytier-core");
                if (File.Exists(userCandidate))
                    return userCandidate;
            }
        }

        return null;
    }

    private string? ResolveSunshineExe(AgentConfigDocument cfg)
    {
        var found = HostServiceManager.FindSunshineExecutable(cfg.SunshineExecutablePath, null);
        if (found is not null)
            return found;

        if (_isSystemService && AgentIpcConstants.IsLinuxRoot())
        {
            var active = LinuxUserSessionDiscovery.DiscoverActiveUserSession();
            if (active is not null)
            {
                var userDir = Path.Combine(active.HomeDirectory, ".local", "share", "remotedesk", "engines", "sunshine");
                var direct = Path.Combine(userDir, "sunshine");
                if (File.Exists(direct))
                    return direct;

                if (Directory.Exists(userDir))
                {
                    try
                    {
                        var appImage = Directory.GetFiles(userDir, "*.AppImage")
                            .OrderBy(p => p, StringComparer.OrdinalIgnoreCase)
                            .FirstOrDefault();
                        if (appImage is not null)
                            return appImage;
                    }
                    catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                    {
                    }
                }
            }
        }

        return null;
    }

    private static string StripCidr(string? ip)
    {
        if (string.IsNullOrWhiteSpace(ip))
            return "";
        var slash = ip.IndexOf('/');
        return slash >= 0 ? ip[..slash].Trim() : ip.Trim();
    }

    private void DeleteIpcSocketBestEffort()
    {
        try
        {
            if (File.Exists(_ipcSocketPath))
                File.Delete(_ipcSocketPath);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }
    }

    private static void TryChownRecursiveBestEffort(string dirPath, uint uid, uint gid)
    {
        if (!OperatingSystem.IsLinux())
            return;

        try
        {
            _ = chown(dirPath, uid, gid);
            foreach (var entry in Directory.EnumerateFileSystemEntries(dirPath))
                _ = chown(entry, uid, gid);
        }
        catch
        {
        }
    }

    private static void Log(string message)
    {
        try
        {
            var line = $"[{DateTimeOffset.Now:yyyy-MM-dd HH:mm:ss}] {message}{Environment.NewLine}";
            File.AppendAllText(AgentIpcConstants.GetAgentLogPath(), line, Encoding.UTF8);
        }
        catch
        {
        }
    }

    [DllImport("libc", SetLastError = true)]
    private static extern int chown(string pathname, uint owner, uint group);
}
