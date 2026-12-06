using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Net;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.Json;

namespace RemoteDesk;

[System.Runtime.Versioning.SupportedOSPlatform("windows")]
internal sealed class AgentDaemonRuntime : IDisposable
{
    private static readonly JsonSerializerOptions FileJsonOptions = new(JsonSerializerDefaults.Web)
    {
        WriteIndented = true,
    };

    private static readonly JsonSerializerOptions IpcJsonOptions = new(JsonSerializerDefaults.Web);

    private readonly SemaphoreSlim _configLock = new(1, 1);
    private readonly object _sunshineReconcileLock = new();
    private readonly SyncApiClient _syncClient = new();
    private readonly bool _isSystemService;
    private readonly HostSystemOperations _hostOps;
    private readonly PeerSessionLeaseTracker _sessionTracker = new();

    private AgentConfigDocument _config = new();
    private AgentPeerServer? _peerServer;
    private CancellationTokenSource? _cts;
    private Task? _pipeLoopTask;
    private Task? _checkinLoopTask;
    private Task? _sessionWatchdogTask;
    private int _sessionReconcileRunning;
    private int _sessionReconcileRequested;
    private string? _lastAppliedEasyTierFingerprint;
    private DateTimeOffset _lastSunshineStartUtc = DateTimeOffset.MinValue;
    private int _sunshineConsecutiveRestarts;
    private volatile bool _sunshineCredsVerified;
    private long? _lastCheckinUtc;
    private string? _lastError;

    public AgentDaemonRuntime(bool isSystemService)
    {
        _isSystemService = isSystemService;
        _hostOps = new HostSystemOperations(isSystemService, Log);
    }

    public async Task StartAsync(CancellationToken externalCt = default)
    {
        Directory.CreateDirectory(AgentIpcConstants.GetProgramDataDirectory());
        Directory.CreateDirectory(Path.GetDirectoryName(AgentIpcConstants.GetAgentLogPath())!);
        Log($"AgentDaemonRuntime starting (systemService={_isSystemService}).");

        _cts = CancellationTokenSource.CreateLinkedTokenSource(externalCt);
        LoadConfigFromDisk();
        await ReconcileManagedProcessesAsync(forceRestartEasyTier: false, _cts.Token).ConfigureAwait(false);
        StartPeerServer();

        _ = Task.Run(() => EnsureSunshineCredentialsVerifiedAsync(_cts.Token), _cts.Token);
        _pipeLoopTask = Task.Run(() => RunPipeServerLoopAsync(_cts.Token), _cts.Token);
        _checkinLoopTask = Task.Run(() => RunHeartbeatLoopAsync(_cts.Token), _cts.Token);
        _sessionWatchdogTask = Task.Run(() => RunSessionWatchdogLoopAsync(_cts.Token), _cts.Token);
    }

    public async Task StopAsync()
    {
        Log("AgentDaemonRuntime stopping...");
        try
        {
            _cts?.Cancel();
        }
        catch (ObjectDisposedException)
        {
        }

        _peerServer?.Stop();

        var tasks = new List<Task>();
        if (_pipeLoopTask is not null) tasks.Add(_pipeLoopTask);
        if (_checkinLoopTask is not null) tasks.Add(_checkinLoopTask);
        if (_sessionWatchdogTask is not null) tasks.Add(_sessionWatchdogTask);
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
        _hostOps.StopManagedSunshineProcesses(managedSunshineExe);

        Log("AgentDaemonRuntime stopped.");
    }

    public void NotifySessionChanged(uint wtsEventType)
    {
        var eventName = wtsEventType switch
        {
            0x1 => "WTS_CONSOLE_CONNECT",
            0x2 => "WTS_CONSOLE_DISCONNECT",
            0x5 => "WTS_SESSION_LOGON",
            0x6 => "WTS_SESSION_LOGOFF",
            _ => $"0x{wtsEventType:X}",
        };
        Log($"Received Windows session change event: {eventName}.");

        var cts = _cts;
        if (cts is null || cts.IsCancellationRequested)
            return;

        Interlocked.Exchange(ref _sessionReconcileRequested, 1);
        if (Interlocked.CompareExchange(ref _sessionReconcileRunning, 1, 0) == 0)
        {
            _ = Task.Run(() => RunCoalescedSessionReconcileAsync(cts.Token));
        }
    }

