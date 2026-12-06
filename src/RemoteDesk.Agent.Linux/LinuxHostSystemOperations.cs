using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace RemoteDesk;

internal sealed record LinuxActiveUserSession(
    string SessionId,
    string UserName,
    uint Uid,
    uint Gid,
    string HomeDirectory,
    string RuntimeDir,
    string SessionType,
    string? Display,
    string? WaylandDisplay,
    string? XAuthority,
    string? DbusAddress);

internal static class LinuxUserSessionDiscovery
{
    private const int CommandTimeoutMs = 1500;

    public static LinuxActiveUserSession? DiscoverActiveUserSession()
    {
        if (!OperatingSystem.IsLinux())
            return null;

        var fromLoginctl = TryDiscoverViaLoginctl();
        if (fromLoginctl is not null)
            return fromLoginctl;

        return TryDiscoverFromRunUser();
    }

    public static IReadOnlyList<string> DiscoverBridgeSocketCandidates(string? explicitOverride = null)
    {
        if (!string.IsNullOrWhiteSpace(explicitOverride))
            return [explicitOverride];

        var candidates = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);

        void AddCandidate(string path)
        {
            if (!string.IsNullOrWhiteSpace(path) && seen.Add(path))
                candidates.Add(path);
        }

        var active = DiscoverActiveUserSession();
        if (active is not null)
        {
            AddCandidate(Path.Combine(active.RuntimeDir, "remotedesk", "session-bridge.sock"));
            AddCandidate($"/tmp/remotedesk-{active.Uid.ToString(CultureInfo.InvariantCulture)}/session-bridge.sock");
        }

