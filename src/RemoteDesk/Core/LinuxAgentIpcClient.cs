using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;

namespace RemoteDesk;

internal static class LinuxAgentIpcClient
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);
    private static readonly TimeSpan ConnectTimeout = TimeSpan.FromMilliseconds(1200);
    private static readonly TimeSpan ReadTimeout = TimeSpan.FromSeconds(5);

    public static async Task<AgentRuntimeStatus?> TryGetStatusAsync(
        CancellationToken ct = default,
        string? socketPathOverride = null)
    {
        var resp = await SendAsync(new AgentIpcRequest("get_status"), ct, socketPathOverride: socketPathOverride)
            .ConfigureAwait(false);
        if (!resp.Ok || string.IsNullOrWhiteSpace(resp.PayloadJson))
            return null;

        try
        {
            return JsonSerializer.Deserialize<AgentRuntimeStatus>(resp.PayloadJson, JsonOptions);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static Task<(bool Ok, AgentRuntimeStatus? Status, string? Error)> ApplyConfigAsync(
        AgentApplyConfigPayload payload,
        CancellationToken ct = default,
        string? socketPathOverride = null) =>
        SendAndParseStatusAsync("apply_config", JsonSerializer.Serialize(payload, JsonOptions), ct, socketPathOverride);

    public static Task<(bool Ok, AgentRuntimeStatus? Status, string? Error)> StartEasyTierAsync(
        CancellationToken ct = default,
        string? socketPathOverride = null) =>
        SendAndParseStatusAsync("start_easytier", null, ct, socketPathOverride);

    public static Task<(bool Ok, AgentRuntimeStatus? Status, string? Error)> StopEasyTierAsync(
        CancellationToken ct = default,
        string? socketPathOverride = null) =>
        SendAndParseStatusAsync("stop_easytier", null, ct, socketPathOverride);

    public static Task<(bool Ok, AgentRuntimeStatus? Status, string? Error)> StartSunshineAsync(
        CancellationToken ct = default,
        string? socketPathOverride = null) =>
        SendAndParseStatusAsync("start_sunshine", null, ct, socketPathOverride);

    public static Task<(bool Ok, AgentRuntimeStatus? Status, string? Error)> StopSunshineAsync(
        CancellationToken ct = default,
        string? socketPathOverride = null) =>
        SendAndParseStatusAsync("stop_sunshine", null, ct, socketPathOverride);

    public static Task<(bool Ok, AgentRuntimeStatus? Status, string? Error)> SetSecurityPinAsync(
        bool required,
        string? newPin,
        CancellationToken ct = default,
        string? socketPathOverride = null) =>
        SendAndParseStatusAsync(
            "set_security_pin",
            JsonSerializer.Serialize(new AgentSetSecurityPinPayload(required, newPin), JsonOptions),
            ct,
            socketPathOverride);

    public static async Task<(bool Ok, string Message)> SubmitLocalPinAsync(
        string pin,
        string clientName,
        CancellationToken ct = default,
        string? socketPathOverride = null)
    {
        var payloadJson = JsonSerializer.Serialize(new AgentSubmitLocalPinPayload(pin, clientName), JsonOptions);
        var resp = await SendAsync(
                new AgentIpcRequest("submit_local_pin", payloadJson),
                ct,
                TimeSpan.FromSeconds(18),
                socketPathOverride)
            .ConfigureAwait(false);
        return resp.Ok
            ? (true, resp.PayloadJson ?? "Sunshine 已完成配对。")
            : (false, resp.Error ?? "本地配对失败。");
    }

    public static async Task<AgentSunshineCredsDto?> TryGetSunshineCredentialsAsync(
        CancellationToken ct = default,
        string? socketPathOverride = null)
    {
        var resp = await SendAsync(new AgentIpcRequest("get_sunshine_creds"), ct, socketPathOverride: socketPathOverride)
            .ConfigureAwait(false);
        if (!resp.Ok || string.IsNullOrWhiteSpace(resp.PayloadJson))
            return null;

        try
        {
            return JsonSerializer.Deserialize<AgentSunshineCredsDto>(resp.PayloadJson, JsonOptions);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static Task<bool> TrySetControllingStateAsync(
        bool isControlling,
        CancellationToken ct,
        string? socketPathOverride = null) =>
        TrySetControllingStateAsync(
            isControlling,
            ownerPid: null,
            leaseTtlSeconds: null,
            sessionId: null,
            cancellationToken: ct,
            socketPathOverride: socketPathOverride);

    public static async Task<bool> TrySetControllingStateAsync(
        bool isControlling,
        int? ownerPid = null,
        long? leaseTtlSeconds = null,
        string? sessionId = null,
        CancellationToken cancellationToken = default,
        string? socketPathOverride = null)
    {
        var payload = AgentSetControllingStatePayload.Create(isControlling, ownerPid, leaseTtlSeconds, sessionId);
        var payloadJson = JsonSerializer.Serialize(payload, JsonOptions);
        var resp = await SendAsync(
                new AgentIpcRequest(AgentIpcConstants.CommandSetControllingState, payloadJson),
                cancellationToken,
                socketPathOverride: socketPathOverride)
            .ConfigureAwait(false);
        return resp.Ok;
    }

    public static async Task<bool> TryResetSessionLocksAsync(
        CancellationToken cancellationToken = default,
        string? socketPathOverride = null)
    {
        var resp = await SendAsync(
                new AgentIpcRequest(AgentIpcConstants.CommandResetSessionLocks),
                cancellationToken,
                socketPathOverride: socketPathOverride)
            .ConfigureAwait(false);
        return resp.Ok;
    }

    public static async Task<bool> TryRequestServiceStopAsync(
        CancellationToken ct = default,
        string? socketPathOverride = null)
    {
        var resp = await SendAsync(new AgentIpcRequest("stop_self"), ct, socketPathOverride: socketPathOverride)
            .ConfigureAwait(false);
        return resp.Ok;
    }

    public static bool TryRequestServiceStopSync(int timeoutMs = 2500, string? socketPathOverride = null)
    {
        try
        {
            using var cts = new CancellationTokenSource(timeoutMs);
            return Task.Run(() => TryRequestServiceStopAsync(cts.Token, socketPathOverride), cts.Token)
                .GetAwaiter()
                .GetResult();
        }
        catch
        {
            return false;
        }
    }

    private static async Task<(bool Ok, AgentRuntimeStatus? Status, string? Error)> SendAndParseStatusAsync(
        string command,
        string? payloadJson,
        CancellationToken ct,
        string? socketPathOverride)
    {
        var resp = await SendAsync(new AgentIpcRequest(command, payloadJson), ct, socketPathOverride: socketPathOverride)
            .ConfigureAwait(false);
        if (!resp.Ok)
            return (false, null, resp.Error ?? "守护服务操作失败。");

        if (string.IsNullOrWhiteSpace(resp.PayloadJson))
            return (true, null, null);

        try
        {
            var status = JsonSerializer.Deserialize<AgentRuntimeStatus>(resp.PayloadJson, JsonOptions);
            return (true, status, null);
        }
        catch (JsonException)
        {
            return (false, null, "守护服务返回了无效的状态 JSON，请重启后台守护服务。");
        }
    }

    private static IReadOnlyList<string> ResolveCandidateSocketPaths(string? socketPathOverride)
    {
        if (!string.IsNullOrWhiteSpace(socketPathOverride))
            return [socketPathOverride];

        var candidates = new List<string>(2);
        var systemSocket = AgentIpcConstants.GetAgentSocketPath(isSystemService: true);
        if (File.Exists(systemSocket))
            candidates.Add(systemSocket);

        var userSocket = AgentIpcConstants.GetAgentSocketPath(isSystemService: false);
        if (File.Exists(userSocket))
            candidates.Add(userSocket);

        return candidates;
    }

    private static async Task<AgentIpcResponse> SendAsync(
        AgentIpcRequest request,
        CancellationToken ct,
        TimeSpan? readTimeout = null,
        string? socketPathOverride = null)
    {
        var candidates = ResolveCandidateSocketPaths(socketPathOverride);
        if (candidates.Count == 0)
            return new AgentIpcResponse(false, null, "后台守护服务未运行或未找到 IPC 套接字。");

        AgentIpcResponse? lastFailure = null;
        foreach (var socketPath in candidates)
        {
            var (connected, response) = await TrySendToSocketAsync(socketPath, request, ct, readTimeout)
                .ConfigureAwait(false);
            if (connected)
                return response;

            lastFailure = response;
        }

        return lastFailure ?? new AgentIpcResponse(false, null, "后台守护服务未运行或未找到 IPC 套接字。");
    }

    private static async Task<(bool Connected, AgentIpcResponse Response)> TrySendToSocketAsync(
        string socketPath,
        AgentIpcRequest request,
        CancellationToken ct,
        TimeSpan? readTimeout)
    {
        try
        {
            using var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            var endPoint = new UnixDomainSocketEndPoint(socketPath);

            using var connectCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            connectCts.CancelAfter(ConnectTimeout);
            await socket.ConnectAsync(endPoint, connectCts.Token).ConfigureAwait(false);

            using var ioCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            ioCts.CancelAfter(readTimeout ?? ReadTimeout);

            using var stream = new NetworkStream(socket, ownsSocket: false);
            using var writer = new StreamWriter(stream, new UTF8Encoding(false), leaveOpen: true) { AutoFlush = true };
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);

            await writer.WriteLineAsync(JsonSerializer.Serialize(request, JsonOptions)).ConfigureAwait(false);
            var payload = await reader.ReadToEndAsync(ioCts.Token).ConfigureAwait(false);
            if (string.IsNullOrWhiteSpace(payload))
                return (true, new AgentIpcResponse(false, null, "守护服务未返回有效响应。"));

            var parsed = JsonSerializer.Deserialize<AgentIpcResponse>(payload, JsonOptions)
                ?? new AgentIpcResponse(false, null, "无法解析守护服务响应。");
            return (true, parsed);
        }
        catch (JsonException)
        {
            return (true, new AgentIpcResponse(false, null, "守护服务响应格式异常，请稍后重试或重启守护服务。"));
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return (false, new AgentIpcResponse(false, null, "后台守护服务未运行或连接超时。"));
        }
        catch (Exception ex) when (ex is IOException or SocketException or TimeoutException or UnauthorizedAccessException)
        {
            return (false, new AgentIpcResponse(false, null, $"无法连接后台守护服务：{ex.Message}"));
        }
    }
}