    private async Task RunCoalescedSessionReconcileAsync(CancellationToken ct)
    {
        var ownsRunningFlag = true;
        try
        {
            while (!ct.IsCancellationRequested)
            {
                Interlocked.Exchange(ref _sessionReconcileRequested, 0);

                // Allow Windows session switching to settle before reading WTSGetActiveConsoleSessionId().
                await Task.Delay(350, ct).ConfigureAwait(false);

                await _configLock.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    if (_config.HostModeEnabled)
                        EnsureSunshineRunning();
                }
                finally
                {
                    _configLock.Release();
                }

                if (Volatile.Read(ref _sessionReconcileRequested) != 0)
                    continue;

                ownsRunningFlag = false;
                Interlocked.Exchange(ref _sessionReconcileRunning, 0);

                if (Volatile.Read(ref _sessionReconcileRequested) != 0 &&
                    !ct.IsCancellationRequested &&
                    Interlocked.CompareExchange(ref _sessionReconcileRunning, 1, 0) == 0)
                {
                    ownsRunningFlag = true;
                    continue;
                }

                break;
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception ex)
        {
            Log($"Session-change Sunshine reconciliation error: {ex.Message}");
        }
        finally
        {
            if (ownsRunningFlag)
                Interlocked.Exchange(ref _sessionReconcileRunning, 0);
        }
    }

    public void Dispose()
    {
        _peerServer?.Dispose();
        _hostOps.Dispose();
        _cts?.Dispose();
        _configLock.Dispose();
    }

    private void StartPeerServer()
    {
        _peerServer?.Dispose();
        _peerServer = new AgentPeerServer(
            BuildPeerServerState,
            HandleRemotePairPinAsync,
            _hostOps.CreatePeerFeatureHandlers(onSessionEndedAsync: HandlePeerSessionEndedAsync),
            _sessionTracker);
        try
        {
            var port = _config.AgentPort > 0 ? _config.AgentPort : AgentIpcConstants.DefaultAgentPort;
            _peerServer.Start(IPAddress.Any, port);
            Log($"AgentPeerServer listening on 0.0.0.0:{_peerServer.BoundPort}.");
        }
        catch (Exception ex)
        {
            _lastError = $"节点控制端口启动失败：{ex.Message}";
            Log($"Failed to start AgentPeerServer: {ex}");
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
            _ = Task.Run(() => EnsureSunshineRunning());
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

    private async Task RunPipeServerLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            NamedPipeServerStream? pipe = null;
            try
            {
                var pipeSecurity = CreatePipeSecurity();
                pipe = NamedPipeServerStreamAcl.Create(
                    AgentIpcConstants.PipeName,
                    PipeDirection.InOut,
                    NamedPipeServerStream.MaxAllowedServerInstances,
                    PipeTransmissionMode.Byte,
                    PipeOptions.Asynchronous,
                    inBufferSize: 64 * 1024,
                    outBufferSize: 64 * 1024,
                    pipeSecurity);

                await pipe.WaitForConnectionAsync(ct).ConfigureAwait(false);
                var connectedPipe = pipe;
                pipe = null;
                _ = Task.Run(() => HandlePipeClientAsync(connectedPipe, ct), ct);
            }
            catch (OperationCanceledException)
            {
                pipe?.Dispose();
                break;
            }
            catch (Exception ex)
            {
                pipe?.Dispose();
                Log($"Pipe accept error: {ex.Message}");
                await Task.Delay(500, ct).ConfigureAwait(false);
            }
        }
    }

    private async Task HandlePipeClientAsync(NamedPipeServerStream pipe, CancellationToken ct)
    {
        using (pipe)
        {
            try
            {
                using var reader = new StreamReader(pipe, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);
                using var writer = new StreamWriter(pipe, new UTF8Encoding(false), leaveOpen: true) { AutoFlush = true };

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
                Log($"Pipe client error: {ex.Message}");
            }
        }
    }

