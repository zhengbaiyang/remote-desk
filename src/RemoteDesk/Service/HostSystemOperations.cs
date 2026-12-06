using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Security;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Text.Json;

namespace RemoteDesk;

[System.Runtime.Versioning.SupportedOSPlatform("windows")]
internal sealed class HostSystemOperations : IDisposable
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);
    private static readonly TimeSpan BridgeIoTimeout = TimeSpan.FromSeconds(5);

    private readonly bool _isSystemService;
    private readonly SemaphoreSlim _bridgeLaunchLock = new(1, 1);
    private readonly SemaphoreSlim _sessionCleanupLock = new(1, 1);
    private readonly object _sunshineJobLock = new();
    private readonly Action<string>? _logger;
    private IntPtr _sunshineJobHandle = IntPtr.Zero;

    public HostSystemOperations(bool isSystemService, Action<string>? logger = null)
    {
        _isSystemService = isSystemService;
        _logger = logger;
    }

    public AgentPeerFeatureHandlers CreatePeerFeatureHandlers(
        Func<string, CancellationToken, Task>? onSessionEndedAsync = null) => new(
        GetClipboardAsync: GetClipboardAsync,
        SetClipboardAsync: SetClipboardAsync,
        ResolveUploadDirectoryAsync: ResolveUploadDirectoryAsync,
        GetDisplayStateAsync: GetDisplayStateAsync,
        ApplyDisplayModeAsync: ApplyDisplayModeAsync,
        RestoreDisplayModeAsync: RestoreDisplayModeAsync,
        SetPrivacyScreenAsync: SetPrivacyScreenAsync,
        ExecutePowerActionAsync: ExecutePowerActionAsync,
        OnSessionEndedAsync: onSessionEndedAsync);

    public async Task CleanupSessionResourcesAsync(
        string reason,
        Func<(string Username, string Password)?>? getSunshineCredentials = null,
        CancellationToken ct = default)
    {
        using var boundedCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        boundedCts.CancelAfter(TimeSpan.FromSeconds(10));
        var token = boundedCts.Token;

        var acquired = false;
        try
        {
            await _sessionCleanupLock.WaitAsync(token).ConfigureAwait(false);
            acquired = true;

            try
            {
                await SetPrivacyScreenAsync(false, token).ConfigureAwait(false);
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                _logger?.Invoke($"Host session cleanup ({reason}): disable privacy warning: {ex.Message}");
            }

            try
            {
                var restoreRes = await RestoreDisplayModeAsync(token).ConfigureAwait(false);
                if (!restoreRes.Ok)
                    _logger?.Invoke($"Host session cleanup ({reason}): restore display returned {restoreRes.Error ?? restoreRes.Message}");
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                _logger?.Invoke($"Host session cleanup ({reason}): restore display warning: {ex.Message}");
            }

            var creds = getSunshineCredentials?.Invoke();
            if (creds is { Username.Length: > 0, Password.Length: > 0 })
            {
                await TryCloseLocalSunshineSessionAsync(creds.Value.Username, creds.Value.Password, token).ConfigureAwait(false);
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
                try { _sessionCleanupLock.Release(); } catch (ObjectDisposedException) { }
            }
        }
    }

    public async Task<bool> TryCloseLocalSunshineSessionAsync(
        string username,
        string password,
        CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(username) || string.IsNullOrWhiteSpace(password))
            return false;

        try
        {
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
            using var client = new HttpClient(handler, disposeHandler: true)
            {
                Timeout = TimeSpan.FromSeconds(3),
            };

            var csrfToken = await SunshineManager.TryFetchCsrfTokenAsync(username, password, baseUri, client, ct).ConfigureAwait(false);
            var basic = Convert.ToBase64String(Encoding.UTF8.GetBytes($"{username}:{password}"));

            for (var attempt = 0; attempt < 2; attempt++)
            {
                using var req = new HttpRequestMessage(HttpMethod.Post, new Uri(baseUri, "/api/apps/close"));
                req.Headers.Authorization = new AuthenticationHeaderValue("Basic", basic);
                if (!string.IsNullOrWhiteSpace(csrfToken))
                    req.Headers.TryAddWithoutValidation("X-CSRF-Token", csrfToken);
                req.Content = new StringContent("{}", Encoding.UTF8, "application/json");

                using var resp = await client.SendAsync(req, ct).ConfigureAwait(false);
                if (resp.IsSuccessStatusCode)
                    return true;

                if (resp.StatusCode == HttpStatusCode.BadRequest && attempt == 0)
                {
                    var body = await resp.Content.ReadAsStringAsync(ct).ConfigureAwait(false);
                    if (body.Contains("CSRF", StringComparison.OrdinalIgnoreCase))
                    {
                        csrfToken = await SunshineManager.TryFetchCsrfTokenAsync(username, password, baseUri, client, ct).ConfigureAwait(false);
                        if (!string.IsNullOrWhiteSpace(csrfToken))
                            continue;
                    }
                }

                return false;
            }
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or OperationCanceledException or IOException)
        {
            _logger?.Invoke($"Best-effort Sunshine /api/apps/close skipped: {ex.Message}");
        }

        return false;
    }

    public async Task CleanupOnStopAsync()
    {
        try
        {
            await SendBridgeDirectOnceAsync(
                new SessionBridgeRequest("privacy_set", JsonSerializer.Serialize(new AgentPrivacyRequestDto(false), JsonOptions)),
                CancellationToken.None).ConfigureAwait(false);
        }
        catch
        {
        }

        try
        {
            await SendBridgeDirectOnceAsync(new SessionBridgeRequest("display_restore"), CancellationToken.None).ConfigureAwait(false);
        }
        catch
        {
        }
    }

    public void Dispose()
    {
        CloseTrackedSunshineJobObject();
        _bridgeLaunchLock.Dispose();
        _sessionCleanupLock.Dispose();
    }

    private async Task<AgentClipboardDto> GetClipboardAsync(CancellationToken ct)
    {
        var resp = await SendToSessionBridgeAsync(new SessionBridgeRequest("clipboard_get"), ct).ConfigureAwait(false);
        return TryDeserializePayload<AgentClipboardDto>(resp.PayloadJson)
            ?? new AgentClipboardDto(0, "none", null, null, null);
    }

    private async Task<AgentClipboardSetResponseDto> SetClipboardAsync(AgentClipboardSetRequestDto req, CancellationToken ct)
    {
        var resp = await SendToSessionBridgeAsync(
            new SessionBridgeRequest("clipboard_set", JsonSerializer.Serialize(req, JsonOptions)),
            ct).ConfigureAwait(false);
        return TryDeserializePayload<AgentClipboardSetResponseDto>(resp.PayloadJson)
            ?? new AgentClipboardSetResponseDto(resp.Ok, Error: resp.Ok ? null : "BRIDGE_UNAVAILABLE", Message: resp.Error ?? "桌面交互会话不可用。");
    }

    private async Task<string> ResolveUploadDirectoryAsync(CancellationToken ct)
    {
        var resp = await SendToSessionBridgeAsync(new SessionBridgeRequest("get_upload_dir"), ct).ConfigureAwait(false);
        if (resp.Ok)
        {
            var dir = TryDeserializePayload<string>(resp.PayloadJson);
            if (!string.IsNullOrWhiteSpace(dir))
                return dir;
        }

        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonDocuments), "RemoteDesk");
    }

    private async Task<AgentDisplayStateDto> GetDisplayStateAsync(CancellationToken ct)
    {
        var resp = await SendToSessionBridgeAsync(new SessionBridgeRequest("display_get"), ct).ConfigureAwait(false);
        if (resp.Ok)
        {
            var dto = TryDeserializePayload<AgentDisplayStateDto>(resp.PayloadJson);
            if (dto is not null)
                return dto;
        }

        return new AgentDisplayStateDto(new DisplayModeInfo(1920, 1080, 60), [], false, null);
    }

    private async Task<AgentDisplayApplyResultDto> ApplyDisplayModeAsync(AgentDisplayApplyRequestDto req, CancellationToken ct)
    {
        var resp = await SendToSessionBridgeAsync(
            new SessionBridgeRequest("display_apply", JsonSerializer.Serialize(req, JsonOptions)),
            ct).ConfigureAwait(false);
        return TryDeserializePayload<AgentDisplayApplyResultDto>(resp.PayloadJson)
            ?? new AgentDisplayApplyResultDto(false, false, Error: "BRIDGE_UNAVAILABLE", Message: resp.Error ?? "当前未登录用户桌面，无法调整显示器分辨率。");
    }

    private async Task<AgentDisplayApplyResultDto> RestoreDisplayModeAsync(CancellationToken ct)
    {
        var resp = await SendToSessionBridgeAsync(new SessionBridgeRequest("display_restore"), ct).ConfigureAwait(false);
        return TryDeserializePayload<AgentDisplayApplyResultDto>(resp.PayloadJson)
            ?? new AgentDisplayApplyResultDto(false, false, Error: "BRIDGE_UNAVAILABLE", Message: resp.Error ?? "桌面交互会话不可用。");
    }

    private async Task<AgentPrivacyResultDto> SetPrivacyScreenAsync(bool enabled, CancellationToken ct)
    {
        var resp = await SendToSessionBridgeAsync(
            new SessionBridgeRequest("privacy_set", JsonSerializer.Serialize(new AgentPrivacyRequestDto(enabled), JsonOptions)),
            ct).ConfigureAwait(false);
        return TryDeserializePayload<AgentPrivacyResultDto>(resp.PayloadJson)
            ?? new AgentPrivacyResultDto(false, false, "BRIDGE_UNAVAILABLE", resp.Error ?? "桌面交互会话不可用，无法启用防窥黑屏。");
    }

    private async Task<AgentPowerResultDto> ExecutePowerActionAsync(string action, CancellationToken ct)
    {
        if (action == "lock")
        {
            var resp = await SendToSessionBridgeAsync(new SessionBridgeRequest("power_lock"), ct).ConfigureAwait(false);
            return TryDeserializePayload<AgentPowerResultDto>(resp.PayloadJson)
                ?? new AgentPowerResultDto(false, action, "BRIDGE_UNAVAILABLE", resp.Error ?? "无法连接用户桌面会话，无法锁屏。");
        }

        string args = action switch
        {
            "restart" => "/r /t 5 /c \"RemoteDesk remote restart\"",
            "shutdown" => "/s /t 5 /c \"RemoteDesk remote shutdown\"",
            "cancel_shutdown" => "/a",
            _ => throw new ArgumentException($"Unsupported power action: {action}", nameof(action)),
        };

        try
        {
            var si = new ProcessStartInfo("shutdown.exe", args)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            using var proc = Process.Start(si);
            var message = action switch
            {
                "restart" => "目标主机将在 5 秒内重启。",
                "shutdown" => "目标主机将在 5 秒内关机。",
                _ => "已取消计划中的关机/重启任务。",
            };
            return new AgentPowerResultDto(true, action, null, message);
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or InvalidOperationException)
        {
            return new AgentPowerResultDto(false, action, "POWER_EXEC_FAILED", $"执行电源操作失败：{ex.Message}");
        }
    }

    private static T? TryDeserializePayload<T>(string? json)
    {
        if (string.IsNullOrWhiteSpace(json))
            return default;

        try
        {
            return JsonSerializer.Deserialize<T>(json, JsonOptions);
        }
        catch (JsonException)
        {
            return default;
        }
    }

    private async Task<SessionBridgeResponse> SendToSessionBridgeAsync(SessionBridgeRequest request, CancellationToken ct)
    {
        var first = await SendBridgeDirectOnceAsync(request, ct).ConfigureAwait(false);
        if (first is not null)
            return first;

        if (_isSystemService)
        {
            var spawned = await EnsureInteractiveSessionBridgeAsync(ct).ConfigureAwait(false);
            if (spawned)
            {
                var retry = await SendBridgeDirectOnceAsync(request, ct).ConfigureAwait(false);
                if (retry is not null)
                    return retry;
            }
        }

        return new SessionBridgeResponse(false, Error: "被控端桌面交互桥接未启动或当前处于锁屏界面。");
    }

    private static async Task<SessionBridgeResponse?> SendBridgeDirectOnceAsync(SessionBridgeRequest request, CancellationToken ct)
    {
        try
        {
            using var pipe = new NamedPipeClientStream(".", AgentIpcConstants.SessionBridgePipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(TimeSpan.FromMilliseconds(900));
            await pipe.ConnectAsync(cts.Token).ConfigureAwait(false);

            using var ioCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            ioCts.CancelAfter(BridgeIoTimeout);

            using var writer = new StreamWriter(pipe, new UTF8Encoding(false), leaveOpen: true) { AutoFlush = true };
            using var reader = new StreamReader(pipe, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);

            await writer.WriteLineAsync(JsonSerializer.Serialize(request, JsonOptions)).ConfigureAwait(false);
            var raw = await reader.ReadToEndAsync(ioCts.Token).ConfigureAwait(false);
            if (string.IsNullOrWhiteSpace(raw))
                return new SessionBridgeResponse(false, Error: "交互桥接未返回有效响应。");

            return JsonSerializer.Deserialize<SessionBridgeResponse>(raw, JsonOptions)
                ?? new SessionBridgeResponse(false, Error: "无法解析交互桥接响应。");
        }
        catch (JsonException)
        {
            return new SessionBridgeResponse(false, Error: "交互桥接返回了无效的 JSON 数据。");
        }
        catch (Exception ex) when (ex is IOException or TimeoutException or OperationCanceledException or UnauthorizedAccessException)
        {
            if (ct.IsCancellationRequested)
                throw;
            return null;
        }
    }

    private async Task<bool> EnsureInteractiveSessionBridgeAsync(CancellationToken ct)
    {
        await _bridgeLaunchLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (await IsPipeReachableAsync(ct).ConfigureAwait(false))
                return true;

            var exePath = Environment.ProcessPath;
            if (string.IsNullOrEmpty(exePath) || !File.Exists(exePath))
                return false;

            if (!LaunchInActiveConsoleSession(exePath))
                return false;

            for (var i = 0; i < 16; i++)
            {
                await Task.Delay(150, ct).ConfigureAwait(false);
                if (await IsPipeReachableAsync(ct).ConfigureAwait(false))
                    return true;
            }

            return false;
        }
        finally
        {
            _bridgeLaunchLock.Release();
        }
    }

    private static async Task<bool> IsPipeReachableAsync(CancellationToken ct)
    {
        try
        {
            using var pipe = new NamedPipeClientStream(".", AgentIpcConstants.SessionBridgePipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(200);
            await pipe.ConnectAsync(cts.Token).ConfigureAwait(false);
            return true;
        }
        catch
        {
            return false;
        }
    }

    internal static uint GetActiveConsoleSessionId() => WtsGetActiveConsoleSessionId();

    internal void CloseTrackedSunshineJobObject()
    {
        IntPtr handleToClose;
        lock (_sunshineJobLock)
        {
            handleToClose = _sunshineJobHandle;
            _sunshineJobHandle = IntPtr.Zero;
        }

        if (handleToClose != IntPtr.Zero)
            CloseHandle(handleToClose);
    }

    internal void StopManagedSunshineProcesses(string? managedSunshineExe = null, bool stopAllRunningSunshine = false)
    {
        CloseTrackedSunshineJobObject();

        if (stopAllRunningSunshine)
        {
            HostServiceManager.StopSunshineHost();
        }
        else if (!string.IsNullOrWhiteSpace(managedSunshineExe) && SunshineManager.IsManagedSunshinePath(managedSunshineExe))
        {
            HostServiceManager.StopManagedSunshineProcesses(Path.GetDirectoryName(managedSunshineExe));
        }

        if (stopAllRunningSunshine)
        {
            var deadline = DateTime.UtcNow + TimeSpan.FromSeconds(3);
            while (DateTime.UtcNow < deadline && HasAnyRunningSunshineProcess())
                Thread.Sleep(100);
        }
    }

    internal static IReadOnlyList<SunshineProcessSnapshot> InspectRunningSunshineProcesses()
    {
        var snapshots = new List<SunshineProcessSnapshot>();
        foreach (var proc in Process.GetProcessesByName("sunshine"))
        {
            using (proc)
            {
                int pid;
                uint sessionId;
                try
                {
                    if (proc.HasExited)
                        continue;
                    pid = proc.Id;
                    if (!ProcessIdToSessionId((uint)pid, out sessionId))
                        sessionId = unchecked((uint)proc.SessionId);
                }
                catch (Exception ex) when (ex is Win32Exception or InvalidOperationException)
                {
                    continue;
                }

                var hProcess = OpenProcess(ProcessQueryLimitedInformation, false, pid);
                if (hProcess == IntPtr.Zero)
                {
                    var err = Marshal.GetLastWin32Error();
                    if (err == ErrorInvalidParameter)
                        continue;

                    snapshots.Add(new SunshineProcessSnapshot(pid, sessionId, IsLocalSystem: false, ExecutablePath: null));
                    continue;
                }

                try
                {
                    var exePath = TryQueryProcessImagePath(hProcess);
                    var isLocalSystem = IsProcessLocalSystem(hProcess);
                    snapshots.Add(new SunshineProcessSnapshot(pid, sessionId, isLocalSystem, exePath));
                }
                finally
                {
                    CloseHandle(hProcess);
                }
            }
        }

        return snapshots;
    }

    internal bool LaunchSystemInteractiveExecutable(string exePath, string arguments = "", string? workingDirectory = null)
    {
        if (string.IsNullOrWhiteSpace(exePath) || !File.Exists(exePath))
            return false;

        var consoleSessionId = WtsGetActiveConsoleSessionId();
        if (!SunshinePrivilegePolicy.IsInteractiveConsoleSession(consoleSessionId))
        {
            _logger?.Invoke($"LaunchSystemInteractiveExecutable aborted: no active interactive console session (sessionId=0x{consoleSessionId:X8}).");
            return false;
        }

        if (!OpenProcessToken(GetCurrentProcess(), MaximumAllowed, out var currentToken))
        {
            _logger?.Invoke($"OpenProcessToken(current) failed: {Marshal.GetLastWin32Error()}");
            return false;
        }

        var sysPrimaryToken = IntPtr.Zero;
        var envBlock = IntPtr.Zero;
        var jobHandle = IntPtr.Zero;
        var processHandle = IntPtr.Zero;
        var threadHandle = IntPtr.Zero;
        try
        {
            if (!DuplicateTokenEx(currentToken, MaximumAllowed, IntPtr.Zero, SecurityImpersonation, TokenPrimary, out sysPrimaryToken))
            {
                _logger?.Invoke($"DuplicateTokenEx(LocalSystem) failed: {Marshal.GetLastWin32Error()}");
                return false;
            }

            if (!SetTokenInformationUInt32(sysPrimaryToken, TokenSessionId, ref consoleSessionId, sizeof(uint)))
            {
                _logger?.Invoke($"SetTokenInformation(TokenSessionId={consoleSessionId}) failed: {Marshal.GetLastWin32Error()}");
                return false;
            }

            uint uiAccessOne = 1;
            if (!SetTokenInformationUInt32(sysPrimaryToken, TokenUIAccess, ref uiAccessOne, sizeof(uint)))
            {
                _logger?.Invoke($"SetTokenInformation(TokenUIAccess=1) failed (err={Marshal.GetLastWin32Error()}); continuing with LocalSystem token.");
            }

            if (!CreateEnvironmentBlock(out envBlock, sysPrimaryToken, false))
            {
                _logger?.Invoke($"CreateEnvironmentBlock(LocalSystem) warning: {Marshal.GetLastWin32Error()}");
                envBlock = IntPtr.Zero;
            }

            jobHandle = TryCreateKillOnCloseJobObject();

            var si = new STARTUPINFOW
            {
                cb = Marshal.SizeOf<STARTUPINFOW>(),
                lpDesktop = @"winsta0\default",
            };

            var cmdLine = string.IsNullOrWhiteSpace(arguments) ? $"\"{exePath}\"" : $"\"{exePath}\" {arguments}";
            var effectiveWorkingDir = string.IsNullOrWhiteSpace(workingDirectory)
                ? Path.GetDirectoryName(exePath)
                : workingDirectory;
            var baseFlags = CreateNoWindow | CreateSuspended | (envBlock != IntPtr.Zero ? CreateUnicodeEnvironment : 0u);

            var ok = CreateProcessAsUserW(
                sysPrimaryToken,
                exePath,
                new StringBuilder(cmdLine),
                IntPtr.Zero,
                IntPtr.Zero,
                false,
                baseFlags | CreateBreakawayFromJob,
                envBlock,
                effectiveWorkingDir,
                ref si,
                out var pi);

            if (!ok && Marshal.GetLastWin32Error() == ErrorAccessDenied)
            {
                _logger?.Invoke("CreateProcessAsUserW with CREATE_BREAKAWAY_FROM_JOB returned ERROR_ACCESS_DENIED; retrying without breakaway.");
                ok = CreateProcessAsUserW(
                    sysPrimaryToken,
                    exePath,
                    new StringBuilder(cmdLine),
                    IntPtr.Zero,
                    IntPtr.Zero,
                    false,
                    baseFlags,
                    envBlock,
                    effectiveWorkingDir,
                    ref si,
                    out pi);
            }

            if (!ok)
            {
                _logger?.Invoke($"CreateProcessAsUserW(LocalSystem, session={consoleSessionId}) failed: {Marshal.GetLastWin32Error()}");
                return false;
            }

            processHandle = pi.hProcess;
            threadHandle = pi.hThread;

            var assignedToNewJob = false;
            if (jobHandle != IntPtr.Zero)
            {
                if (AssignProcessToJobObject(jobHandle, processHandle))
                {
                    assignedToNewJob = true;
                }
                else
                {
                    _logger?.Invoke($"AssignProcessToJobObject warning: {Marshal.GetLastWin32Error()}");
                }
            }

            if (ResumeThread(threadHandle) == unchecked((uint)-1))
            {
                _logger?.Invoke($"ResumeThread(pid={pi.dwProcessId}) failed: {Marshal.GetLastWin32Error()}");
                if (!TerminateProcess(processHandle, 1))
                    _logger?.Invoke($"TerminateProcess(pid={pi.dwProcessId}) after ResumeThread failure failed: {Marshal.GetLastWin32Error()}");
                return false;
            }

            if (assignedToNewJob)
            {
                IntPtr previousJob;
                lock (_sunshineJobLock)
                {
                    previousJob = _sunshineJobHandle;
                    _sunshineJobHandle = jobHandle;
                    jobHandle = IntPtr.Zero;
                }

                if (previousJob != IntPtr.Zero)
                    CloseHandle(previousJob);
            }

            _logger?.Invoke($"Started LocalSystem interactive process '{Path.GetFileName(exePath)}' (pid={pi.dwProcessId}, session={consoleSessionId}).");
            return true;
        }
        finally
        {
            if (threadHandle != IntPtr.Zero) CloseHandle(threadHandle);
            if (processHandle != IntPtr.Zero) CloseHandle(processHandle);
            if (jobHandle != IntPtr.Zero) CloseHandle(jobHandle);
            if (envBlock != IntPtr.Zero) DestroyEnvironmentBlock(envBlock);
            if (sysPrimaryToken != IntPtr.Zero) CloseHandle(sysPrimaryToken);
            CloseHandle(currentToken);
        }
    }

    internal bool LaunchInteractiveExecutable(string exePath, string arguments = "")
    {
        if (string.IsNullOrWhiteSpace(exePath) || !File.Exists(exePath))
            return false;

        var sessionId = WtsGetActiveConsoleSessionId();
        if (sessionId == 0xFFFFFFFF)
            return false;

        if (!WTSQueryUserToken(sessionId, out var userToken))
        {
            _logger?.Invoke($"WTSQueryUserToken({sessionId}) failed: {Marshal.GetLastWin32Error()}");
            return false;
        }

        var primaryToken = IntPtr.Zero;
        var envBlock = IntPtr.Zero;
        try
        {
            if (!DuplicateTokenEx(userToken, MaximumAllowed, IntPtr.Zero, SecurityImpersonation, TokenPrimary, out primaryToken))
                return false;

            CreateEnvironmentBlock(out envBlock, primaryToken, false);

            var si = new STARTUPINFOW
            {
                cb = Marshal.SizeOf<STARTUPINFOW>(),
                lpDesktop = @"winsta0\default",
            };

            var cmdLine = string.IsNullOrWhiteSpace(arguments) ? $"\"{exePath}\"" : $"\"{exePath}\" {arguments}";
            var flags = CreateNoWindow | (envBlock != IntPtr.Zero ? CreateUnicodeEnvironment : 0u);
            var ok = CreateProcessAsUserW(
                primaryToken,
                exePath,
                new StringBuilder(cmdLine),
                IntPtr.Zero,
                IntPtr.Zero,
                false,
                flags,
                envBlock,
                Path.GetDirectoryName(exePath),
                ref si,
                out var pi);

            if (ok)
            {
                CloseHandle(pi.hThread);
                CloseHandle(pi.hProcess);
            }
            return ok;
        }
        finally
        {
            if (envBlock != IntPtr.Zero) DestroyEnvironmentBlock(envBlock);
            if (primaryToken != IntPtr.Zero) CloseHandle(primaryToken);
            CloseHandle(userToken);
        }
    }

    private IntPtr TryCreateKillOnCloseJobObject()
    {
        var job = CreateJobObjectW(IntPtr.Zero, null);
        if (job == IntPtr.Zero)
        {
            _logger?.Invoke($"CreateJobObjectW warning: {Marshal.GetLastWin32Error()}");
            return IntPtr.Zero;
        }

        var limits = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        {
            BasicLimitInformation = new JOBOBJECT_BASIC_LIMIT_INFORMATION
            {
                LimitFlags = JobObjectLimitKillOnJobClose | JobObjectLimitBreakawayOk,
            },
        };

        if (!SetInformationJobObject(
                job,
                JobObjectExtendedLimitInformation,
                ref limits,
                (uint)Marshal.SizeOf<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>()))
        {
            _logger?.Invoke($"SetInformationJobObject warning: {Marshal.GetLastWin32Error()}");
            CloseHandle(job);
            return IntPtr.Zero;
        }

        return job;
    }

    private static bool HasAnyRunningSunshineProcess()
    {
        var procs = Process.GetProcessesByName("sunshine");
        var any = procs.Length > 0;
        foreach (var proc in procs)
            proc.Dispose();
        return any;
    }

    private static string? TryQueryProcessImagePath(IntPtr hProcess)
    {
        var capacity = 1024u;
        var buffer = new StringBuilder((int)capacity);
        if (!QueryFullProcessImageNameW(hProcess, 0, buffer, ref capacity) || capacity == 0)
            return null;

        return buffer.ToString(0, (int)capacity);
    }

    private static bool IsProcessLocalSystem(IntPtr hProcess)
    {
        if (!OpenProcessToken(hProcess, TokenQuery, out var hToken))
            return false;

        var buffer = IntPtr.Zero;
        try
        {
            if (GetTokenInformation(hToken, TokenUser, IntPtr.Zero, 0, out var neededBytes) ||
                Marshal.GetLastWin32Error() != ErrorInsufficientBuffer ||
                neededBytes == 0)
            {
                return false;
            }

            buffer = Marshal.AllocHGlobal((int)neededBytes);
            if (!GetTokenInformation(hToken, TokenUser, buffer, neededBytes, out _))
                return false;

            var sidPtr = Marshal.ReadIntPtr(buffer);
            if (sidPtr == IntPtr.Zero)
                return false;

            var sid = new SecurityIdentifier(sidPtr);
            return sid.IsWellKnown(WellKnownSidType.LocalSystemSid);
        }
        catch (Exception ex) when (ex is ArgumentException or Win32Exception)
        {
            return false;
        }
        finally
        {
            if (buffer != IntPtr.Zero) Marshal.FreeHGlobal(buffer);
            CloseHandle(hToken);
        }
    }

    private bool LaunchInActiveConsoleSession(string exePath) =>
        LaunchInteractiveExecutable(exePath, "--session-bridge");

    private const uint MaximumAllowed = 0x02000000;
    private const uint ProcessQueryLimitedInformation = 0x1000;
    private const uint TokenQuery = 0x0008;
    private const int SecurityImpersonation = 2;
    private const int TokenPrimary = 1;
    private const int TokenUser = 1;
    private const int TokenSessionId = 12;
    private const int TokenUIAccess = 26;
    private const uint CreateSuspended = 0x00000004;
    private const uint CreateUnicodeEnvironment = 0x00000400;
    private const uint CreateBreakawayFromJob = 0x01000000;
    private const uint CreateNoWindow = 0x08000000;
    private const int JobObjectExtendedLimitInformation = 9;
    private const uint JobObjectLimitBreakawayOk = 0x00000800;
    private const uint JobObjectLimitKillOnJobClose = 0x00002000;
    private const int ErrorAccessDenied = 5;
    private const int ErrorInvalidParameter = 87;
    private const int ErrorInsufficientBuffer = 122;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct STARTUPINFOW
    {
        public int cb;
        public string? lpReserved;
        public string? lpDesktop;
        public string? lpTitle;
        public int dwX;
        public int dwY;
        public int dwXSize;
        public int dwYSize;
        public int dwXCountChars;
        public int dwYCountChars;
        public int dwFillAttribute;
        public int dwFlags;
        public short wShowWindow;
        public short cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput;
        public IntPtr hStdOutput;
        public IntPtr hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION
    {
        public IntPtr hProcess;
        public IntPtr hThread;
        public int dwProcessId;
        public int dwThreadId;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IO_COUNTERS
    {
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenProcess(uint dwDesiredAccess, [MarshalAs(UnmanagedType.Bool)] bool bInheritHandle, int dwProcessId);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool QueryFullProcessImageNameW(IntPtr hProcess, uint dwFlags, StringBuilder lpExeName, ref uint lpdwSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool ProcessIdToSessionId(uint dwProcessId, out uint pSessionId);

    [DllImport("kernel32.dll", EntryPoint = "WTSGetActiveConsoleSessionId")]
    private static extern uint WtsGetActiveConsoleSessionId();

    [DllImport("wtsapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool WTSQueryUserToken(uint sessionId, out IntPtr phToken);

    [DllImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool OpenProcessToken(IntPtr processHandle, uint desiredAccess, out IntPtr tokenHandle);

    [DllImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetTokenInformation(
        IntPtr tokenHandle,
        int tokenInformationClass,
        IntPtr tokenInformation,
        uint tokenInformationLength,
        out uint returnLength);

    [DllImport("advapi32.dll", EntryPoint = "SetTokenInformation", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetTokenInformationUInt32(
        IntPtr tokenHandle,
        int tokenInformationClass,
        ref uint tokenInformation,
        uint tokenInformationLength);

    [DllImport("advapi32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DuplicateTokenEx(
        IntPtr hExistingToken,
        uint dwDesiredAccess,
        IntPtr lpTokenAttributes,
        int impersonationLevel,
        int tokenType,
        out IntPtr phNewToken);

    [DllImport("userenv.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateEnvironmentBlock(out IntPtr lpEnvironment, IntPtr hToken, [MarshalAs(UnmanagedType.Bool)] bool bInherit);

    [DllImport("userenv.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DestroyEnvironmentBlock(IntPtr lpEnvironment);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateProcessAsUserW(
        IntPtr hToken,
        string? lpApplicationName,
        StringBuilder lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        [MarshalAs(UnmanagedType.Bool)] bool bInheritHandles,
        uint dwCreationFlags,
        IntPtr lpEnvironment,
        string? lpCurrentDirectory,
        ref STARTUPINFOW lpStartupInfo,
        out PROCESS_INFORMATION lpProcessInformation);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateJobObjectW(IntPtr lpJobAttributes, string? lpName);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetInformationJobObject(
        IntPtr hJob,
        int jobObjectInfoClass,
        ref JOBOBJECT_EXTENDED_LIMIT_INFORMATION lpJobObjectInfo,
        uint cbJobObjectInfoLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint ResumeThread(IntPtr hThread);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool TerminateProcess(IntPtr hProcess, uint uExitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CloseHandle(IntPtr hObject);
}
