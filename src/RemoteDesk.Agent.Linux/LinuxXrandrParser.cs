using System.Globalization;
using System.Text.RegularExpressions;

namespace RemoteDesk;

internal sealed record XrandrParseResult(
    string? PrimaryOutput,
    DisplayModeInfo? CurrentMode,
    DisplayModeInfo[] SupportedModes);

internal static partial class LinuxXrandrParser
{
    private const int MaxOutputNameLength = 64;
    private const int MaxDimension = 16384;
    private const int MaxRefreshRate = 1000;

    [GeneratedRegex(@"^([A-Za-z0-9][A-Za-z0-9._-]*)\s+connected(?:\s+(primary))?(?:\s+(\d+)x(\d+)\+\d+\+\d+)?", RegexOptions.CultureInvariant)]
    private static partial Regex ConnectedOutputHeaderRegex();

    [GeneratedRegex(@"^(\d+)x(\d+)$", RegexOptions.CultureInvariant)]
    private static partial Regex ModeResolutionRegex();

    [GeneratedRegex(@"^(\d+(?:\.\d+)?)", RegexOptions.CultureInvariant)]
    private static partial Regex RateNumberRegex();

    /// <summary>
    /// Parses <c>xrandr --query</c> stdout into the primary (or first connected) output name,
    /// its active mode, and a deduplicated list of supported modes sorted by pixel area descending
    /// then refresh rate descending.
    /// </summary>
    public static XrandrParseResult Parse(string? xrandrOutput)
    {
        if (string.IsNullOrWhiteSpace(xrandrOutput))
            return new XrandrParseResult(null, null, []);

        string? primaryName = null;
        DisplayModeInfo? primaryCurrent = null;
        List<DisplayModeInfo>? primaryModes = null;

        string? firstConnectedName = null;
        DisplayModeInfo? firstCurrent = null;
        List<DisplayModeInfo>? firstModes = null;

        string? activeSectionOutput = null;
        var activeSectionIsPrimary = false;
        DisplayModeInfo? activeSectionHeaderFallback = null;
        DisplayModeInfo? activeSectionCurrent = null;
        var activeSectionModes = new List<DisplayModeInfo>();

        void CommitSection()
        {
            if (activeSectionOutput is null)
                return;

            var effectiveCurrent = activeSectionCurrent ?? activeSectionHeaderFallback;
            if (activeSectionIsPrimary && primaryName is null)
            {
                primaryName = activeSectionOutput;
                primaryCurrent = effectiveCurrent;
                primaryModes = activeSectionModes;
            }
            if (firstConnectedName is null)
            {
                firstConnectedName = activeSectionOutput;
                firstCurrent = effectiveCurrent;
                firstModes = activeSectionModes;
            }
        }

        foreach (var rawLine in xrandrOutput.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries))
        {
            if (rawLine.StartsWith("Screen ", StringComparison.Ordinal))
            {
                CommitSection();
                activeSectionOutput = null;
                continue;
            }

            if (!char.IsWhiteSpace(rawLine[0]))
            {
                CommitSection();
                activeSectionOutput = null;
                activeSectionIsPrimary = false;
                activeSectionHeaderFallback = null;
                activeSectionCurrent = null;
                activeSectionModes = [];

                var match = ConnectedOutputHeaderRegex().Match(rawLine);
                if (!match.Success)
                    continue;

                var candidateOutput = match.Groups[1].Value;
                if (!TryValidateOutputName(candidateOutput, out var safeOutput))
                    continue;

                activeSectionOutput = safeOutput;
                activeSectionIsPrimary = match.Groups[2].Success;
                if (match.Groups[3].Success &&
                    match.Groups[4].Success &&
                    int.TryParse(match.Groups[3].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var hdrW) &&
                    int.TryParse(match.Groups[4].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var hdrH) &&
                    hdrW > 0 && hdrH > 0)
                {
                    activeSectionHeaderFallback = new DisplayModeInfo(hdrW, hdrH, 60);
                }
                continue;
            }

            if (activeSectionOutput is null)
                continue;

            ParseModeLine(rawLine, activeSectionModes, ref activeSectionCurrent);
        }

        CommitSection();

        var chosenOutput = primaryName ?? firstConnectedName;
        var chosenCurrent = primaryName is not null ? primaryCurrent : firstCurrent;
        var chosenModes = primaryName is not null ? primaryModes : firstModes;

        if (chosenOutput is null)
            return new XrandrParseResult(null, null, []);

        var deduplicated = DeduplicateAndSortModes(chosenModes ?? []);
        if (chosenCurrent is null && deduplicated.Length > 0)
            chosenCurrent = deduplicated[0];

