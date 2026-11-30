using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace RemoteDesk;

internal sealed record LinuxSystemdServiceStatus(
    bool UnitInstalled,
    bool Enabled,
    bool Active,
    string? UnitPath);

internal static class LinuxServiceInstaller
{
    public const string SystemdUnitName = "remotedesk-agent.service";
    public const string SessionBridgeUnitName = "remotedesk-session-bridge.service";
    private const string EtcUnitPath = "/etc/systemd/system/remotedesk-agent.service";
    private const string LibUnitPath = "/lib/systemd/system/remotedesk-agent.service";
    private const string UsrLibUnitPath = "/usr/lib/systemd/system/remotedesk-agent.service";

    public static bool IsCurrentProcessRoot() =>
        OperatingSystem.IsLinux() && geteuid() == 0;

    public static LinuxSystemdServiceStatus GetServiceStatus()
    {
        if (!OperatingSystem.IsLinux())
            return new LinuxSystemdServiceStatus(false, false, false, null);

        var unitPath = new[] { EtcUnitPath, LibUnitPath, UsrLibUnitPath }.FirstOrDefault(File.Exists);
        var hasSystemd = Directory.Exists("/run/systemd/system");
        var enabled = hasSystemd && RunSystemctlQuiet(userScope: false, "is-enabled", SystemdUnitName);
        var active = hasSystemd && RunSystemctlQuiet(userScope: false, "is-active", SystemdUnitName);
        var installed = unitPath is not null || enabled || active;

        return new LinuxSystemdServiceStatus(installed, enabled, active, unitPath);
    }

