using System.Text.Json;
using RemoteDesk;

internal static class SunshinePrivilegePolicyChecks
{
    public static IEnumerable<(string Name, Action Run)> CreateTests(string tempRoot) =>
    [
        ("SunshinePrivilegePolicy defers to registered external SunshineService", () =>
        {
            var runningDecision = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: true,
                ExternalSunshineServiceRegistered: true,
                ExternalSunshineServiceRunning: true,
                ActiveConsoleSessionId: 1,
                RunningProcesses: []));
            Equal(SunshineReconciliationAction.KeepRunning, runningDecision.Action);
            Equal(false, runningDecision.ShouldStopExisting);
            Equal(false, runningDecision.ShouldStart);
            Equal(false, runningDecision.CountTowardCrashBackoff);

            var stoppedDecision = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: true,
                ExternalSunshineServiceRegistered: true,
                ExternalSunshineServiceRunning: false,
                ActiveConsoleSessionId: 1,
                RunningProcesses: []));
            Equal(SunshineReconciliationAction.StartExternalService, stoppedDecision.Action);
            Equal(false, stoppedDecision.ShouldStopExisting);
            Equal(true, stoppedDecision.ShouldStart);
            Equal(true, stoppedDecision.CountTowardCrashBackoff);
        }),

        ("SunshinePrivilegePolicy waits cleanly when no active console session exists (0xFFFFFFFF or Session 0)", () =>
        {
            var detachedDecision = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: true,
                ExternalSunshineServiceRegistered: false,
                ExternalSunshineServiceRunning: false,
                ActiveConsoleSessionId: SunshinePrivilegePolicy.NoActiveConsoleSession,
                RunningProcesses: []));
            Equal(SunshineReconciliationAction.WaitForActiveConsoleSession, detachedDecision.Action);
            Equal(false, detachedDecision.ShouldStart);
            Equal(false, detachedDecision.ShouldStopExisting);
            Equal(false, detachedDecision.CountTowardCrashBackoff);

            var sessionZeroDecision = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: true,
                ExternalSunshineServiceRegistered: false,
                ExternalSunshineServiceRunning: false,
                ActiveConsoleSessionId: 0,
                RunningProcesses: []));
            Equal(SunshineReconciliationAction.WaitForActiveConsoleSession, sessionZeroDecision.Action);
            Equal(false, sessionZeroDecision.ShouldStart);
            Equal(false, sessionZeroDecision.CountTowardCrashBackoff);
        }),

        ("SunshinePrivilegePolicy keeps healthy LocalSystem process in active console session", () =>
        {
            var healthy = new SunshineProcessSnapshot(1234, SessionId: 2, IsLocalSystem: true, ExecutablePath: @"C:\Users\A\AppData\Local\RemoteDesk\engines\sunshine\sunshine.exe");
            var decision = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: true,
                ExternalSunshineServiceRegistered: false,
                ExternalSunshineServiceRunning: false,
                ActiveConsoleSessionId: 2,
                RunningProcesses: [healthy]));

            Equal(SunshineReconciliationAction.KeepRunning, decision.Action);
            Equal(false, decision.ShouldStopExisting);
            Equal(false, decision.ShouldStart);
            Equal(false, decision.CountTowardCrashBackoff);
        }),

        ("SunshinePrivilegePolicy replaces non-SYSTEM process without crash-loop backoff", () =>
        {
            var userProc = new SunshineProcessSnapshot(2222, SessionId: 1, IsLocalSystem: false, ExecutablePath: @"C:\Users\A\AppData\Local\RemoteDesk\engines\sunshine\sunshine.exe");
            var decision = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: true,
                ExternalSunshineServiceRegistered: false,
                ExternalSunshineServiceRunning: false,
                ActiveConsoleSessionId: 1,
                RunningProcesses: [userProc]));

            Equal(SunshineReconciliationAction.ReplaceNonSystemProcess, decision.Action);
            Equal(true, decision.ShouldStopExisting);
            Equal(true, decision.ShouldStart);
            Equal(false, decision.CountTowardCrashBackoff);

            var now = DateTimeOffset.UtcNow;
            Equal(false, SunshinePrivilegePolicy.ShouldDelayRestart(decision, consecutiveRestarts: 5, lastStartUtc: now.AddSeconds(-2), nowUtc: now));
        }),

        ("SunshinePrivilegePolicy replaces LocalSystem process in stale session without crash-loop backoff", () =>
        {
            var staleProc = new SunshineProcessSnapshot(3333, SessionId: 1, IsLocalSystem: true, ExecutablePath: @"C:\Users\A\AppData\Local\RemoteDesk\engines\sunshine\sunshine.exe");
            var decision = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: true,
                ExternalSunshineServiceRegistered: false,
                ExternalSunshineServiceRunning: false,
                ActiveConsoleSessionId: 2,
                RunningProcesses: [staleProc]));

            Equal(SunshineReconciliationAction.ReplaceStaleSessionProcess, decision.Action);
            Equal(true, decision.ShouldStopExisting);
            Equal(true, decision.ShouldStart);
            Equal(false, decision.CountTowardCrashBackoff);

            var now = DateTimeOffset.UtcNow;
            Equal(false, SunshinePrivilegePolicy.ShouldDelayRestart(decision, consecutiveRestarts: 4, lastStartUtc: now.AddSeconds(-1), nowUtc: now));
        }),

        ("SunshinePrivilegePolicy starts as LocalSystem when no process is running and applies crash-loop backoff", () =>
        {
            var decision = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: true,
                ExternalSunshineServiceRegistered: false,
                ExternalSunshineServiceRunning: false,
                ActiveConsoleSessionId: 1,
                RunningProcesses: []));

            Equal(SunshineReconciliationAction.StartAsSystem, decision.Action);
            Equal(false, decision.ShouldStopExisting);
            Equal(true, decision.ShouldStart);
            Equal(true, decision.CountTowardCrashBackoff);

            var now = DateTimeOffset.UtcNow;
            // First start (0 restarts) is never delayed.
            Equal(false, SunshinePrivilegePolicy.ShouldDelayRestart(decision, consecutiveRestarts: 0, lastStartUtc: DateTimeOffset.MinValue, nowUtc: now));
            // 1 consecutive restart => 60s backoff; 10s elapsed should delay, 65s elapsed should allow.
            Equal(TimeSpan.FromSeconds(60), SunshinePrivilegePolicy.ComputeRestartBackoff(1));
            Equal(true, SunshinePrivilegePolicy.ShouldDelayRestart(decision, consecutiveRestarts: 1, lastStartUtc: now.AddSeconds(-10), nowUtc: now));
            Equal(false, SunshinePrivilegePolicy.ShouldDelayRestart(decision, consecutiveRestarts: 1, lastStartUtc: now.AddSeconds(-65), nowUtc: now));
            // forceReprovision bypasses backoff.
            Equal(false, SunshinePrivilegePolicy.ShouldDelayRestart(decision, consecutiveRestarts: 3, lastStartUtc: now.AddSeconds(-5), nowUtc: now, forceReprovision: true));
        }),

        ("SunshinePrivilegePolicy handles non-service mode and summarizes runtime telemetry", () =>
        {
            var startUser = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: false,
                ExternalSunshineServiceRegistered: false,
                ExternalSunshineServiceRunning: false,
                ActiveConsoleSessionId: 1,
                RunningProcesses: []));
            Equal(SunshineReconciliationAction.StartInCurrentUserContext, startUser.Action);
            Equal(true, startUser.ShouldStart);
            Equal(true, startUser.CountTowardCrashBackoff);

            var userProc = new SunshineProcessSnapshot(4444, SessionId: 1, IsLocalSystem: false, ExecutablePath: null);
            var keepUser = SunshinePrivilegePolicy.Evaluate(new SunshineReconciliationInput(
                IsSystemService: false,
                ExternalSunshineServiceRegistered: false,
                ExternalSunshineServiceRunning: false,
                ActiveConsoleSessionId: 1,
                RunningProcesses: [userProc]));
            Equal(SunshineReconciliationAction.KeepRunning, keepUser.Action);

            var systemTelemetry = SunshinePrivilegePolicy.SummarizeTelemetry(
                [new SunshineProcessSnapshot(5000, SessionId: 2, IsLocalSystem: true, ExecutablePath: null)],
                activeConsoleSessionId: 2);
            Equal(true, systemTelemetry.RunningAsSystem);
            Equal<int?>(2, systemTelemetry.SessionId);

            var userTelemetry = SunshinePrivilegePolicy.SummarizeTelemetry([userProc], activeConsoleSessionId: 1);
            Equal(false, userTelemetry.RunningAsSystem);
            Equal<int?>(1, userTelemetry.SessionId);

            var emptyTelemetry = SunshinePrivilegePolicy.SummarizeTelemetry([], activeConsoleSessionId: 1);
            Equal(false, emptyTelemetry.RunningAsSystem);
            Equal<int?>(null, emptyTelemetry.SessionId);

            var externalServiceTelemetry = SunshinePrivilegePolicy.SummarizeTelemetry([], activeConsoleSessionId: 1, externalSunshineServiceRunning: true);
            Equal(true, externalServiceTelemetry.RunningAsSystem);
            Equal<int?>(1, externalServiceTelemetry.SessionId);
        }),

        ("AgentRuntimeStatus serializes SunshineRunningAsSystem and SunshineSessionId cleanly and SunshineManager pins LocalSystem config", () =>
        {
            var opts = new JsonSerializerOptions(JsonSerializerDefaults.Web);
            var status = new AgentRuntimeStatus(
                ServiceRunning: true,
                IsSystemService: true,
                EasyTierRunning: true,
                EasyTierVirtualIpv4: "10.126.126.2",
                EasyTierPeers: [],
                EasyTierDetail: "ok",
                SunshineRunning: true,
                SunshineManagedReady: true,
                AgentPort: 47999,
                HostModeEnabled: true,
                SecurityPinRequired: false,
                LastCheckinUtc: 1_750_000_000L,
                LastError: null)
            {
                SunshineRunningAsSystem = true,
                SunshineSessionId = 2,
            };

            var json = JsonSerializer.Serialize(status, opts);
            var parsed = JsonSerializer.Deserialize<AgentRuntimeStatus>(json, opts);
            Equal(true, parsed?.SunshineRunningAsSystem);
            Equal<int?>(2, parsed?.SunshineSessionId);

            // LocalSystem config hardening on Windows enforces ddx capture, disables tray, and pins config-local paths.
            var dir = Path.Combine(tempRoot, "sunshine-sys-" + Guid.NewGuid().ToString("N"));
            var cfgDir = Path.Combine(dir, "config");
            Directory.CreateDirectory(cfgDir);
            try
            {
                var confPath = Path.Combine(cfgDir, "sunshine.conf");
                File.WriteAllText(confPath, "capture = wgc\nsystem_tray = enabled\n");
                SunshineManager.EnsureSafeLocalConfig(confPath, isManagedInstall: true, forSystemService: true);
                var text = File.ReadAllText(confPath);
                Equal(true, text.Contains("system_tray = disabled", StringComparison.Ordinal));
                if (OperatingSystem.IsWindows())
                {
                    Equal(true, text.Contains("capture = ddx", StringComparison.Ordinal));
                    Equal(false, text.Contains("capture = wgc", StringComparison.Ordinal));
                    Equal(true, text.Contains($"file_state = {Path.Combine(cfgDir, "sunshine_state.json")}", StringComparison.Ordinal));
                    Equal(true, text.Contains($"credentials_file = {Path.Combine(cfgDir, "sunshine_state.json")}", StringComparison.Ordinal));
                    Equal(true, text.Contains($"file_apps = {Path.Combine(cfgDir, "apps.json")}", StringComparison.Ordinal));
                    Equal(true, text.Contains($"pkey = {Path.Combine(cfgDir, "credentials", "cakey.pem")}", StringComparison.Ordinal));
                    Equal(true, text.Contains($"cert = {Path.Combine(cfgDir, "credentials", "cacert.pem")}", StringComparison.Ordinal));
                    Equal(true, text.Contains($"log_path = {Path.Combine(cfgDir, "sunshine.log")}", StringComparison.Ordinal));
                    Equal(true, Directory.Exists(Path.Combine(cfgDir, "credentials")));
                }
            }
            finally
            {
                if (Directory.Exists(dir))
                    Directory.Delete(dir, recursive: true);
            }
        }),

        ("SunshinePrivilegePolicy.EvaluateHostPrivilegeBanner avoids false-positive warning when Sunshine is stopped under running daemon", () =>
        {
            // Daemon running, Sunshine stopped, Host Mode off (even if raw false telemetry is passed): Ready banner, no warning.
            var stoppedIdle = SunshinePrivilegePolicy.EvaluateHostPrivilegeBanner(
                hostModeEnabled: false,
                sunshineRunning: false,
                sunshineServiceRegistered: false,
                daemonServiceRunning: true,
                sunshineRunningAsSystem: false);
            Equal(true, stoppedIdle.HasSystemPrivilege);
            Equal(false, stoppedIdle.HostActive);
            Equal(HostPrivilegeBannerMode.Ready, stoppedIdle.BannerMode);

            // Daemon running, Sunshine stopped, Host Mode on: Ready banner, NOT false-positive non-system warning.
            var stoppedHostOn = SunshinePrivilegePolicy.EvaluateHostPrivilegeBanner(
                hostModeEnabled: true,
                sunshineRunning: false,
                sunshineServiceRegistered: false,
                daemonServiceRunning: true,
                sunshineRunningAsSystem: false);
            Equal(true, stoppedHostOn.HasSystemPrivilege);
            Equal(true, stoppedHostOn.HostActive);
            Equal(HostPrivilegeBannerMode.Ready, stoppedHostOn.BannerMode);

            // Daemon running, Sunshine running as non-SYSTEM (telemetry == false): daemon non-system warning.
            var nonSystemUnderDaemon = SunshinePrivilegePolicy.EvaluateHostPrivilegeBanner(
                hostModeEnabled: true,
                sunshineRunning: true,
                sunshineServiceRegistered: false,
                daemonServiceRunning: true,
                sunshineRunningAsSystem: false);
            Equal(false, nonSystemUnderDaemon.HasSystemPrivilege);
            Equal(true, nonSystemUnderDaemon.HostActive);
            Equal(HostPrivilegeBannerMode.WarningDaemonNonSystemProcess, nonSystemUnderDaemon.BannerMode);

            // Daemon running, Sunshine running as SYSTEM (telemetry == true or null fallback): Ready.
            var systemUnderDaemon = SunshinePrivilegePolicy.EvaluateHostPrivilegeBanner(
                hostModeEnabled: true,
                sunshineRunning: true,
                sunshineServiceRegistered: false,
                daemonServiceRunning: true,
                sunshineRunningAsSystem: true);
            Equal(true, systemUnderDaemon.HasSystemPrivilege);
            Equal(HostPrivilegeBannerMode.Ready, systemUnderDaemon.BannerMode);

            var pendingTelemetryUnderDaemon = SunshinePrivilegePolicy.EvaluateHostPrivilegeBanner(
                hostModeEnabled: true,
                sunshineRunning: true,
                sunshineServiceRegistered: false,
                daemonServiceRunning: true,
                sunshineRunningAsSystem: null);
            Equal(true, pendingTelemetryUnderDaemon.HasSystemPrivilege);
            Equal(HostPrivilegeBannerMode.Ready, pendingTelemetryUnderDaemon.BannerMode);

            // Daemon stopped, Sunshine running without service: Standard user warning.
            var standardUserRunning = SunshinePrivilegePolicy.EvaluateHostPrivilegeBanner(
                hostModeEnabled: false,
                sunshineRunning: true,
                sunshineServiceRegistered: false,
                daemonServiceRunning: false,
                sunshineRunningAsSystem: null);
            Equal(false, standardUserRunning.HasSystemPrivilege);
            Equal(true, standardUserRunning.HostActive);
            Equal(HostPrivilegeBannerMode.WarningStandardUser, standardUserRunning.BannerMode);

            // Daemon stopped, external SunshineService registered & running: Ready.
            var externalSvcRunning = SunshinePrivilegePolicy.EvaluateHostPrivilegeBanner(
                hostModeEnabled: false,
                sunshineRunning: true,
                sunshineServiceRegistered: true,
                daemonServiceRunning: false,
                sunshineRunningAsSystem: null);
            Equal(true, externalSvcRunning.HasSystemPrivilege);
            Equal(HostPrivilegeBannerMode.Ready, externalSvcRunning.BannerMode);

            // Daemon stopped, Host Mode off, Sunshine stopped: None.
            var allOff = SunshinePrivilegePolicy.EvaluateHostPrivilegeBanner(
                hostModeEnabled: false,
                sunshineRunning: false,
                sunshineServiceRegistered: false,
                daemonServiceRunning: false,
                sunshineRunningAsSystem: null);
            Equal(false, allOff.HasSystemPrivilege);
            Equal(false, allOff.HostActive);
            Equal(HostPrivilegeBannerMode.None, allOff.BannerMode);
        }),
    ];

    private static void Equal<T>(T expected, T actual)
    {
        if (!EqualityComparer<T>.Default.Equals(expected, actual))
            throw new InvalidOperationException($"Expected {expected}, got {actual}.");
    }
}
