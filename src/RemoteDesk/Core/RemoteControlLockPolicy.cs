using System.ComponentModel;
using System.Diagnostics;

namespace RemoteDesk;

internal enum DeviceRemoteControlStatus
{
    Idle,
    BeingControlled,
    Controlling,
}

internal sealed record PeerSessionClaimDecision(
    bool Ok,
    string? ErrorCode,
    string Message);

internal sealed record PeerSessionSnapshot(
    bool IsBeingControlled,
    bool IsControllingOther,
    string? ControlledByDeviceKey,
    string? ControlledByName,
    string? ActiveSessionId,
    int? ControllingOwnerPid = null,
    string? ControllingSessionId = null);

internal sealed class PeerSessionLeaseTracker
{
    public const long DefaultLeaseTtlSeconds = 45;
    public const long MinLeaseTtlSeconds = 10;
    public const long MaxLeaseTtlSeconds = 300;

    private readonly object _sync = new();
    private readonly long _leaseTtlSeconds;
    private readonly Func<int, bool> _isProcessAlive;

    private ControllingLease? _controllingLease;
    private ActiveIncomingLease? _activeIncoming;
    private string? _pendingExpiredIncomingSessionId;

    public PeerSessionLeaseTracker(
        long leaseTtlSeconds = DefaultLeaseTtlSeconds,
        Func<int, bool>? isProcessAlive = null)
    {
        _leaseTtlSeconds = leaseTtlSeconds > 0 ? leaseTtlSeconds : DefaultLeaseTtlSeconds;
        _isProcessAlive = isProcessAlive ?? DefaultIsProcessAlive;
    }

    public void SetControllingOther(
        bool isControlling,
        int? ownerPid = null,
        long? leaseTtlSeconds = null,
        string? sessionId = null,
        long? nowUtc = null)
    {
        lock (_sync)
        {
            if (!isControlling)
            {
                _controllingLease = null;
                return;
            }

            var now = nowUtc ?? DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            var effectiveTtl = Math.Clamp(
                leaseTtlSeconds ?? DefaultLeaseTtlSeconds,
                MinLeaseTtlSeconds,
                MaxLeaseTtlSeconds);
            var effectivePid = ownerPid is > 0 ? ownerPid : null;
            var cleanSessionId = string.IsNullOrWhiteSpace(sessionId) ? null : sessionId.Trim();

            _controllingLease = new ControllingLease(
                effectivePid,
                cleanSessionId,
                now,
                effectiveTtl);
        }
    }

    public PeerSessionClaimDecision TryClaim(
        string sessionId,
        string controllerDeviceKey,
        string controllerName,
        long? nowUtc = null)
    {
        if (string.IsNullOrWhiteSpace(sessionId))
            return new PeerSessionClaimDecision(false, "INVALID_SESSION", "远控会话标识无效。");

        var now = nowUtc ?? DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var cleanName = string.IsNullOrWhiteSpace(controllerName) ? controllerDeviceKey : controllerName.Trim();

        lock (_sync)
        {
            PruneExpiredLocked(now);

            if (_controllingLease is not null)
                return new PeerSessionClaimDecision(false, "HOST_IS_CONTROLLING", "目标设备当前正在远控其他设备，暂不可被远控。");

            if (_activeIncoming is { } active && !string.Equals(active.SessionId, sessionId, StringComparison.Ordinal))
            {
                return new PeerSessionClaimDecision(
                    false,
                    "HOST_BEING_CONTROLLED",
                    $"目标设备当前正被「{active.ControllerName}」远控，暂不可连接。");
            }

            _activeIncoming = new ActiveIncomingLease(
                sessionId,
                controllerDeviceKey ?? "",
                string.IsNullOrWhiteSpace(cleanName) ? "其他设备" : cleanName,
                now);
            _pendingExpiredIncomingSessionId = null;

            return new PeerSessionClaimDecision(true, null, "已锁定远控会话。");
        }
    }

    public bool Release(string? sessionId, string? controllerDeviceId = null, long? nowUtc = null)
    {
        if (string.IsNullOrWhiteSpace(sessionId))
            return false;

        var cleanSessionId = sessionId.Trim();
        lock (_sync)
        {
            if (nowUtc is long explicitNow)
                PruneExpiredLocked(explicitNow);

            if (_activeIncoming is not { } active)
                return false;

            if (!string.Equals(active.SessionId, cleanSessionId, StringComparison.Ordinal))
                return false;

            if (!string.IsNullOrWhiteSpace(controllerDeviceId) &&
                !string.Equals(active.ControllerDeviceKey, controllerDeviceId.Trim(), StringComparison.Ordinal))
            {
                return false;
            }

            _activeIncoming = null;
            _pendingExpiredIncomingSessionId = null;
            return true;
        }
    }