    public static (bool Installed, bool Enabled, bool Active) GetSessionBridgeServiceStatus()
    {
        if (!OperatingSystem.IsLinux())
            return (false, false, false);

        var userUnit = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            ".config", "systemd", "user", SessionBridgeUnitName);
        var installed = File.Exists(userUnit) ||
                        File.Exists($"/usr/lib/systemd/user/{SessionBridgeUnitName}") ||
                        File.Exists($"/etc/systemd/user/{SessionBridgeUnitName}");
        var hasSystemd = Directory.Exists("/run/systemd/system");
        var enabled = hasSystemd && RunSystemctlQuiet(userScope: true, "is-enabled", SessionBridgeUnitName);
        var active = hasSystemd && RunSystemctlQuiet(userScope: true, "is-active", SessionBridgeUnitName);
        return (installed || enabled || active, enabled, active);
    }

    public static int InstallOrUpdateAndStart(string? executablePath = null)
    {
        if (!OperatingSystem.IsLinux())
            return 1;

        if (!IsCurrentProcessRoot())
            return RunElevatedSelf("--install-service").ExitCode;

        var exe = ResolveAgentExecutablePath(executablePath);
        if (string.IsNullOrEmpty(exe) || !File.Exists(exe))
            return 2;

        if (!Directory.Exists("/run/systemd/system"))
        {
            Console.Error.WriteLine("当前环境未运行 systemd，无法安装或启动系统守护服务。");
            return 3;
        }

        EasyTierManager.StopMesh();

        Directory.CreateDirectory("/var/lib/remotedesk");
        Directory.CreateDirectory("/var/log/remotedesk");

        if (!File.Exists(LibUnitPath) || !string.Equals(exe, "/opt/remotedesk/remotedesk-agent", StringComparison.Ordinal))
        {
            var unitContent = BuildSystemdUnitContent(exe);
            var unitDir = Path.GetDirectoryName(EtcUnitPath)!;
            Directory.CreateDirectory(unitDir);
            File.WriteAllText(EtcUnitPath, unitContent, new UTF8Encoding(false));
        }

        var rc = RunSystemctlExitCode(userScope: false, ["daemon-reload"]);
        if (rc != 0)
            return rc;

        rc = RunSystemctlExitCode(userScope: false, ["enable", "--now", SystemdUnitName]);
        return rc;
    }

    public static int StopAndUninstall(bool cleanupAllData = false)
    {
        if (!OperatingSystem.IsLinux())
            return 1;

        if (!IsCurrentProcessRoot())
        {
            var flag = cleanupAllData ? "--uninstall-service --cleanup-uninstall" : "--uninstall-service";
            return RunElevatedSelf(flag).ExitCode;
        }

        if (Directory.Exists("/run/systemd/system"))
        {
            _ = RunSystemctlExitCode(userScope: false, ["disable", "--now", SystemdUnitName]);
            if (File.Exists(EtcUnitPath))
            {
                try { File.Delete(EtcUnitPath); } catch { }
            }
            _ = RunSystemctlExitCode(userScope: false, ["daemon-reload"]);
        }

        EasyTierManager.StopMesh();
        HostServiceManager.StopSunshineHost();

        if (cleanupAllData)
        {
            foreach (var dir in new[] { "/var/lib/remotedesk", "/var/log/remotedesk", "/run/remotedesk" })
            {
                try
                {
                    if (Directory.Exists(dir))
                        Directory.Delete(dir, recursive: true);
                }
                catch
                {
                }
            }
        }

        return 0;
    }

    public static (bool Ok, string Message) StartSystemService()
    {
        if (!OperatingSystem.IsLinux())
            return (false, "仅支持 Linux systemd 服务管理。");

        if (IsCurrentProcessRoot())
        {
            var rc = RunSystemctlExitCode(userScope: false, ["start", SystemdUnitName]);
            return rc == 0 ? (true, "已启动 remotedesk-agent.service。") : (false, $"启动服务失败（退出码 {rc}）。");
        }

        var res = RunElevatedCommand("systemctl", ["start", SystemdUnitName]);
        return res.ExitCode == 0
            ? (true, "已启动 remotedesk-agent.service。")
            : (false, res.Message);
    }

    public static (bool Ok, string Message) StopSystemService()
    {
        if (!OperatingSystem.IsLinux())
            return (false, "仅支持 Linux systemd 服务管理。");

        if (IsCurrentProcessRoot())
        {
            var rc = RunSystemctlExitCode(userScope: false, ["stop", SystemdUnitName]);
            return rc == 0 ? (true, "已停止 remotedesk-agent.service。") : (false, $"停止服务失败（退出码 {rc}）。");
        }

        var res = RunElevatedCommand("systemctl", ["stop", SystemdUnitName]);
        return res.ExitCode == 0
            ? (true, "已停止 remotedesk-agent.service。")
            : (false, res.Message);
    }

    public static async Task<(bool Ok, bool CancelledByUser, string Message)> RunElevatedServiceCommandAsync(string flag)
    {
        if (!OperatingSystem.IsLinux())
            return (false, false, "仅支持 Linux 平台。");

        return await Task.Run(() =>
        {
            var res = RunElevatedSelf(flag);
            return (res.Ok, res.CancelledByUser, res.Message);
        }).ConfigureAwait(false);
    }

    internal static string BuildSystemdUnitContent(string agentExecutablePath)
    {
        var fullExe = Path.GetFullPath(agentExecutablePath);
        var workingDir = Path.GetDirectoryName(fullExe) ?? "/opt/remotedesk";
        var execLine = fullExe.Contains(' ', StringComparison.Ordinal)
            ? $"\"{fullExe}\" --system-service"
            : $"{fullExe} --system-service";

        return $"""
                [Unit]
                Description=RemoteDesk Linux Host Agent Daemon
                Documentation=https://github.com/zhengbaiyang/remote-desk
                After=network-online.target
                Wants=network-online.target

                [Service]
                Type=simple
                WorkingDirectory={workingDir}
                ExecStart={execLine}
                Restart=on-failure
                RestartSec=3
                RuntimeDirectory=remotedesk
                RuntimeDirectoryMode=0755
                StateDirectory=remotedesk
                StateDirectoryMode=0750
                LogsDirectory=remotedesk
                LogsDirectoryMode=0750
                KillMode=mixed
                TimeoutStopSec=15

                [Install]
                WantedBy=multi-user.target
                """;
    }

    private static (bool Ok, bool CancelledByUser, string Message, int ExitCode) RunElevatedSelf(string arguments)
    {
        var exe = ResolveAgentExecutablePath(null);
        if (string.IsNullOrWhiteSpace(exe) || !File.Exists(exe))
            return (false, false, "无法定位 remotedesk-agent 可执行文件路径。", 2);

        var args = arguments.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return RunElevatedCommand(exe, args);
    }

    private static (bool Ok, bool CancelledByUser, string Message, int ExitCode) RunElevatedCommand(string executable, string[] args)
    {
        var hasGraphical =
            !string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("DISPLAY")) ||
            !string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("WAYLAND_DISPLAY"));

        var elevator = hasGraphical && LinuxUserSessionDiscovery.HasCommandInPath("pkexec")
            ? "pkexec"
            : "sudo";

        var si = new ProcessStartInfo(elevator)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        si.ArgumentList.Add(executable);
        foreach (var arg in args)
            si.ArgumentList.Add(arg);

        try
        {
            using var proc = Process.Start(si);
            if (proc is null)
                return (false, false, $"无法拉起 {elevator} 提权进程。", 1);

            proc.WaitForExit();
            if (proc.ExitCode == 0)
                return (true, false, "操作成功。", 0);

            if (elevator == "pkexec" && proc.ExitCode is 126 or 127)
                return (false, true, "已取消管理员授权请求或 Polkit 认证失败。", proc.ExitCode);

            return (false, false, $"守护服务操作失败（退出码 {proc.ExitCode}）。", proc.ExitCode);
        }
        catch (Win32Exception ex)
        {
            return (false, false, $"提权命令执行失败：{ex.Message}", 1);
        }
    }

    private static string ResolveAgentExecutablePath(string? overridePath)
    {
        if (!string.IsNullOrWhiteSpace(overridePath) && File.Exists(overridePath))
            return Path.GetFullPath(overridePath);

        if (!string.IsNullOrWhiteSpace(Environment.ProcessPath) && File.Exists(Environment.ProcessPath))
            return Path.GetFullPath(Environment.ProcessPath);

        if (File.Exists("/opt/remotedesk/remotedesk-agent"))
            return "/opt/remotedesk/remotedesk-agent";

        return "";
    }

    private static bool RunSystemctlQuiet(bool userScope, string subcommand, string unit)
    {
        var args = userScope
            ? new[] { "--user", subcommand, "--quiet", unit }
            : new[] { subcommand, "--quiet", unit };
        return RunSystemctlExitCode(userScope: false, args) == 0;
    }

    private static int RunSystemctlExitCode(bool userScope, string[] args)
    {
        try
        {
            var si = new ProcessStartInfo("systemctl")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            if (userScope)
                si.ArgumentList.Add("--user");
            foreach (var arg in args)
                si.ArgumentList.Add(arg);

            using var proc = Process.Start(si);
            if (proc is null)
                return 1;

            if (!proc.WaitForExit(15_000))
            {
                try { proc.Kill(entireProcessTree: true); } catch { }
                return 124;
            }

            return proc.ExitCode;
        }
        catch (Exception ex) when (ex is Win32Exception or IOException or InvalidOperationException)
        {
            return 1;
        }
    }

    [DllImport("libc")]
    private static extern uint geteuid();
}
