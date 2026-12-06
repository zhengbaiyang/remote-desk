namespace RemoteDesk;

internal sealed record SunshineProcessSnapshot(
    int ProcessId,
    uint SessionId,
    bool IsLocalSystem,
    string? ExecutablePath);

internal sealed record SunshineReconciliationInput(
    bool IsSystemService,
    bool ExternalSunshineServiceRegistered,
    bool ExternalSunshineServiceRunning,
    uint ActiveConsoleSessionId,
    IReadOnlyList<SunshineProcessSnapshot> RunningProcesses);

internal enum SunshineReconciliationAction
{
    KeepRunning,
    WaitForActiveConsoleSession,
    StartExternalService,
    StartAsSystem,
    ReplaceNonSystemProcess,
    ReplaceStaleSessionProcess,
    StartInCurrentUserContext,
}

internal sealed record SunshineReconciliationDecision(
    SunshineReconciliationAction Action,
    bool ShouldStopExisting,
    bool ShouldStart,
    bool CountTowardCrashBackoff,
    string Reason);

internal sealed record SunshineRuntimeTelemetry(
    bool RunningAsSystem,
    int? SessionId);

internal enum HostPrivilegeBannerMode
{
    None,
    Ready,
    WarningStandardUser,
    WarningDaemonNonSystemProcess,
}

internal sealed record HostPrivilegeBannerDecision(
    bool HasSystemPrivilege,
    bool HostActive,
    HostPrivilegeBannerMode BannerMode);

internal static class SunshinePrivilegePolicy
{
    public const uint NoActiveConsoleSession = 0xFFFFFFFF;

    public static bool IsInteractiveConsoleSession(uint sessionId) =>
        sessionId != NoActiveConsoleSession && sessionId != 0;

    public static SunshineReconciliationDecision Evaluate(SunshineReconciliationInput input)
    {
        ArgumentNullException.ThrowIfNull(input);
        var processes = input.RunningProcesses ?? [];

        // If an external Sunshine Windows service is registered, defer lifecycle to it.
        if (input.ExternalSunshineServiceRegistered)
        {
            if (input.ExternalSunshineServiceRunning || processes.Any(p => p.IsLocalSystem))
            {
                return new SunshineReconciliationDecision(
                    Action: SunshineReconciliationAction.KeepRunning,
                    ShouldStopExisting: false,
                    ShouldStart: false,
                    CountTowardCrashBackoff: false,
                    Reason: "External Sunshine Windows service is already running.");
            }

            return new SunshineReconciliationDecision(
                Action: SunshineReconciliationAction.StartExternalService,
                ShouldStopExisting: false,
                ShouldStart: true,
                CountTowardCrashBackoff: true,
                Reason: "External Sunshine Windows service is registered and stopped.");
        }

        // Non-service mode: launch or keep running in the current user context.
        if (!input.IsSystemService)
        {
            if (processes.Count > 0)
            {
                return new SunshineReconciliationDecision(
                    Action: SunshineReconciliationAction.KeepRunning,
                    ShouldStopExisting: false,
                    ShouldStart: false,
                    CountTowardCrashBackoff: false,
                    Reason: "Sunshine is already running in user mode.");
            }

            return new SunshineReconciliationDecision(
                Action: SunshineReconciliationAction.StartInCurrentUserContext,
                ShouldStopExisting: false,
                ShouldStart: true,
                CountTowardCrashBackoff: true,
                Reason: "Sunshine is not running in user mode.");
        }

        // System service mode: never launch Sunshine in Session 0 or when no physical console session exists.
        if (!IsInteractiveConsoleSession(input.ActiveConsoleSessionId))
        {
            return new SunshineReconciliationDecision(
                Action: SunshineReconciliationAction.WaitForActiveConsoleSession,
                ShouldStopExisting: false,
                ShouldStart: false,
                CountTowardCrashBackoff: false,
                Reason: "No active interactive console session is attached.");
        }

        if (processes.Count == 0)
        {
            return new SunshineReconciliationDecision(
                Action: SunshineReconciliationAction.StartAsSystem,
                ShouldStopExisting: false,
                ShouldStart: true,
                CountTowardCrashBackoff: true,
                Reason: $"No Sunshine process running; start as LocalSystem in console session {input.ActiveConsoleSessionId}.");
        }

        var hasNonSystem = processes.Any(p => !p.IsLocalSystem);
        if (hasNonSystem)
        {
            return new SunshineReconciliationDecision(
                Action: SunshineReconciliationAction.ReplaceNonSystemProcess,
                ShouldStopExisting: true,
                ShouldStart: true,
                CountTowardCrashBackoff: false,
                Reason: $"Detected non-SYSTEM Sunshine process; replace with LocalSystem in console session {input.ActiveConsoleSessionId}.");
        }

        var hasHealthySystemInActiveSession = processes.Any(p => p.IsLocalSystem && p.SessionId == input.ActiveConsoleSessionId);
        var hasStaleSessionProcess = processes.Any(p => p.SessionId != input.ActiveConsoleSessionId);
        if (hasHealthySystemInActiveSession && !hasStaleSessionProcess)
        {
            return new SunshineReconciliationDecision(
                Action: SunshineReconciliationAction.KeepRunning,
                ShouldStopExisting: false,
                ShouldStart: false,
                CountTowardCrashBackoff: false,
                Reason: $"Sunshine is already running as LocalSystem in active console session {input.ActiveConsoleSessionId}.");
        }

        return new SunshineReconciliationDecision(
            Action: SunshineReconciliationAction.ReplaceStaleSessionProcess,
            ShouldStopExisting: true,
            ShouldStart: true,
            CountTowardCrashBackoff: false,
            Reason: $"Sunshine is running in a stale session; relaunch as LocalSystem in active console session {input.ActiveConsoleSessionId}.");
    }

