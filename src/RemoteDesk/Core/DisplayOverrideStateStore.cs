using System.IO;
using System.Text;
using System.Text.Json;

namespace RemoteDesk;

internal sealed record DisplayOverrideSnapshot(
    int Width,
    int Height,
    int RefreshRate,
    string? ExactRefreshRate = null,
    string? OutputName = null,
    string? SessionId = null,
    long SavedAtUtc = 0)
{
    public bool IsValid => Width > 0 && Height > 0 && RefreshRate > 0;

    public DisplayModeInfo ToDisplayModeInfo() => new(Width, Height, RefreshRate);
}

internal static class DisplayOverrideStateStore
{
    public const string DefaultFileName = "display-override-state.json";

    private static readonly object SyncRoot = new();
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web)
    {
        WriteIndented = true,
    };

    public static string GetDefaultStatePath(string baseDirectory)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(baseDirectory);
        return Path.Combine(baseDirectory, DefaultFileName);
    }

    /// <summary>
    /// Atomically persists <paramref name="snapshot"/> ONLY when no valid snapshot file already exists at <paramref name="path"/>.
    /// Returns true if written, false if a valid snapshot already exists (protecting against 2nd-session clobbering).
    /// </summary>
    public static bool SaveIfAbsent(string path, DisplayOverrideSnapshot snapshot)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(path);
        ArgumentNullException.ThrowIfNull(snapshot);
        if (!snapshot.IsValid)
            throw new ArgumentOutOfRangeException(nameof(snapshot), "显示模式快照必须包含正数宽、高和刷新率。");

        var fullPath = Path.GetFullPath(path);
        lock (SyncRoot)
        {
            if (TryLoadInternal(fullPath) is not null)
                return false;

            var dir = Path.GetDirectoryName(fullPath);
            if (!string.IsNullOrEmpty(dir))
                Directory.CreateDirectory(dir);

            var toPersist = snapshot.SavedAtUtc > 0
                ? snapshot
                : snapshot with { SavedAtUtc = DateTimeOffset.UtcNow.ToUnixTimeSeconds() };

            var tempPath = Path.Combine(
                dir ?? ".",
                $".{Path.GetFileName(fullPath)}.{Guid.NewGuid():N}.tmp");

            try
            {
                var json = JsonSerializer.Serialize(toPersist, JsonOptions);
                File.WriteAllText(tempPath, json, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
                File.Move(tempPath, fullPath, overwrite: true);
                return true;
            }
            catch
            {
                TryDeleteFileQuietly(tempPath);
                throw;
            }
        }
    }

    /// <summary>
    /// Loads and validates a persisted original-display snapshot.
    /// Returns null gracefully if the file is missing, unreadable, corrupt JSON, or contains invalid dimensions.
    /// </summary>
    public static DisplayOverrideSnapshot? TryLoad(string path)
    {
        if (string.IsNullOrWhiteSpace(path))
            return null;

        lock (SyncRoot)
        {
            return TryLoadInternal(path);
        }
    }

    /// <summary>
    /// Deletes the persisted snapshot file idempotently if present.
    /// Returns true if a file existed and was deleted, false otherwise.
    /// </summary>
    public static bool Clear(string path)
    {
        if (string.IsNullOrWhiteSpace(path))
            return false;

        lock (SyncRoot)
        {
            if (!File.Exists(path))
                return false;

            try
            {
                File.Delete(path);
                return true;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                return false;
            }
        }
    }

    private static DisplayOverrideSnapshot? TryLoadInternal(string path)
    {
        try
        {
            if (!File.Exists(path))
                return null;

            var raw = File.ReadAllText(path, Encoding.UTF8);
            if (string.IsNullOrWhiteSpace(raw))
                return null;

            var snapshot = JsonSerializer.Deserialize<DisplayOverrideSnapshot>(raw, JsonOptions);
            return snapshot is { IsValid: true } ? snapshot : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or NotSupportedException)
        {
            return null;
        }
    }

    private static void TryDeleteFileQuietly(string filePath)
    {
        try
        {
            if (File.Exists(filePath))
                File.Delete(filePath);
        }
        catch
        {
        }
    }
}