        return new XrandrParseResult(chosenOutput, chosenCurrent, deduplicated);
    }

    public static string ValidateOutputName(string? output)
    {
        if (!TryValidateOutputName(output, out var normalized))
            throw new ArgumentException("显示器输出名称无效或包含非法字符。", nameof(output));
        return normalized;
    }

    public static bool TryValidateOutputName(string? output, out string normalized)
    {
        normalized = "";
        if (string.IsNullOrWhiteSpace(output))
            return false;

        var trimmed = output.Trim();
        if (trimmed.Length == 0 || trimmed.Length > MaxOutputNameLength || trimmed[0] == '-')
            return false;

        foreach (var ch in trimmed)
        {
            var allowed = char.IsAsciiLetterOrDigit(ch) || ch is '.' or '_' or '-';
            if (!allowed)
                return false;
        }

        normalized = trimmed;
        return true;
    }

    /// <summary>
    /// Builds safe argument tokens for <c>xrandr</c> without shell interpolation.
    /// </summary>
    public static string[] BuildXrandrApplyArguments(string output, int width, int height, int refreshRate)
    {
        var safeOutput = ValidateOutputName(output);
        if (width <= 0 || width > MaxDimension)
            throw new ArgumentOutOfRangeException(nameof(width), "分辨率宽度必须为正整数。");
        if (height <= 0 || height > MaxDimension)
            throw new ArgumentOutOfRangeException(nameof(height), "分辨率高度必须为正整数。");
        if (refreshRate <= 0 || refreshRate > MaxRefreshRate)
            throw new ArgumentOutOfRangeException(nameof(refreshRate), "刷新率必须为正整数。");

        return
        [
            "--output",
            safeOutput,
            "--mode",
            $"{width.ToString(CultureInfo.InvariantCulture)}x{height.ToString(CultureInfo.InvariantCulture)}",
            "--rate",
            refreshRate.ToString(CultureInfo.InvariantCulture),
        ];
    }

    private static void ParseModeLine(
        string rawLine,
        List<DisplayModeInfo> modes,
        ref DisplayModeInfo? currentMode)
    {
        var tokens = rawLine.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        if (tokens.Length < 2)
            return;

        var resMatch = ModeResolutionRegex().Match(tokens[0]);
        if (!resMatch.Success)
            return;

        if (!int.TryParse(resMatch.Groups[1].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var width) ||
            !int.TryParse(resMatch.Groups[2].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var height) ||
            width <= 0 || width > MaxDimension || height <= 0 || height > MaxDimension)
        {
            return;
        }

        for (var i = 1; i < tokens.Length; i++)
        {
            var token = tokens[i];
            if (token is "*" or "+" or "*+" or "+*")
                continue;

            var rateMatch = RateNumberRegex().Match(token);
            if (!rateMatch.Success)
                continue;

            if (!double.TryParse(rateMatch.Groups[1].Value, NumberStyles.Float, CultureInfo.InvariantCulture, out var parsedRate))
                continue;

            var hz = (int)Math.Round(parsedRate, MidpointRounding.AwayFromZero);
            if (hz <= 0 || hz > MaxRefreshRate)
                continue;

            var info = new DisplayModeInfo(width, height, hz);
            modes.Add(info);

            var isCurrent = token.Contains('*', StringComparison.Ordinal) ||
                            (i + 1 < tokens.Length && tokens[i + 1].Contains('*', StringComparison.Ordinal));
            if (isCurrent)
                currentMode = info;
        }
    }

    private static DisplayModeInfo[] DeduplicateAndSortModes(List<DisplayModeInfo> rawModes)
    {
        if (rawModes.Count == 0)
            return [];

        var seen = new HashSet<(int Width, int Height, int RefreshRate)>();
        var unique = new List<DisplayModeInfo>(rawModes.Count);
        foreach (var mode in rawModes)
        {
            if (mode.Width > 0 && mode.Height > 0 && mode.RefreshRate > 0 &&
                seen.Add((mode.Width, mode.Height, mode.RefreshRate)))
            {
                unique.Add(mode);
            }
        }

        unique.Sort((a, b) =>
        {
            var areaCmp = ((long)b.Width * b.Height).CompareTo((long)a.Width * a.Height);
            if (areaCmp != 0)
                return areaCmp;

            var hzCmp = b.RefreshRate.CompareTo(a.RefreshRate);
            if (hzCmp != 0)
                return hzCmp;

            return b.Width.CompareTo(a.Width);
        });

        return unique.ToArray();
    }
}