    public static TimeSpan ComputeRestartBackoff(int consecutiveRestarts)
    {
        if (consecutiveRestarts <= 0)
            return TimeSpan.Zero;

        var seconds = Math.Min(300, 30 * (1 << Math.Min(consecutiveRestarts, 3)));
        return TimeSpan.FromSeconds(seconds);
    }

    public static bool ShouldDelayRestart(
        SunshineReconciliationDecision decision,
        int consecutiveRestarts,
        DateTimeOffset lastStartUtc,
        DateTimeOffset nowUtc,
        bool forceReprovision = false)
    {
        ArgumentNullException.ThrowIfNull(decision);

        if (forceReprovision || !decision.ShouldStart || !decision.CountTowardCrashBackoff)
            return false;

        if (consecutiveRestarts <= 0 || lastStartUtc == DateTimeOffset.MinValue)
            return false;

        return nowUtc - lastStartUtc < ComputeRestartBackoff(consecutiveRestarts);
    }

    public static SunshineRuntimeTelemetry SummarizeTelemetry(
        IReadOnlyList<SunshineProcessSnapshot> runningProcesses,
        uint activeConsoleSessionId,
        bool externalSunshineServiceRunning = false)
    {
        var processes = runningProcesses ?? [];

        if (IsInteractiveConsoleSession(activeConsoleSessionId))
        {
            var activeSystem = processes.FirstOrDefault(p => p.IsLocalSystem && p.SessionId == activeConsoleSessionId);
            if (activeSystem is not null)
                return new SunshineRuntimeTelemetry(true, checked((int)activeSystem.SessionId));
        }

        var anySystem = processes.FirstOrDefault(p => p.IsLocalSystem);
        if (anySystem is not null)
            return new SunshineRuntimeTelemetry(true, checked((int)anySystem.SessionId));

        if (externalSunshineServiceRunning)
        {
            int? sessionId = IsInteractiveConsoleSession(activeConsoleSessionId)
                ? checked((int)activeConsoleSessionId)
                : null;
            return new SunshineRuntimeTelemetry(true, sessionId);
        }

        var firstNonSystem = processes.FirstOrDefault();
        if (firstNonSystem is not null)
            return new SunshineRuntimeTelemetry(false, checked((int)firstNonSystem.SessionId));

        return new SunshineRuntimeTelemetry(false, null);
    }

    public static HostPrivilegeBannerDecision EvaluateHostPrivilegeBanner(
        bool hostModeEnabled,
        bool sunshineRunning,
        bool sunshineServiceRegistered,
        bool daemonServiceRunning,
        bool? sunshineRunningAsSystem = null)
    {
        var hasSystemPrivilege = sunshineRunning
            ? (sunshineRunningAsSystem ?? (daemonServiceRunning || sunshineServiceRegistered))
            : daemonServiceRunning;
        var hostActive = hostModeEnabled || sunshineRunning;

        HostPrivilegeBannerMode bannerMode;
        if (hostActive && !hasSystemPrivilege)
        {
            bannerMode = daemonServiceRunning && sunshineRunning && sunshineRunningAsSystem == false
                ? HostPrivilegeBannerMode.WarningDaemonNonSystemProcess
                : HostPrivilegeBannerMode.WarningStandardUser;
        }
        else if (hasSystemPrivilege)
        {
            bannerMode = HostPrivilegeBannerMode.Ready;
        }
        else
        {
            bannerMode = HostPrivilegeBannerMode.None;
        }

        return new HostPrivilegeBannerDecision(hasSystemPrivilege, hostActive, bannerMode);
    }
}