internal enum WindowsDisplayRestoreStepKind
{
    ExactModeWithRefresh,
    ResolutionOnly,
    RegistryReset,
}

internal sealed record WindowsDisplayRestoreAttempt(
    WindowsDisplayRestoreStepKind Kind,
    uint DmFieldsMask,
    int Width,
    int Height,
    int RefreshRate,
    bool UseNullDevMode);

internal static class WindowsDisplayRestorePolicy
{
    public const uint DmPelsWidth = 0x00080000;
    public const uint DmPelsHeight = 0x00100000;
    public const uint DmDisplayFrequency = 0x00400000;

    public const uint ResolutionAndRefreshMask = DmPelsWidth | DmPelsHeight | DmDisplayFrequency;
    public const uint ResolutionOnlyMask = DmPelsWidth | DmPelsHeight;
    public const int DispChangeSuccessful = 0;

    /// <summary>
    /// Returns the safe Win32 DEVMODEW.dmFields mask for ChangeDisplaySettingsExW(null, ...),
    /// excluding DM_POSITION / DM_DISPLAYORIENTATION / DM_DISPLAYFIXEDOUTPUT that cause DISP_CHANGE_BADPARAM.
    /// </summary>
    public static uint BuildSafeRestoreDmFields(bool includeRefreshRate) =>
        includeRefreshRate ? ResolutionAndRefreshMask : ResolutionOnlyMask;

    /// <summary>
    /// Masks raw EnumDisplaySettingsExW dmFields down to only the safe mode-restore bits.
    /// </summary>
    public static uint MaskDevModeFields(uint rawDmFields, bool includeRefreshRate)
    {
        _ = rawDmFields;
        return BuildSafeRestoreDmFields(includeRefreshRate);
    }

    public static IReadOnlyList<WindowsDisplayRestoreAttempt> BuildRestoreSequence(DisplayModeInfo? original) =>
        BuildRestoreSequence(original is null
            ? null
            : new DisplayOverrideSnapshot(original.Width, original.Height, original.RefreshRate));

    public static IReadOnlyList<WindowsDisplayRestoreAttempt> BuildRestoreSequence(DisplayOverrideSnapshot? original)
    {
        var steps = new List<WindowsDisplayRestoreAttempt>(3);
        if (original is { Width: > 0, Height: > 0 })
        {
            if (original.RefreshRate > 0)
            {
                steps.Add(new WindowsDisplayRestoreAttempt(
                    WindowsDisplayRestoreStepKind.ExactModeWithRefresh,
                    ResolutionAndRefreshMask,
                    original.Width,
                    original.Height,
                    original.RefreshRate,
                    UseNullDevMode: false));
            }

            steps.Add(new WindowsDisplayRestoreAttempt(
                WindowsDisplayRestoreStepKind.ResolutionOnly,
                ResolutionOnlyMask,
                original.Width,
                original.Height,
                0,
                UseNullDevMode: false));
        }

        steps.Add(new WindowsDisplayRestoreAttempt(
            WindowsDisplayRestoreStepKind.RegistryReset,
            0u,
            0,
            0,
            0,
            UseNullDevMode: true));

        return steps;
    }

    public static (bool Succeeded, int LastResultCode, WindowsDisplayRestoreAttempt? SucceededAttempt) ExecuteRestoreSequence(
        DisplayOverrideSnapshot? original,
        Func<WindowsDisplayRestoreAttempt, int> applyAttempt)
    {
        ArgumentNullException.ThrowIfNull(applyAttempt);

        var steps = BuildRestoreSequence(original);
        var lastRc = -1;
        foreach (var step in steps)
        {
            lastRc = applyAttempt(step);
            if (lastRc == DispChangeSuccessful)
                return (true, lastRc, step);
        }

        return (false, lastRc, null);
    }
}