    private async Task<AgentIpcResponse> ExecuteIpcCommandAsync(AgentIpcRequest req, CancellationToken ct)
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
                    HostServiceManager.TryStopSunshineService();
                    _hostOps.StopManagedSunshineProcesses(ResolveSunshineExe(_config), stopAllRunningSunshine: true);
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
                    payload.OwnerPid,
                    payload.LeaseTtlSeconds,
                    payload.SessionId);
                return new AgentIpcResponse(true);
            }
            case AgentIpcConstants.CommandResetSessionLocks:
            {
                Log("Received reset_session_locks command via IPC; resetting session tracker and running host cleanup.");
                _sessionTracker.ForceResetAll();
                await CleanupHostSessionResourcesAsync("ipc_reset_session_locks", ct).ConfigureAwait(false);
                return new AgentIpcResponse(true);
            }
            case "stop_self":
            {
                Log("Received graceful stop_self command via IPC.");
                _ = Task.Run(async () =>
                {
                    await Task.Delay(80).ConfigureAwait(false);
                    WindowsServiceHost.RequestGracefulStop();
                });
                return new AgentIpcResponse(true);
            }
            default:
                return new AgentIpcResponse(false, null, $"未知命令：{req.Command}");
        }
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
                storedEasyTier = storedEasyTier with
                {
                    NetworkSecret = SecretProtector.ProtectLocalMachine(storedEasyTier.NetworkSecret),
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

            if (!string.Equals(_config.SunshineExecutablePath, updated.SunshineExecutablePath, StringComparison.OrdinalIgnoreCase) ||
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
                    Log($"Started EasyTier mesh ({validated.NetworkName}, staticIp={validated.VirtualIpv4 ?? "dhcp"}, fallback={validated.FallbackPeerUrl ?? "none"}).");
                else
                    _lastError = "EasyTier 进程启动失败。";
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
        lock (_sunshineReconcileLock)
        {
            var adminUser = string.IsNullOrWhiteSpace(_config.SunshineAdminUser)
                ? SunshineManager.DefaultAdminUser
                : _config.SunshineAdminUser;

            var sunshineExe = ResolveSunshineExe(_config);
            if (string.IsNullOrEmpty(sunshineExe))
                return (false, adminUser, "", "未检测到 Sunshine 安装程序。");

            try
            {
                var isManagedInstall = SunshineManager.IsManagedSunshinePath(sunshineExe);
                var configPath = SunshineManager.ResolveConfigPath(sunshineExe);
                SunshineManager.EnsureSafeLocalConfig(configPath, isManagedInstall, forSystemService: _isSystemService);

                string? existingPass = null;
                var hasCreds = !string.IsNullOrEmpty(_config.SunshineAdminUser) &&
                               SecretProtector.TryUnprotect(_config.ProtectedSunshineAdminPassword, out existingPass) &&
                               !string.IsNullOrEmpty(existingPass);

                var effectivePass = existingPass ?? "";
                if (forceReprovision || !hasCreds)
                {
                    _hostOps.StopManagedSunshineProcesses(sunshineExe, stopAllRunningSunshine: true);
                    var generatedPass = SunshineManager.GenerateRandomPassword();
                    var (ok, message) = SunshineManager.ProvisionCredentialsSync(
                        sunshineExe,
                        SunshineManager.DefaultAdminUser,
                        generatedPass,
                        forSystemService: _isSystemService);
                    if (!ok)
                    {
                        _lastError = message;
                        Log($"ProvisionCredentialsSync failed: {message}");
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
                var externalServiceRunning = hostStatus.SunshineServiceRegistered && HostServiceManager.IsSunshineServiceRunning();
                var activeConsoleSessionId = HostSystemOperations.GetActiveConsoleSessionId();
                var runningProcesses = HostSystemOperations.InspectRunningSunshineProcesses();
                var decision = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                    IsSystemService: _isSystemService,
                    ExternalSunshineServiceRegistered: hostStatus.SunshineServiceRegistered,
                    ExternalSunshineServiceRunning: externalServiceRunning,
                    ActiveConsoleSessionId: activeConsoleSessionId,
                    RunningProcesses: runningProcesses));

                if (decision.Action == SunshineReconciliationAction.KeepRunning)
                {
                    if (_lastSunshineStartUtc != DateTimeOffset.MinValue &&
                        DateTimeOffset.UtcNow - _lastSunshineStartUtc >= TimeSpan.FromSeconds(60))
                    {
                        _sunshineConsecutiveRestarts = 0;
                    }
                    return (true, adminUser, effectivePass, null);
                }

                if (decision.Action == SunshineReconciliationAction.WaitForActiveConsoleSession)
                {
                    Log($"Skipped starting Sunshine in Session 0 ({decision.Reason}).");
                    return (false, adminUser, effectivePass, "当前处于无交互控制台会话，等待会话恢复后自动拉起 Sunshine。");
                }

                if (forceReprovision)
                {
                    _sunshineConsecutiveRestarts = 0;
                    _lastSunshineStartUtc = DateTimeOffset.MinValue;
                }

                var nowUtc = DateTimeOffset.UtcNow;
                if (SunshinePrivilegePolicy.ShouldDelayRestart(
                        decision,
                        _sunshineConsecutiveRestarts,
                        _lastSunshineStartUtc,
                        nowUtc,
                        forceReprovision))
                {
                    return (false, adminUser, effectivePass, "Sunshine 正在重启退避冷却中，请稍后重试。");
                }

                if (decision.CountTowardCrashBackoff)
                {
                    _lastSunshineStartUtc = nowUtc;
                    _sunshineConsecutiveRestarts++;
                }

                if (decision.Action == SunshineReconciliationAction.StartExternalService)
                {
                    if (HostServiceManager.TryStartSunshineService())
                    {
                        Log("Started Sunshine Windows service.");
                        return (true, adminUser, effectivePass, null);
                    }

                    return (false, adminUser, effectivePass, "外部 Sunshine 系统服务启动失败。");
                }

                if (decision.ShouldStopExisting)
                {
                    Log(decision.Reason);
                    _hostOps.StopManagedSunshineProcesses(sunshineExe, stopAllRunningSunshine: true);
                }

                if (decision.Action is SunshineReconciliationAction.StartAsSystem
                    or SunshineReconciliationAction.ReplaceNonSystemProcess
                    or SunshineReconciliationAction.ReplaceStaleSessionProcess)
                {
                    var workingDir = Path.GetDirectoryName(sunshineExe);
                    if (_hostOps.LaunchSystemInteractiveExecutable(sunshineExe, $"\"{configPath}\"", workingDir))
                    {
                        _lastSunshineStartUtc = DateTimeOffset.UtcNow;
                        if (!decision.CountTowardCrashBackoff)
                            _sunshineConsecutiveRestarts = 0;
                        Log($"Started Sunshine host process as LocalSystem in console session {activeConsoleSessionId} ({decision.Action}).");
                        return (true, adminUser, effectivePass, null);
                    }

                    Log($"Failed to start Sunshine as LocalSystem in console session {activeConsoleSessionId} ({decision.Action}).");
                    return (false, adminUser, effectivePass, "未能以系统权限在当前控制台会话拉起 Sunshine。");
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
        var externalServiceRunning = hostStatus.SunshineServiceRegistered && HostServiceManager.IsSunshineServiceRunning();
        var activeConsoleSessionId = HostSystemOperations.GetActiveConsoleSessionId();
        var runningProcesses = HostSystemOperations.InspectRunningSunshineProcesses();
        var telemetry = SunshinePrivilegePolicy.SummarizeTelemetry(
            runningProcesses,
            activeConsoleSessionId,
            externalSunshineServiceRunning: externalServiceRunning);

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
            LastError: _lastError)
        {
            SunshineRunningAsSystem = telemetry.RunningAsSystem,
            SunshineSessionId = telemetry.SessionId,
        };
    }

    private Task HandlePeerSessionEndedAsync(string sessionId, CancellationToken ct)
    {
        Log($"Incoming remote session ended ({sessionId}); running unified host cleanup.");
        return CleanupHostSessionResourcesAsync($"session_release:{sessionId}", ct);
    }

    private Task CleanupHostSessionResourcesAsync(string reason, CancellationToken ct) =>
        _hostOps.CleanupSessionResourcesAsync(reason, TryGetStoredSunshineCredentials, ct);

    private (string Username, string Password)? TryGetStoredSunshineCredentials()
    {
        var cfg = _config;
        if (!SecretProtector.TryUnprotect(cfg.ProtectedSunshineAdminPassword, out var pass) || string.IsNullOrEmpty(pass))
            return null;

        var user = string.IsNullOrWhiteSpace(cfg.SunshineAdminUser)
            ? SunshineManager.DefaultAdminUser
            : cfg.SunshineAdminUser;
        return (user, pass);
    }

    private async Task RunSessionWatchdogLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                await Task.Delay(TimeSpan.FromSeconds(5), ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                break;
            }

            try
            {
                var expiredSessionId = _sessionTracker.PruneExpiredIncoming();
                if (!string.IsNullOrEmpty(expiredSessionId))
                {
                    Log($"Incoming remote session lease expired ({expiredSessionId}); running host cleanup.");
                    await CleanupHostSessionResourcesAsync($"lease_expired:{expiredSessionId}", ct).ConfigureAwait(false);
                }
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (Exception ex)
            {
                Log($"Session watchdog warning: {ex.Message}");
            }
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
                await Task.Delay(TimeSpan.FromSeconds(30), ct).ConfigureAwait(false);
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
            OsVersion: Environment.OSVersion.VersionString);

        var result = await _syncClient.CheckinDeviceAsync(
            cfg.SyncServerUrl,
            token,
            req,
            cfg.SyncServerCertThumbprint,
            allowTrustOnFirstUse: false,
            ct).ConfigureAwait(false);

        _lastCheckinUtc = result.ServerTimeUtc;
        _lastError = null;

        // If server allocated a virtual IP and local EasyTier isn't pinned to it yet, sync immediately.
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
        var path = AgentIpcConstants.GetAgentConfigPath();
        if (!File.Exists(path))
        {
            _config = new AgentConfigDocument();
            return;
        }

        try
        {
            var loaded = JsonSerializer.Deserialize<AgentConfigDocument>(File.ReadAllText(path, Encoding.UTF8), FileJsonOptions);
            _config = loaded ?? new AgentConfigDocument();
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException)
        {
            Log($"Failed to load agent-config.json: {ex.Message}");
            _config = new AgentConfigDocument();
        }
    }

    private static void SaveConfigToDisk(AgentConfigDocument config)
    {
        var path = AgentIpcConstants.GetAgentConfigPath();
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var tmp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllText(tmp, JsonSerializer.Serialize(config, FileJsonOptions), new UTF8Encoding(false));
            File.Move(tmp, path, overwrite: true);
        }
        finally
        {
            if (File.Exists(tmp))
                File.Delete(tmp);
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

    private static string? ResolveEasyTierExe(AgentConfigDocument cfg)
    {
        var candidate = EasyTierManager.FindCoreExecutable(cfg.EasyTierExecutablePath, null);
        return candidate;
    }

    private static string? ResolveSunshineExe(AgentConfigDocument cfg) =>
        HostServiceManager.FindSunshineExecutable(cfg.SunshineExecutablePath, null);

    private static string StripCidr(string? ip)
    {
        if (string.IsNullOrWhiteSpace(ip))
            return "";
        var slash = ip.IndexOf('/');
        return slash >= 0 ? ip[..slash].Trim() : ip.Trim();
    }

    private static PipeSecurity CreatePipeSecurity()
    {
        var security = new PipeSecurity();
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null),
            PipeAccessRights.FullControl,
            AccessControlType.Allow));
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null),
            PipeAccessRights.FullControl,
            AccessControlType.Allow));
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier(WellKnownSidType.AuthenticatedUserSid, null),
            PipeAccessRights.ReadWrite,
            AccessControlType.Allow));
        return security;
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
}