    /// <summary>
    /// Prunes expired leases and returns the expired incoming SessionId exactly once
    /// so host watchdogs can trigger idempotent cleanup (privacy off, display restore, Sunshine cancel).
    /// </summary>
    public string? PruneExpiredIncoming(long? nowUtc = null)
    {
        var now = nowUtc ?? DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        lock (_sync)
        {
            PruneExpiredLocked(now);
            var expired = _pendingExpiredIncomingSessionId;
            _pendingExpiredIncomingSessionId = null;
            return expired;
        }
    }

    /// <summary>
    /// Immediately clears both active incoming and outgoing controlling leases.
    /// Returns true if an incoming session was active and cleared.
    /// </summary>
    public bool ForceResetAll()
    {
        lock (_sync)
        {
            var hadIncoming = _activeIncoming is not null;
            _activeIncoming = null;
            _controllingLease = null;
            _pendingExpiredIncomingSessionId = null;
            return hadIncoming;
        }
    }

    public PeerSessionSnapshot GetSnapshot(long? nowUtc = null)
    {
        var now = nowUtc ?? DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        lock (_sync)
        {
            PruneExpiredLocked(now);
            return new PeerSessionSnapshot(
                IsBeingControlled: _activeIncoming is not null,
                IsControllingOther: _controllingLease is not null,
                ControlledByDeviceKey: _activeIncoming?.ControllerDeviceKey,
                ControlledByName: _activeIncoming?.ControllerName,
                ActiveSessionId: _activeIncoming?.SessionId,
                ControllingOwnerPid: _controllingLease?.OwnerPid,
                ControllingSessionId: _controllingLease?.SessionId);
        }
    }

    private void PruneExpiredLocked(long nowUtc)
    {
        if (_activeIncoming is { } active && nowUtc - active.LastHeartbeatUtc > _leaseTtlSeconds)
        {
            _pendingExpiredIncomingSessionId = active.SessionId;
            _activeIncoming = null;
        }

        if (_controllingLease is { } controlling)
        {
            var expiredByTime = nowUtc - controlling.LastHeartbeatUtc > controlling.LeaseTtlSeconds;
            var expiredByDeadPid = controlling.OwnerPid is int pid && pid > 0 && !_isProcessAlive(pid);
            if (expiredByTime || expiredByDeadPid)
                _controllingLease = null;
        }
    }

    internal static bool DefaultIsProcessAlive(int pid) =>
        EvaluateProcessLiveness(pid, static id =>
        {
            using var process = Process.GetProcessById(id);
            return !process.HasExited;
        });

    internal static bool EvaluateProcessLiveness(int pid, Func<int, bool> probe)
    {
        if (pid <= 0)
            return false;

        try
        {
            return probe(pid);
        }
        catch (Win32Exception)
        {
            // Access denied inspecting another session/elevated process still confirms the PID exists.
            return true;
        }
        catch (UnauthorizedAccessException)
        {
            // Hardened Linux (/proc hidepid / AppArmor / cross-user) or Windows ACL denied access: assume alive.
            return true;
        }
        catch (ArgumentException)
        {
            return false;
        }
        catch (InvalidOperationException)
        {
            return false;
        }
    }

    private sealed record ActiveIncomingLease(
        string SessionId,
        string ControllerDeviceKey,
        string ControllerName,
        long LastHeartbeatUtc);

    private sealed record ControllingLease(
        int? OwnerPid,
        string? SessionId,
        long LastHeartbeatUtc,
        long LeaseTtlSeconds);
}

internal static class RemoteControlLockPolicy
{
    public static DeviceRemoteControlStatus ParseStatus(string? rawState)
    {
        if (string.Equals(rawState, "controlled", StringComparison.OrdinalIgnoreCase))
            return DeviceRemoteControlStatus.BeingControlled;
        if (string.Equals(rawState, "controlling", StringComparison.OrdinalIgnoreCase))
            return DeviceRemoteControlStatus.Controlling;
        return DeviceRemoteControlStatus.Idle;
    }

    public static bool CanInitiateConnection(
        DeviceRemoteControlStatus targetStatus,
        bool isControlledByLocal,
        out string? blockReason)
    {
        if (targetStatus == DeviceRemoteControlStatus.BeingControlled && !isControlledByLocal)
        {
            blockReason = "该设备当前正被其他设备远控，暂不可连接。";
            return false;
        }

        if (targetStatus == DeviceRemoteControlStatus.Controlling)
        {
            blockReason = "该设备当前正在远控其他设备，期间不可被远控。";
            return false;
        }

        blockReason = null;
        return true;
    }
}
