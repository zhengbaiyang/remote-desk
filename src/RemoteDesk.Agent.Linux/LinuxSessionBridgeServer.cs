using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;

namespace RemoteDesk;

internal sealed record SessionBridgeRequest(
    string Command,
    string? PayloadJson = null);

internal sealed record SessionBridgeResponse(
    bool Ok,
    string? PayloadJson = null,
    string? Error = null);

internal sealed class LinuxSessionBridgeServer : IDisposable
{
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);

    private readonly string _socketPath;
    private readonly LinuxHostSystemOperations _hostOps;
    private readonly Action<string>? _logger;

    private Socket? _listenerSocket;
    private CancellationTokenSource? _cts;
    private Task? _acceptLoopTask;
    private bool _disposed;

    public LinuxSessionBridgeServer(
        string? socketPathOverride = null,
        Action<string>? logger = null)
    {
        _socketPath = string.IsNullOrWhiteSpace(socketPathOverride)
            ? AgentIpcConstants.GetSessionBridgeSocketPath()
            : Path.GetFullPath(socketPathOverride);
        _logger = logger;
        _hostOps = new LinuxHostSystemOperations(isSystemService: false, logger: logger);
    }

    public string SocketPath => _socketPath;
    public bool IsListening { get; private set; }

    public void Start()
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        if (_listenerSocket is not null)
            return;

        var dir = Path.GetDirectoryName(_socketPath);
        if (!string.IsNullOrEmpty(dir))
            Directory.CreateDirectory(dir);

        DeleteSocketFileBestEffort();

        var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        try
        {
            socket.Bind(new UnixDomainSocketEndPoint(_socketPath));
            socket.Listen(32);

            if (OperatingSystem.IsLinux())
            {
                File.SetUnixFileMode(_socketPath, UnixFileMode.UserRead | UnixFileMode.UserWrite);
            }
        }
        catch
        {
            socket.Dispose();
            DeleteSocketFileBestEffort();
            throw;
        }

        _listenerSocket = socket;
        _cts = new CancellationTokenSource();
        IsListening = true;
        if (_hostOps.ReloadPersistedDisplayState())
            _logger?.Invoke("Recovered persisted display override snapshot on session bridge startup.");
        _acceptLoopTask = Task.Run(() => AcceptLoopAsync(socket, _cts.Token));
        _logger?.Invoke($"LinuxSessionBridgeServer listening on {_socketPath}.");
    }

    public async Task StopAsync()
    {
        IsListening = false;

        try { _cts?.Cancel(); } catch { }
        try { _listenerSocket?.Close(); } catch { }
        try { _listenerSocket?.Dispose(); } catch { }
        _listenerSocket = null;

        if (_acceptLoopTask is not null)
        {
            try
            {
                await _acceptLoopTask.WaitAsync(TimeSpan.FromSeconds(3)).ConfigureAwait(false);
            }
            catch
            {
            }
            _acceptLoopTask = null;
        }

        await _hostOps.CleanupOnStopAsync().ConfigureAwait(false);
        DeleteSocketFileBestEffort();
    }

    public void Dispose()
    {
        if (_disposed)
            return;
        _disposed = true;

        try
        {
            StopAsync().GetAwaiter().GetResult();
        }
        catch
        {
        }

        _hostOps.Dispose();
        _cts?.Dispose();
        _cts = null;
    }

    private async Task AcceptLoopAsync(Socket listener, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            Socket? client = null;
            try
            {
                client = await listener.AcceptAsync(ct).ConfigureAwait(false);
                var accepted = client;
                client = null;
                _ = Task.Run(() => HandleClientAsync(accepted, ct), ct);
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
            catch (SocketException)
            {
                client?.Dispose();
                if (ct.IsCancellationRequested)
                    break;
                try { await Task.Delay(200, ct).ConfigureAwait(false); } catch { break; }
            }
        }
    }

    private async Task HandleClientAsync(Socket client, CancellationToken ct)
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

                SessionBridgeRequest? req;
                try
                {
                    req = JsonSerializer.Deserialize<SessionBridgeRequest>(line, JsonOptions);
                }
                catch (JsonException)
                {
                    await writer.WriteLineAsync(JsonSerializer.Serialize(new SessionBridgeResponse(false, Error: "会话桥接请求 JSON 无效。"), JsonOptions)).ConfigureAwait(false);
                    return;
                }

                var resp = req is null
                    ? new SessionBridgeResponse(false, Error: "会话桥接请求为空。")
                    : await ExecuteRequestAsync(req, ct).ConfigureAwait(false);

                await writer.WriteLineAsync(JsonSerializer.Serialize(resp, JsonOptions)).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                _logger?.Invoke($"SessionBridge client error: {ex.Message}");
            }
        }
    }

    internal async Task<SessionBridgeResponse> ExecuteRequestAsync(SessionBridgeRequest req, CancellationToken ct)
    {
        switch (req.Command)
        {
            case "clipboard_get":
            {
                var dto = await _hostOps.GetClipboardAsync(ct).ConfigureAwait(false);
                return new SessionBridgeResponse(true, JsonSerializer.Serialize(dto, JsonOptions));
            }
            case "clipboard_set":
            {
                AgentClipboardSetRequestDto? payload;
                try
                {
                    payload = string.IsNullOrWhiteSpace(req.PayloadJson)
                        ? null
                        : JsonSerializer.Deserialize<AgentClipboardSetRequestDto>(req.PayloadJson, JsonOptions);
                }
                catch (JsonException)
                {
                    return new SessionBridgeResponse(false, Error: "剪贴板载荷 JSON 无效。");
                }
                if (payload is null)
                    return new SessionBridgeResponse(false, Error: "缺少剪贴板数据。");

                var res = await _hostOps.SetClipboardAsync(payload, ct).ConfigureAwait(false);
                return new SessionBridgeResponse(res.Ok, JsonSerializer.Serialize(res, JsonOptions), res.Message);
            }
            case "get_upload_dir":
            {
                var dir = await _hostOps.ResolveUploadDirectoryAsync(ct).ConfigureAwait(false);
                return new SessionBridgeResponse(true, JsonSerializer.Serialize(dir, JsonOptions));
            }
            case "display_get":
            {
                var state = await _hostOps.GetDisplayStateAsync(ct).ConfigureAwait(false);
                return new SessionBridgeResponse(true, JsonSerializer.Serialize(state, JsonOptions));
            }
            case "display_apply":
            {
                AgentDisplayApplyRequestDto? payload;
                try
                {
                    payload = string.IsNullOrWhiteSpace(req.PayloadJson)
                        ? null
                        : JsonSerializer.Deserialize<AgentDisplayApplyRequestDto>(req.PayloadJson, JsonOptions);
                }
                catch (JsonException)
                {
                    return new SessionBridgeResponse(false, Error: "显示器参数 JSON 无效。");
                }
                if (payload is null)
                    return new SessionBridgeResponse(false, Error: "缺少显示器参数。");

                var res = await _hostOps.ApplyDisplayModeAsync(payload, ct).ConfigureAwait(false);
                return new SessionBridgeResponse(res.Ok, JsonSerializer.Serialize(res, JsonOptions), res.Message);
            }
            case "display_restore":
            {
                var res = await _hostOps.RestoreDisplayModeAsync(ct).ConfigureAwait(false);
                return new SessionBridgeResponse(res.Ok, JsonSerializer.Serialize(res, JsonOptions), res.Message);
            }
            case "privacy_set":
            {
                AgentPrivacyRequestDto? payload = null;
                if (!string.IsNullOrWhiteSpace(req.PayloadJson))
                {
                    try
                    {
                        payload = JsonSerializer.Deserialize<AgentPrivacyRequestDto>(req.PayloadJson, JsonOptions);
                    }
                    catch (JsonException)
                    {
                        return new SessionBridgeResponse(false, Error: "防窥开关参数 JSON 无效。");
                    }
                }
                if (payload is null)
                    return new SessionBridgeResponse(false, Error: "缺少防窥开关参数。");

                var res = await _hostOps.SetPrivacyScreenAsync(payload.Enabled, ct).ConfigureAwait(false);
                return new SessionBridgeResponse(res.Ok, JsonSerializer.Serialize(res, JsonOptions), res.Message);
            }
            case "power_lock":
            {
                var res = await _hostOps.ExecutePowerActionAsync("lock", ct).ConfigureAwait(false);
                return new SessionBridgeResponse(res.Ok, JsonSerializer.Serialize(res, JsonOptions), res.Message);
            }
            default:
                return new SessionBridgeResponse(false, Error: $"未知会话桥接命令：{req.Command}");
        }
    }

    private void DeleteSocketFileBestEffort()
    {
        try
        {
            if (File.Exists(_socketPath))
                File.Delete(_socketPath);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }
    }
}