        if (Directory.Exists("/run/user"))
        {
            try
            {
                foreach (var dir in Directory.GetDirectories("/run/user"))
                {
                    var name = Path.GetFileName(dir);
                    if (name == "0")
                        continue;
                    var sock = Path.Combine(dir, "remotedesk", "session-bridge.sock");
                    if (File.Exists(sock))
                        AddCandidate(sock);
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
            }
        }

        try
        {
            foreach (var dir in Directory.GetDirectories("/tmp", "remotedesk-*"))
            {
                if (string.Equals(Path.GetFileName(dir), "remotedesk-0", StringComparison.Ordinal))
                    continue;
                var sock = Path.Combine(dir, "session-bridge.sock");
                if (File.Exists(sock))
                    AddCandidate(sock);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }

        return candidates;
    }

    public static string ParseXdgUserDownloadDir(string? userDirsContent, string homeDirectory)
    {
        var fallback = Path.Combine(homeDirectory, "Downloads");
        if (string.IsNullOrWhiteSpace(userDirsContent))
            return fallback;

        foreach (var rawLine in userDirsContent.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            var line = rawLine.Trim();
            if (line.Length == 0 || line[0] == '#')
                continue;

            if (!line.StartsWith("XDG_DOWNLOAD_DIR=", StringComparison.Ordinal))
                continue;

            var value = line["XDG_DOWNLOAD_DIR=".Length..].Trim();
            if (value.Length >= 2 &&
                ((value[0] == '"' && value[^1] == '"') ||
                 (value[0] == '\'' && value[^1] == '\'')))
            {
                value = value[1..^1].Trim();
            }

            if (string.IsNullOrWhiteSpace(value))
                return fallback;

            if (value.StartsWith("$HOME", StringComparison.Ordinal))
            {
                var rest = value["$HOME".Length..].TrimStart('/');
                value = string.IsNullOrEmpty(rest) ? homeDirectory : Path.Combine(homeDirectory, rest);
            }
            else if (value.StartsWith("${HOME}", StringComparison.Ordinal))
            {
                var rest = value["${HOME}".Length..].TrimStart('/');
                value = string.IsNullOrEmpty(rest) ? homeDirectory : Path.Combine(homeDirectory, rest);
            }

            if (!Path.IsPathFullyQualified(value))
                return fallback;

            return value;
        }

        return fallback;
    }

    public static bool HasCommandInPath(string commandName)
    {
        var pathEnv = Environment.GetEnvironmentVariable("PATH");
        if (!string.IsNullOrWhiteSpace(pathEnv))
        {
            foreach (var rawDir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
            {
                var dir = rawDir.Trim().Trim('"');
                if (string.IsNullOrWhiteSpace(dir))
                    continue;

                try
                {
                    var candidate = Path.Combine(dir, commandName);
                    if (File.Exists(candidate))
                        return true;
                }
                catch (ArgumentException)
                {
                }
            }
        }

        return File.Exists(Path.Combine("/usr/bin", commandName)) ||
               File.Exists(Path.Combine("/usr/local/bin", commandName));
    }

    private static LinuxActiveUserSession? TryDiscoverViaLoginctl()
    {
        var listOutput = RunCommandCapture("loginctl", ["list-sessions", "--no-legend"]);
        if (string.IsNullOrWhiteSpace(listOutput))
            return null;

        var candidates = new List<(int Score, LinuxActiveUserSession Session)>();
        foreach (var rawLine in listOutput.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            var parts = rawLine.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length == 0)
                continue;

            var sessionId = parts[0].Trim();
            if (string.IsNullOrEmpty(sessionId) || sessionId.Any(ch => !(char.IsAsciiLetterOrDigit(ch) || ch is '-' or '_')))
                continue;

            var propsOutput = RunCommandCapture("loginctl",
            [
                "show-session",
                sessionId,
                "-p", "Id",
                "-p", "Name",
                "-p", "User",
                "-p", "State",
                "-p", "Active",
                "-p", "Type",
                "-p", "Class",
                "-p", "Display",
                "-p", "Remote",
            ]);
            if (string.IsNullOrWhiteSpace(propsOutput))
                continue;

            var props = ParseKeyValueLines(propsOutput);
            var sessionClass = props.GetValueOrDefault("Class", "");
            var sessionType = props.GetValueOrDefault("Type", "");
            if (!string.Equals(sessionClass, "user", StringComparison.OrdinalIgnoreCase))
                continue;
            if (!string.Equals(sessionType, "x11", StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(sessionType, "wayland", StringComparison.OrdinalIgnoreCase))
                continue;

            if (!uint.TryParse(props.GetValueOrDefault("User"), NumberStyles.Integer, CultureInfo.InvariantCulture, out var uid) || uid == 0)
                continue;

            var userName = props.GetValueOrDefault("Name", "");
            var passwd = LookupPasswdByUid(uid, userName);
            var effectiveUser = !string.IsNullOrWhiteSpace(userName) ? userName : passwd?.UserName;
            if (string.IsNullOrWhiteSpace(effectiveUser))
                continue;

            var homeDir = passwd?.HomeDir ?? $"/home/{effectiveUser}";
            var gid = passwd?.Gid ?? uid;
            var runtimeDir = Directory.Exists($"/run/user/{uid}") ? $"/run/user/{uid}" : "/tmp";
            var display = NormalizeOptional(props.GetValueOrDefault("Display"));
            var waylandDisplay = FindWaylandDisplaySocket(runtimeDir);
            if (string.Equals(sessionType, "x11", StringComparison.OrdinalIgnoreCase) && string.IsNullOrEmpty(display))
                display = FindX11DisplaySocket() ?? ":0";
            else if (string.Equals(sessionType, "wayland", StringComparison.OrdinalIgnoreCase) && string.IsNullOrEmpty(display))
                display = FindX11DisplaySocket();

            var xauth = FindXAuthorityPath(runtimeDir, homeDir);
            var dbus = File.Exists(Path.Combine(runtimeDir, "bus"))
                ? $"unix:path={Path.Combine(runtimeDir, "bus")}"
                : null;

            var score = 0;
            if (string.Equals(props.GetValueOrDefault("Active"), "yes", StringComparison.OrdinalIgnoreCase))
                score += 100;
            if (string.Equals(props.GetValueOrDefault("State"), "active", StringComparison.OrdinalIgnoreCase))
                score += 50;
            else if (string.Equals(props.GetValueOrDefault("State"), "online", StringComparison.OrdinalIgnoreCase))
                score += 20;
            if (!string.Equals(props.GetValueOrDefault("Remote"), "yes", StringComparison.OrdinalIgnoreCase))
                score += 10;
            if (uid >= 1000)
                score += 5;

            candidates.Add((score, new LinuxActiveUserSession(
                SessionId: sessionId,
                UserName: effectiveUser,
                Uid: uid,
                Gid: gid,
                HomeDirectory: homeDir,
                RuntimeDir: runtimeDir,
                SessionType: sessionType.ToLowerInvariant(),
                Display: display,
                WaylandDisplay: waylandDisplay,
                XAuthority: xauth,
                DbusAddress: dbus)));
        }

        return candidates.Count == 0
            ? null
            : candidates.OrderByDescending(c => c.Score).First().Session;
    }

    private static LinuxActiveUserSession? TryDiscoverFromRunUser()
    {
        if (!Directory.Exists("/run/user"))
            return null;

        try
        {
            var dirs = Directory.GetDirectories("/run/user")
                .Select(d => new { Dir = d, Parsed = uint.TryParse(Path.GetFileName(d), out var uid) ? uid : 0u })
                .Where(x => x.Parsed > 0)
                .OrderByDescending(x => x.Parsed >= 1000)
                .ThenBy(x => x.Parsed);

            foreach (var entry in dirs)
            {
                var passwd = LookupPasswdByUid(entry.Parsed, null);
                if (passwd is null)
                    continue;

                var wayland = FindWaylandDisplaySocket(entry.Dir);
                var x11 = FindX11DisplaySocket();
                var hasBridge = File.Exists(Path.Combine(entry.Dir, "remotedesk", "session-bridge.sock"));
                var hasBus = File.Exists(Path.Combine(entry.Dir, "bus"));
                if (wayland is null && x11 is null && !hasBridge && !hasBus)
                    continue;

                var sessionType = wayland is not null ? "wayland" : (x11 is not null ? "x11" : "unknown");
                var dbus = hasBus ? $"unix:path={Path.Combine(entry.Dir, "bus")}" : null;
                return new LinuxActiveUserSession(
                    SessionId: "",
                    UserName: passwd.Value.UserName,
                    Uid: entry.Parsed,
                    Gid: passwd.Value.Gid,
                    HomeDirectory: passwd.Value.HomeDir,
                    RuntimeDir: entry.Dir,
                    SessionType: sessionType,
                    Display: x11,
                    WaylandDisplay: wayland,
                    XAuthority: FindXAuthorityPath(entry.Dir, passwd.Value.HomeDir),
                    DbusAddress: dbus);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }

        return null;
    }

    private static (string UserName, uint Gid, string HomeDir)? LookupPasswdByUid(uint uid, string? fallbackUser)
    {
        try
        {
            if (!File.Exists("/etc/passwd"))
                return null;

            foreach (var line in File.ReadLines("/etc/passwd"))
            {
                if (string.IsNullOrWhiteSpace(line) || line[0] == '#')
                    continue;

                var fields = line.Split(':');
                if (fields.Length < 6)
                    continue;

                if (uint.TryParse(fields[2], NumberStyles.Integer, CultureInfo.InvariantCulture, out var entryUid) &&
                    entryUid == uid)
                {
                    _ = uint.TryParse(fields[3], NumberStyles.Integer, CultureInfo.InvariantCulture, out var gid);
                    var home = string.IsNullOrWhiteSpace(fields[5]) ? $"/home/{fields[0]}" : fields[5];
                    return (fields[0], gid, home);
                }
            }

            if (!string.IsNullOrWhiteSpace(fallbackUser))
                return (fallbackUser, uid, $"/home/{fallbackUser}");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }

        return null;
    }

    private static string? FindWaylandDisplaySocket(string runtimeDir)
    {
        try
        {
            if (!Directory.Exists(runtimeDir))
                return null;

            return Directory.GetFiles(runtimeDir, "wayland-*")
                .Select(Path.GetFileName)
                .Where(name => !string.IsNullOrEmpty(name) && !name.EndsWith(".lock", StringComparison.Ordinal))
                .OrderBy(name => name, StringComparer.Ordinal)
                .FirstOrDefault();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    private static string? FindX11DisplaySocket()
    {
        const string x11Dir = "/tmp/.X11-unix";
        try
        {
            if (!Directory.Exists(x11Dir))
                return null;

            var socketName = Directory.GetFiles(x11Dir, "X*")
                .Select(Path.GetFileName)
                .Where(name => !string.IsNullOrEmpty(name) && name.Length > 1 && int.TryParse(name[1..], out _))
                .OrderBy(name => int.Parse(name![1..], CultureInfo.InvariantCulture))
                .FirstOrDefault();

            return socketName is not null ? $":{socketName[1..]}" : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    private static string? FindXAuthorityPath(string runtimeDir, string homeDir)
    {
        string[] fixedCandidates =
        [
            Path.Combine(runtimeDir, "gdm", "Xauthority"),
            Path.Combine(homeDir, ".Xauthority"),
        ];

        foreach (var candidate in fixedCandidates)
        {
            if (File.Exists(candidate))
                return candidate;
        }

        try
        {
            if (Directory.Exists(runtimeDir))
            {
                var xwaylandAuth = Directory.GetFiles(runtimeDir, ".mutter-Xwaylandauth.*")
                    .OrderBy(p => p, StringComparer.Ordinal)
                    .FirstOrDefault();
                if (xwaylandAuth is not null)
                    return xwaylandAuth;
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }

        return null;
    }

    private static Dictionary<string, string> ParseKeyValueLines(string output)
    {
        var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var line in output.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            var idx = line.IndexOf('=');
            if (idx <= 0)
                continue;
            dict[line[..idx].Trim()] = line[(idx + 1)..].Trim();
        }
        return dict;
    }

    private static string? NormalizeOptional(string? value) =>
        string.IsNullOrWhiteSpace(value) ? null : value.Trim();

    private static string? RunCommandCapture(string fileName, string[] args)
    {
        try
        {
            var si = new ProcessStartInfo(fileName)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
            };
            foreach (var arg in args)
                si.ArgumentList.Add(arg);

            using var proc = Process.Start(si);
            if (proc is null)
                return null;

            var stdoutTask = proc.StandardOutput.ReadToEndAsync();
            if (!proc.WaitForExit(CommandTimeoutMs))
            {
                try { proc.Kill(entireProcessTree: true); } catch { }
                return null;
            }

            if (proc.ExitCode != 0)
                return null;

            return stdoutTask.GetAwaiter().GetResult();
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or InvalidOperationException)
        {
            return null;
        }
    }
}

internal sealed class LinuxHostSystemOperations : IDisposable
{
    public const int MaxClipboardTextLength = 1_000_000;
    public const int MaxClipboardTextBytes = 1024 * 1024;
    public const int MaxClipboardImagePngBytes = 8 * 1024 * 1024;
    public const string PrivacyUnsupportedError = "LINUX_PRIVACY_UNSUPPORTED";
    public const string PrivacyUnsupportedMessage =
        "Ubuntu 桌面暂不支持硬件级防窥黑屏（Linux X11/Wayland 缺少类似 Windows WDA_EXCLUDEFROMCAPTURE 的硬件排除捕获接口），为防止远控画面变黑已安全跳过。";

    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web);
    private static readonly TimeSpan BridgeConnectTimeout = TimeSpan.FromMilliseconds(900);
    private static readonly TimeSpan BridgeIoTimeout = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan CommandTimeout = TimeSpan.FromSeconds(3);
    private static readonly byte[] PngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

    private readonly bool _isSystemService;
    private readonly Action<string>? _logger;
    private readonly string? _sessionBridgeSocketOverride;
    private readonly string _displayStatePath;

    private readonly SemaphoreSlim _bridgeLaunchLock = new(1, 1);
    private readonly SemaphoreSlim _displayOpLock = new(1, 1);
    private readonly object _clipboardLock = new();
    private readonly object _powerLock = new();

    private long _clipboardSequence;
    private string? _lastClipboardSha256;

    private bool _displayOverrideActive;
    private string? _originalDisplayOutput;
    private DisplayModeInfo? _originalDisplayMode;
    private string? _originalExactRefreshRate;

    private CancellationTokenSource? _pendingPowerCts;
    private bool _disposed;

    public LinuxHostSystemOperations(
        bool isSystemService,
        Action<string>? logger = null,
        string? sessionBridgeSocketOverride = null,
        string? displayStatePathOverride = null)
    {
        _isSystemService = isSystemService;
        _logger = logger;
        _sessionBridgeSocketOverride = sessionBridgeSocketOverride;
        _displayStatePath = string.IsNullOrWhiteSpace(displayStatePathOverride)
            ? DisplayOverrideStateStore.GetDefaultStatePath(AgentIpcConstants.GetProgramDataDirectory())
            : Path.GetFullPath(displayStatePathOverride);

        if (!_isSystemService)
            HydrateDisplayOverrideFromStoreUnsafe();
    }

    public AgentPeerFeatureHandlers CreatePeerFeatureHandlers() => new(
        GetClipboardAsync: GetClipboardAsync,
        SetClipboardAsync: SetClipboardAsync,
        ResolveUploadDirectoryAsync: ResolveUploadDirectoryAsync,
        GetDisplayStateAsync: GetDisplayStateAsync,
        ApplyDisplayModeAsync: ApplyDisplayModeAsync,
        RestoreDisplayModeAsync: RestoreDisplayModeAsync,
        SetPrivacyScreenAsync: SetPrivacyScreenAsync,
        ExecutePowerActionAsync: ExecutePowerActionAsync);

    public async Task CleanupOnStopAsync()
    {
        CancelPendingPowerAction();

        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromMilliseconds(2500));
            // Never spawn a new session bridge process during daemon shutdown.
            await RestoreDisplayModeAsync(cts.Token, allowSpawnBridge: false).ConfigureAwait(false);
        }
        catch
        {
        }
    }

    public void Dispose()
    {
        if (_disposed)
            return;
        _disposed = true;
        CancelPendingPowerAction();
        _bridgeLaunchLock.Dispose();
        _displayOpLock.Dispose();
    }

    internal bool ReloadPersistedDisplayState()
    {
        if (_isSystemService || _disposed)
            return false;

        _displayOpLock.Wait();
        try
        {
            HydrateDisplayOverrideFromStoreUnsafe();
            return _displayOverrideActive;
        }
        finally
        {
            _displayOpLock.Release();
        }
    }

    internal async Task<AgentClipboardDto> GetClipboardAsync(CancellationToken ct)
    {
        if (_isSystemService)
        {
            var resp = await SendToSessionBridgeAsync(new SessionBridgeRequest("clipboard_get"), ct).ConfigureAwait(false);
            return TryDeserializePayload<AgentClipboardDto>(resp.PayloadJson)
                ?? new AgentClipboardDto(0, "none", null, null, null);
        }

        return await ReadLocalClipboardAsync(ct).ConfigureAwait(false);
    }

    internal async Task<AgentClipboardSetResponseDto> SetClipboardAsync(AgentClipboardSetRequestDto req, CancellationToken ct)
    {
        if (_isSystemService)
        {
            var resp = await SendToSessionBridgeAsync(
                new SessionBridgeRequest("clipboard_set", JsonSerializer.Serialize(req, JsonOptions)),
                ct).ConfigureAwait(false);
            return TryDeserializePayload<AgentClipboardSetResponseDto>(resp.PayloadJson)
                ?? new AgentClipboardSetResponseDto(resp.Ok, Error: resp.Ok ? null : "BRIDGE_UNAVAILABLE", Message: resp.Error ?? "桌面交互会话桥接不可用。");
        }

        return await WriteLocalClipboardAsync(req, ct).ConfigureAwait(false);
    }

    internal async Task<string> ResolveUploadDirectoryAsync(CancellationToken ct)
    {
        if (_isSystemService)
        {
            var resp = await SendToSessionBridgeAsync(new SessionBridgeRequest("get_upload_dir"), ct).ConfigureAwait(false);
            if (resp.Ok)
            {
                var bridgedDir = TryDeserializePayload<string>(resp.PayloadJson);
                if (!string.IsNullOrWhiteSpace(bridgedDir))
                {
                    Directory.CreateDirectory(bridgedDir);
                    return bridgedDir;
                }
            }

            var activeUser = LinuxUserSessionDiscovery.DiscoverActiveUserSession();
            if (activeUser is not null)
            {
                var userUploadDir = ResolveUserUploadDirectory(activeUser.HomeDirectory);
                Directory.CreateDirectory(userUploadDir);
                TryChownForUser(userUploadDir, activeUser.Uid, activeUser.Gid);
                return userUploadDir;
            }

            var fallbackDir = Path.Combine(AgentIpcConstants.GetProgramDataDirectory(), "uploads");
            Directory.CreateDirectory(fallbackDir);
            return fallbackDir;
        }

        var homeDir = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        if (string.IsNullOrWhiteSpace(homeDir))
            homeDir = Environment.GetEnvironmentVariable("HOME") ?? "/tmp";

        var localUploadDir = ResolveUserUploadDirectory(homeDir);
        Directory.CreateDirectory(localUploadDir);
        return localUploadDir;
    }

    internal async Task<AgentDisplayStateDto> GetDisplayStateAsync(CancellationToken ct)
    {
        if (_isSystemService)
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

        return await GetLocalDisplayStateAsync(ct).ConfigureAwait(false);
    }

    internal async Task<AgentDisplayApplyResultDto> ApplyDisplayModeAsync(AgentDisplayApplyRequestDto req, CancellationToken ct)
    {
        if (_isSystemService)
        {
            var resp = await SendToSessionBridgeAsync(
                new SessionBridgeRequest("display_apply", JsonSerializer.Serialize(req, JsonOptions)),
                ct).ConfigureAwait(false);
            return TryDeserializePayload<AgentDisplayApplyResultDto>(resp.PayloadJson)
                ?? new AgentDisplayApplyResultDto(
                    Ok: true,
                    Changed: false,
                    Error: "BRIDGE_UNAVAILABLE",
                    Message: resp.Error ?? "桌面交互会话桥接未运行，已安全跳过分辨率调整。");
        }

        return await ApplyLocalDisplayModeAsync(req, ct).ConfigureAwait(false);
    }

    internal Task<AgentDisplayApplyResultDto> RestoreDisplayModeAsync(CancellationToken ct) =>
        RestoreDisplayModeAsync(ct, allowSpawnBridge: true);

    internal async Task<AgentDisplayApplyResultDto> RestoreDisplayModeAsync(CancellationToken ct, bool allowSpawnBridge)
    {
        if (_isSystemService)
        {
            var resp = await SendToSessionBridgeAsync(
                new SessionBridgeRequest("display_restore"),
                ct,
                allowSpawn: allowSpawnBridge).ConfigureAwait(false);
            return TryDeserializePayload<AgentDisplayApplyResultDto>(resp.PayloadJson)
                ?? new AgentDisplayApplyResultDto(Ok: true, Changed: false, Message: "桌面会话桥接不可用，无需恢复分辨率。");
        }

        return await RestoreLocalDisplayModeAsync(ct).ConfigureAwait(false);
    }

    internal Task<AgentPrivacyResultDto> SetPrivacyScreenAsync(bool enabled, CancellationToken ct) =>
        Task.FromResult(new AgentPrivacyResultDto(
            Ok: false,
            Enabled: false,
            Error: PrivacyUnsupportedError,
            Message: PrivacyUnsupportedMessage));

    internal async Task<AgentPowerResultDto> ExecutePowerActionAsync(string action, CancellationToken ct)
    {
        if (action == "lock")
        {
            if (_isSystemService)
            {
                var resp = await SendToSessionBridgeAsync(new SessionBridgeRequest("power_lock"), ct).ConfigureAwait(false);
                var bridged = TryDeserializePayload<AgentPowerResultDto>(resp.PayloadJson);
                if (bridged is not null)
                    return bridged;

                var active = LinuxUserSessionDiscovery.DiscoverActiveUserSession();
                if (active is not null && !string.IsNullOrWhiteSpace(active.SessionId))
                {
                    var lockedByRoot = await TryRunExitCodeAsync("loginctl", ["lock-session", active.SessionId], ct).ConfigureAwait(false);
                    if (lockedByRoot)
                        return new AgentPowerResultDto(true, "lock", null, "已锁定远程主机屏幕。");
                }

                return new AgentPowerResultDto(false, "lock", "BRIDGE_UNAVAILABLE", resp.Error ?? "无法连接用户桌面会话，无法锁屏。");
            }

            return await ExecuteLocalLockAsync(ct).ConfigureAwait(false);
        }

        if (action == "restart" || action == "shutdown")
        {
            SchedulePowerOperation(isRestart: action == "restart");
            return new AgentPowerResultDto(
                Ok: true,
                Action: action,
                Error: null,
                Message: action == "restart" ? "目标主机将在 5 秒内重启。" : "目标主机将在 5 秒内关机。");
        }

        if (action == "cancel_shutdown")
        {
            CancelPendingPowerAction();
            _ = await TryRunExitCodeAsync("shutdown", ["-c"], ct).ConfigureAwait(false);
            return new AgentPowerResultDto(true, action, null, "已取消计划中的关机/重启任务。");
        }

        throw new ArgumentException($"Unsupported power action: {action}", nameof(action));
    }

    public static string ComputePayloadSha256(string kind, byte[] payloadBytes)
    {
        var prefix = Encoding.ASCII.GetBytes(kind + ":");
        var combined = new byte[prefix.Length + payloadBytes.Length];
        Buffer.BlockCopy(prefix, 0, combined, 0, prefix.Length);
        Buffer.BlockCopy(payloadBytes, 0, combined, prefix.Length, payloadBytes.Length);
        return Convert.ToHexString(SHA256.HashData(combined)).ToLowerInvariant();
    }

    internal static bool IsPngSignature(ReadOnlySpan<byte> bytes) =>
        bytes.Length >= PngSignature.Length && bytes[..PngSignature.Length].SequenceEqual(PngSignature);

    private static string ResolveUserUploadDirectory(string homeDirectory)
    {
        var xdgConfig = Environment.GetEnvironmentVariable("XDG_CONFIG_HOME");
        var configRoot = !string.IsNullOrWhiteSpace(xdgConfig)
            ? xdgConfig.Trim()
            : Path.Combine(homeDirectory, ".config");
        var userDirsPath = Path.Combine(configRoot, "user-dirs.dirs");

        string? content = null;
        try
        {
            if (File.Exists(userDirsPath))
                content = File.ReadAllText(userDirsPath, Encoding.UTF8);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }

        var downloadsDir = LinuxUserSessionDiscovery.ParseXdgUserDownloadDir(content, homeDirectory);
        return Path.Combine(downloadsDir, "RemoteDesk");
    }

    private async Task<AgentClipboardDto> ReadLocalClipboardAsync(CancellationToken ct)
    {
        if (!OperatingSystem.IsLinux())
            return CurrentNoneClipboardDto();

        var session = LinuxDesktopSessionInfo.DetectCurrent();
        if (session.DisplayServer == LinuxDisplayServer.Wayland && session.HasWlClipboard)
            return await ReadWaylandClipboardAsync(ct).ConfigureAwait(false);

        if (session.HasXclip)
            return await ReadXclipClipboardAsync(ct).ConfigureAwait(false);

        if (session.HasXsel)
            return await ReadXselClipboardAsync(ct).ConfigureAwait(false);

        if (session.HasWlClipboard)
            return await ReadWaylandClipboardAsync(ct).ConfigureAwait(false);

        return CurrentNoneClipboardDto();
    }

    private async Task<AgentClipboardDto> ReadWaylandClipboardAsync(CancellationToken ct)
    {
        var (typesOk, typesBytes) = await RunProcessReadBytesAsync("wl-paste", ["--list-types"], 64 * 1024, ct).ConfigureAwait(false);
        if (typesOk && typesBytes.Length > 0)
        {
            var typesText = Encoding.UTF8.GetString(typesBytes);
            var types = typesText.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries)
                .Select(t => t.Trim())
                .ToArray();

            if (types.Any(t => string.Equals(t, "image/png", StringComparison.OrdinalIgnoreCase)))
            {
                var (imgOk, imgBytes) = await RunProcessReadBytesAsync("wl-paste", ["--no-newline", "--type", "image/png"], MaxClipboardImagePngBytes + 1, ct).ConfigureAwait(false);
                if (imgOk && imgBytes.Length > 0 && imgBytes.Length <= MaxClipboardImagePngBytes && IsPngSignature(imgBytes))
                    return RecordClipboardReadImage(imgBytes);
            }
        }

        var (txtOk, txtBytes) = await RunProcessReadBytesAsync("wl-paste", ["--no-newline"], MaxClipboardTextBytes + 1, ct).ConfigureAwait(false);
        if (txtOk && txtBytes.Length > 0 && txtBytes.Length <= MaxClipboardTextBytes)
        {
            var text = Encoding.UTF8.GetString(txtBytes);
            if (!string.IsNullOrEmpty(text) && text.Length <= MaxClipboardTextLength)
                return RecordClipboardReadText(text);
        }

        return CurrentNoneClipboardDto();
    }

    private async Task<AgentClipboardDto> ReadXclipClipboardAsync(CancellationToken ct)
    {
        var (targetsOk, targetsBytes) = await RunProcessReadBytesAsync(
            "xclip",
            ["-selection", "clipboard", "-t", "TARGETS", "-o"],
            64 * 1024,
            ct).ConfigureAwait(false);

        if (targetsOk && targetsBytes.Length > 0)
        {
            var targets = Encoding.UTF8.GetString(targetsBytes)
                .Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries)
                .Select(t => t.Trim())
                .ToArray();

            if (targets.Any(t => string.Equals(t, "image/png", StringComparison.OrdinalIgnoreCase)))
            {
                var (imgOk, imgBytes) = await RunProcessReadBytesAsync(
                    "xclip",
                    ["-selection", "clipboard", "-t", "image/png", "-o"],
                    MaxClipboardImagePngBytes + 1,
                    ct).ConfigureAwait(false);
                if (imgOk && imgBytes.Length > 0 && imgBytes.Length <= MaxClipboardImagePngBytes && IsPngSignature(imgBytes))
                    return RecordClipboardReadImage(imgBytes);
            }
        }

        var (txtOk, txtBytes) = await RunProcessReadBytesAsync(
            "xclip",
            ["-selection", "clipboard", "-o"],
            MaxClipboardTextBytes + 1,
            ct).ConfigureAwait(false);

        if (txtOk && txtBytes.Length > 0 && txtBytes.Length <= MaxClipboardTextBytes)
        {
            var text = Encoding.UTF8.GetString(txtBytes);
            if (!string.IsNullOrEmpty(text) && text.Length <= MaxClipboardTextLength)
                return RecordClipboardReadText(text);
        }

        return CurrentNoneClipboardDto();
    }

    private async Task<AgentClipboardDto> ReadXselClipboardAsync(CancellationToken ct)
    {
        var (txtOk, txtBytes) = await RunProcessReadBytesAsync("xsel", ["--clipboard", "--output"], MaxClipboardTextBytes + 1, ct).ConfigureAwait(false);
        if (txtOk && txtBytes.Length > 0 && txtBytes.Length <= MaxClipboardTextBytes)
        {
            var text = Encoding.UTF8.GetString(txtBytes);
            if (!string.IsNullOrEmpty(text) && text.Length <= MaxClipboardTextLength)
                return RecordClipboardReadText(text);
        }

        return CurrentNoneClipboardDto();
    }

    private async Task<AgentClipboardSetResponseDto> WriteLocalClipboardAsync(AgentClipboardSetRequestDto req, CancellationToken ct)
    {
        if (!OperatingSystem.IsLinux())
            return new AgentClipboardSetResponseDto(false, Error: "PLATFORM_UNSUPPORTED", Message: "当前仅支持在 Linux 桌面写入剪贴板。");

        var session = LinuxDesktopSessionInfo.DetectCurrent();

        if (req.Kind == "text")
        {
            var text = req.Text ?? "";
            var utf8 = Encoding.UTF8.GetBytes(text);
            if (text.Length > MaxClipboardTextLength || utf8.Length > MaxClipboardTextBytes)
                return new AgentClipboardSetResponseDto(false, Error: "CLIPBOARD_TOO_LARGE", Message: "剪贴板文本超出 1 MB 上限。");

            var ok = await WriteClipboardBytesAsync(session, isImage: false, utf8, ct).ConfigureAwait(false);
            if (!ok)
                return new AgentClipboardSetResponseDto(false, Error: "CLIPBOARD_TOOL_MISSING", Message: "未检测到可用的剪贴板工具（请安装 xclip 或 wl-clipboard）。");

            var sha = ComputePayloadSha256("text", utf8);
            lock (_clipboardLock)
            {
                _lastClipboardSha256 = sha;
                _clipboardSequence++;
            }
            return new AgentClipboardSetResponseDto(true, sha, Message: "剪贴板文本已同步。");
        }

        if (req.Kind == "image")
        {
            if (string.IsNullOrWhiteSpace(req.ImageBase64))
                return new AgentClipboardSetResponseDto(false, Error: "EMPTY_IMAGE", Message: "图片数据为空。");

            byte[] pngBytes;
            try
            {
                pngBytes = Convert.FromBase64String(req.ImageBase64);
            }
            catch (FormatException)
            {
                return new AgentClipboardSetResponseDto(false, Error: "INVALID_IMAGE_BASE64", Message: "剪贴板图片编码无效。");
            }

            if (pngBytes.Length == 0 || pngBytes.Length > MaxClipboardImagePngBytes)
                return new AgentClipboardSetResponseDto(false, Error: "CLIPBOARD_TOO_LARGE", Message: "剪贴板图片超出 8 MB 上限。");

            if (!IsPngSignature(pngBytes))
                return new AgentClipboardSetResponseDto(false, Error: "INVALID_PNG", Message: "剪贴板图片不是有效的 PNG 格式。");

            var ok = await WriteClipboardBytesAsync(session, isImage: true, pngBytes, ct).ConfigureAwait(false);
            if (!ok)
                return new AgentClipboardSetResponseDto(false, Error: "CLIPBOARD_TOOL_MISSING", Message: "当前会话缺少支持图片剪贴板的工具（请安装 xclip 或 wl-clipboard）。");

            var sha = ComputePayloadSha256("image", pngBytes);
            lock (_clipboardLock)
            {
                _lastClipboardSha256 = sha;
                _clipboardSequence++;
            }
            return new AgentClipboardSetResponseDto(true, sha, Message: "剪贴板图片已同步。");
        }

        return new AgentClipboardSetResponseDto(false, Error: "UNSUPPORTED_KIND", Message: "不支持的剪贴板类型。");
    }

    private static async Task<bool> WriteClipboardBytesAsync(
        LinuxDesktopSessionInfo session,
        bool isImage,
        byte[] bytes,
        CancellationToken ct)
    {
        if (session.DisplayServer == LinuxDisplayServer.Wayland && session.HasWlClipboard)
        {
            var mime = isImage ? "image/png" : "text/plain;charset=utf-8";
            return await RunProcessWriteStdinAsync("wl-copy", ["--type", mime], bytes, ct).ConfigureAwait(false);
        }

        if (session.HasXclip)
        {
            string[] args = isImage
                ? ["-selection", "clipboard", "-t", "image/png", "-i"]
                : ["-selection", "clipboard", "-i"];
            return await RunProcessWriteStdinAsync("xclip", args, bytes, ct).ConfigureAwait(false);
        }

        if (!isImage && session.HasXsel)
            return await RunProcessWriteStdinAsync("xsel", ["--clipboard", "--input"], bytes, ct).ConfigureAwait(false);

        if (session.HasWlClipboard)
        {
            var mime = isImage ? "image/png" : "text/plain;charset=utf-8";
            return await RunProcessWriteStdinAsync("wl-copy", ["--type", mime], bytes, ct).ConfigureAwait(false);
        }

        return false;
    }

    private AgentClipboardDto CurrentNoneClipboardDto()
    {
        lock (_clipboardLock)
            return new AgentClipboardDto(_clipboardSequence, "none", null, null, _lastClipboardSha256);
    }

    private AgentClipboardDto RecordClipboardReadText(string text)
    {
        var sha = ComputePayloadSha256("text", Encoding.UTF8.GetBytes(text));
        lock (_clipboardLock)
        {
            if (!string.Equals(sha, _lastClipboardSha256, StringComparison.Ordinal))
            {
                _lastClipboardSha256 = sha;
                _clipboardSequence++;
            }
            return new AgentClipboardDto(_clipboardSequence, "text", text, null, sha);
        }
    }

    private AgentClipboardDto RecordClipboardReadImage(byte[] pngBytes)
    {
        var sha = ComputePayloadSha256("image", pngBytes);
        lock (_clipboardLock)
        {
            if (!string.Equals(sha, _lastClipboardSha256, StringComparison.Ordinal))
            {
                _lastClipboardSha256 = sha;
                _clipboardSequence++;
            }
            return new AgentClipboardDto(_clipboardSequence, "image", null, Convert.ToBase64String(pngBytes), sha);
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
        _originalExactRefreshRate = LinuxXrandrParser.TryValidateExactRefreshRate(persisted.ExactRefreshRate, out var safeExactRate)
            ? safeExactRate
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
                {
                    return new AgentDisplayStateDto(
                        parsed.CurrentMode,
                        parsed.SupportedModes,
                        _displayOverrideActive,
                        _originalDisplayMode);
                }
            }

            return new AgentDisplayStateDto(
                new DisplayModeInfo(1920, 1080, 60),
                [],
                _displayOverrideActive,
                _originalDisplayMode);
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
                    Message: "当前为 Wayland 桌面会话，暂不支持远程自动切换显示器分辨率（已安全跳过并保持原分辨率；如需自适应分辨率请在登录界面切换为 Ubuntu on Xorg）。");
            }

