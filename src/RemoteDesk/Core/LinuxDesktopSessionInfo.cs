using System.IO;

namespace RemoteDesk;

internal enum LinuxDisplayServer
{
    Unknown,
    X11,
    Wayland,
    Headless,
}

internal sealed record LinuxDesktopSessionInfo(
    LinuxDisplayServer DisplayServer,
    string? Display,
    string? WaylandDisplay,
    string? DesktopEnvironment,
    bool HasXclip,
    bool HasXsel,
    bool HasWlClipboard,
    bool HasXrandr)
{
    public static LinuxDesktopSessionInfo DetectCurrent()
    {
        var parsed = ParseEnvironment(
            Environment.GetEnvironmentVariable("XDG_SESSION_TYPE"),
            Environment.GetEnvironmentVariable("WAYLAND_DISPLAY"),
            Environment.GetEnvironmentVariable("DISPLAY"),
            Environment.GetEnvironmentVariable("XDG_CURRENT_DESKTOP") ?? Environment.GetEnvironmentVariable("DESKTOP_SESSION"));

        if (!OperatingSystem.IsLinux())
            return parsed;

        return parsed with
        {
            HasXclip = HasCommandInPath("xclip"),
            HasXsel = HasCommandInPath("xsel"),
            HasWlClipboard = HasCommandInPath("wl-copy") || HasCommandInPath("wl-paste"),
            HasXrandr = HasCommandInPath("xrandr"),
        };
    }

    public static LinuxDesktopSessionInfo ParseEnvironment(
        string? sessionType,
        string? waylandDisplay,
        string? x11Display,
        string? desktop)
    {
        var normalizedType = NormalizeEnvValue(sessionType);
        var normalizedWayland = NormalizeEnvValue(waylandDisplay);
        var normalizedX11 = NormalizeEnvValue(x11Display);
        var normalizedDesktop = NormalizeEnvValue(desktop);

        var displayServer = ResolveDisplayServer(normalizedType, normalizedWayland, normalizedX11);

        return new LinuxDesktopSessionInfo(
            DisplayServer: displayServer,
            Display: normalizedX11,
            WaylandDisplay: normalizedWayland,
            DesktopEnvironment: normalizedDesktop,
            HasXclip: false,
            HasXsel: false,
            HasWlClipboard: false,
            HasXrandr: false);
    }

    private static LinuxDisplayServer ResolveDisplayServer(
        string? sessionType,
        string? waylandDisplay,
        string? x11Display)
    {
        if (string.Equals(sessionType, "wayland", StringComparison.OrdinalIgnoreCase))
            return LinuxDisplayServer.Wayland;
        if (string.Equals(sessionType, "x11", StringComparison.OrdinalIgnoreCase))
            return LinuxDisplayServer.X11;
        if (string.Equals(sessionType, "tty", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(sessionType, "headless", StringComparison.OrdinalIgnoreCase))
        {
            return LinuxDisplayServer.Headless;
        }

        if (waylandDisplay is not null)
            return LinuxDisplayServer.Wayland;
        if (x11Display is not null)
            return LinuxDisplayServer.X11;

        return sessionType is null
            ? LinuxDisplayServer.Headless
            : LinuxDisplayServer.Unknown;
    }

    private static string? NormalizeEnvValue(string? value) =>
        string.IsNullOrWhiteSpace(value) ? null : value.Trim();

    private static bool HasCommandInPath(string commandName)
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
}