            if (session.DisplayServer != LinuxDisplayServer.X11 || !session.HasXrandr)
            {
                return new AgentDisplayApplyResultDto(
                    Ok: true,
                    Changed: false,
                    Error: "XRANDR_UNAVAILABLE",
                    Message: "当前无可用 X11 显示器输出（未检测到 X11 会话或 xrandr 工具），已安全跳过分辨率调整。");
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
                return new AgentDisplayApplyResultDto(
                    Ok: false,
                    Changed: false,
                    Applied: currentInfo,
                    Error: "INVALID_DISPLAY_MODE",
                    Message: ex.Message);
            }

            var ok = await TryRunExitCodeAsync("xrandr", applyArgs, ct).ConfigureAwait(false);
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
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                {
                    _logger?.Invoke($"Failed to persist display override snapshot: {ex.Message}");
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
                : origMode.RefreshRate.ToString(System.Globalization.CultureInfo.InvariantCulture);

            var restoreChain = LinuxXrandrParser.BuildRestoreArgumentChain(
                output,
                origMode.Width,
                origMode.Height,
                rateForRestore);

            foreach (var args in restoreChain)
            {
                if (await TryRunExitCodeAsync("xrandr", args, ct).ConfigureAwait(false))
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
            _displayOpLock.Release();
        }
    }

    private static async Task<XrandrParseResult> QueryXrandrAsync(CancellationToken ct)
    {
        var (ok, stdoutBytes) = await RunProcessReadBytesAsync("xrandr", ["--query"], 512 * 1024, ct).ConfigureAwait(false);
        if (!ok || stdoutBytes.Length == 0)
            return new XrandrParseResult(null, null, []);

        return LinuxXrandrParser.Parse(Encoding.UTF8.GetString(stdoutBytes));
    }

    private static async Task<AgentPowerResultDto> ExecuteLocalLockAsync(CancellationToken ct)
    {
        var sessionId = Environment.GetEnvironmentVariable("XDG_SESSION_ID")?.Trim();
        string[] lockArgs = !string.IsNullOrEmpty(sessionId) && sessionId.All(ch => char.IsAsciiLetterOrDigit(ch) || ch is '-' or '_')
            ? ["lock-session", sessionId]
            : ["lock-session"];

        if (await TryRunExitCodeAsync("loginctl", lockArgs, ct).ConfigureAwait(false))
            return new AgentPowerResultDto(true, "lock", null, "已锁定远程主机屏幕。");

        if (await TryRunExitCodeAsync("xdg-screensaver", ["lock"], ct).ConfigureAwait(false))
            return new AgentPowerResultDto(true, "lock", null, "已锁定远程主机屏幕。");

        return new AgentPowerResultDto(false, "lock", "LOCK_FAILED", "调用 loginctl / xdg-screensaver 锁屏失败。");
    }

    private void SchedulePowerOperation(bool isRestart)
    {
        CancellationTokenSource cts;
        lock (_powerLock)
        {
            _pendingPowerCts?.Cancel();
            _pendingPowerCts?.Dispose();
            cts = new CancellationTokenSource();
            _pendingPowerCts = cts;
        }

        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(TimeSpan.FromSeconds(5), cts.Token).ConfigureAwait(false);
                if (cts.IsCancellationRequested)
                    return;

                var primaryArg = isRestart ? "reboot" : "poweroff";
                if (!await TryRunExitCodeAsync("systemctl", [primaryArg], CancellationToken.None).ConfigureAwait(false))
                {
                    var fallbackArg = isRestart ? "-r" : "-h";
                    _ = await TryRunExitCodeAsync("shutdown", [fallbackArg, "now"], CancellationToken.None).ConfigureAwait(false);
                }
            }
            catch (OperationCanceledException)
            {
            }
            catch (Exception ex)
            {
                _logger?.Invoke($"Power execution failed: {ex.Message}");
            }
        }, CancellationToken.None);
    }

    private void CancelPendingPowerAction()
    {
        lock (_powerLock)
        {
            try { _pendingPowerCts?.Cancel(); } catch { }
            _pendingPowerCts?.Dispose();
            _pendingPowerCts = null;
        }
    }

    private async Task<SessionBridgeResponse> SendToSessionBridgeAsync(
        SessionBridgeRequest request,
        CancellationToken ct,
        bool allowSpawn = true)
    {
        var candidates = LinuxUserSessionDiscovery.DiscoverBridgeSocketCandidates(_sessionBridgeSocketOverride);
        foreach (var socketPath in candidates)
        {
            var first = await SendBridgeDirectOnceAsync(socketPath, request, ct).ConfigureAwait(false);
            if (first is not null)
                return first;
        }

        if (allowSpawn && _isSystemService && string.IsNullOrWhiteSpace(_sessionBridgeSocketOverride))
        {
            var launchedSocket = await EnsureSessionBridgeLaunchedAsync(ct).ConfigureAwait(false);
            if (!string.IsNullOrEmpty(launchedSocket))
            {
                var retry = await SendBridgeDirectOnceAsync(launchedSocket, request, ct).ConfigureAwait(false);
                if (retry is not null)
                    return retry;
            }
        }

        return new SessionBridgeResponse(false, Error: "桌面交互会话桥接未运行（请确认用户已登录桌面或已启用 remotedesk-session-bridge.service）。");
    }

    private async Task<string?> EnsureSessionBridgeLaunchedAsync(CancellationToken ct)
    {
        await _bridgeLaunchLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            foreach (var existing in LinuxUserSessionDiscovery.DiscoverBridgeSocketCandidates())
            {
                if (await IsUnixSocketReachableAsync(existing, ct).ConfigureAwait(false))
                    return existing;
            }

            var active = LinuxUserSessionDiscovery.DiscoverActiveUserSession();
            var exePath = Environment.ProcessPath;
            if (active is null || string.IsNullOrEmpty(exePath) || !File.Exists(exePath))
                return null;

            var targetSocket = Path.Combine(active.RuntimeDir, "remotedesk", "session-bridge.sock");
            TrySpawnSessionBridgeForUser(active, exePath);

            for (var i = 0; i < 14; i++)
            {
                await Task.Delay(150, ct).ConfigureAwait(false);
                if (await IsUnixSocketReachableAsync(targetSocket, ct).ConfigureAwait(false))
                    return targetSocket;
            }

            return null;
        }
        finally
        {
            _bridgeLaunchLock.Release();
        }
    }

    private void TrySpawnSessionBridgeForUser(LinuxActiveUserSession user, string exePath)
    {
        try
        {
            var si = new ProcessStartInfo("runuser")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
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
            si.ArgumentList.Add(exePath);
            si.ArgumentList.Add("--session-bridge");

            using var proc = Process.Start(si);
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or InvalidOperationException)
        {
            _logger?.Invoke($"Failed to spawn session bridge for {user.UserName}: {ex.Message}");
        }
    }

    private static async Task<bool> IsUnixSocketReachableAsync(string socketPath, CancellationToken ct)
    {
        if (!File.Exists(socketPath))
            return false;

        try
        {
            using var sock = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            using var connectCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            connectCts.CancelAfter(250);
            await sock.ConnectAsync(new UnixDomainSocketEndPoint(socketPath), connectCts.Token).ConfigureAwait(false);
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static async Task<SessionBridgeResponse?> SendBridgeDirectOnceAsync(
        string socketPath,
        SessionBridgeRequest request,
        CancellationToken ct)
    {
        if (!File.Exists(socketPath))
            return null;

        try
        {
            using var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            using var connectCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            connectCts.CancelAfter(BridgeConnectTimeout);
            await socket.ConnectAsync(new UnixDomainSocketEndPoint(socketPath), connectCts.Token).ConfigureAwait(false);

            using var ioCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            ioCts.CancelAfter(BridgeIoTimeout);

            using var stream = new NetworkStream(socket, ownsSocket: false);
            using var writer = new StreamWriter(stream, new UTF8Encoding(false), leaveOpen: true) { AutoFlush = true };
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);

            await writer.WriteLineAsync(JsonSerializer.Serialize(request, JsonOptions)).ConfigureAwait(false);
            var raw = await reader.ReadToEndAsync(ioCts.Token).ConfigureAwait(false);
            if (string.IsNullOrWhiteSpace(raw))
                return new SessionBridgeResponse(false, Error: "会话桥接未返回有效响应。");

            return JsonSerializer.Deserialize<SessionBridgeResponse>(raw, JsonOptions)
                ?? new SessionBridgeResponse(false, Error: "无法解析会话桥接响应。");
        }
        catch (JsonException)
        {
            return new SessionBridgeResponse(false, Error: "会话桥接返回了无效的 JSON 数据。");
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return null;
        }
        catch (Exception ex) when (ex is IOException or SocketException or TimeoutException or UnauthorizedAccessException)
        {
            return null;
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

    private static async Task<(bool Ok, byte[] Output)> RunProcessReadBytesAsync(
        string fileName,
        string[] args,
        int maxBytes,
        CancellationToken ct)
    {
        try
        {
            var si = new ProcessStartInfo(fileName)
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
                return (false, []);

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(CommandTimeout);

            using var ms = new MemoryStream();
            var buffer = new byte[16 * 1024];
            var stdout = proc.StandardOutput.BaseStream;
            while (ms.Length < maxBytes)
            {
                var toRead = (int)Math.Min(buffer.Length, maxBytes - ms.Length);
                var read = await stdout.ReadAsync(buffer.AsMemory(0, toRead), timeoutCts.Token).ConfigureAwait(false);
                if (read == 0)
                    break;
                ms.Write(buffer, 0, read);
            }

            await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            return (proc.ExitCode == 0, ms.ToArray());
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return (false, []);
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or InvalidOperationException)
        {
            return (false, []);
        }
    }

    private static async Task<bool> RunProcessWriteStdinAsync(
        string fileName,
        string[] args,
        byte[] inputBytes,
        CancellationToken ct)
    {
        try
        {
            var si = new ProcessStartInfo(fileName)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                // Do not pipe stdout/stderr: xclip/wl-copy fork a background selection owner
                // that may inherit open pipe descriptors and cause parent waits to hang.
                RedirectStandardOutput = false,
                RedirectStandardError = false,
            };
            foreach (var arg in args)
                si.ArgumentList.Add(arg);

            using var proc = Process.Start(si);
            if (proc is null)
                return false;

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(CommandTimeout);

            await proc.StandardInput.BaseStream.WriteAsync(inputBytes, timeoutCts.Token).ConfigureAwait(false);
            await proc.StandardInput.BaseStream.FlushAsync(timeoutCts.Token).ConfigureAwait(false);
            proc.StandardInput.Close();

            await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            return proc.ExitCode == 0;
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return false;
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or InvalidOperationException)
        {
            return false;
        }
    }

    private static async Task<bool> TryRunExitCodeAsync(string fileName, string[] args, CancellationToken ct)
    {
        try
        {
            var si = new ProcessStartInfo(fileName)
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
            timeoutCts.CancelAfter(CommandTimeout);
            await proc.WaitForExitAsync(timeoutCts.Token).ConfigureAwait(false);
            return proc.ExitCode == 0;
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return false;
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or InvalidOperationException)
        {
            return false;
        }
    }

    private static void TryChownForUser(string path, uint uid, uint gid)
    {
        if (!OperatingSystem.IsLinux())
            return;
        try
        {
            _ = chown(path, uid, gid);
        }
        catch
        {
        }
    }

    [DllImport("libc", SetLastError = true)]
    private static extern int chown(string pathname, uint owner, uint group);
}
