import Foundation
import Darwin

public enum DeviceRemoteControlStatus: String, Codable, Equatable, Sendable {
    case idle
    case beingControlled
    case controlling
}

public struct PeerSessionClaimDecision: Equatable, Sendable {
    public let ok: Bool
    public let errorCode: String?
    public let message: String

    public init(ok: Bool, errorCode: String?, message: String) {
        self.ok = ok
        self.errorCode = errorCode
        self.message = message
    }
}

public struct PeerSessionSnapshot: Equatable, Sendable {
    public let isBeingControlled: Bool
    public let isControllingOther: Bool
    public let controlledByDeviceKey: String?
    public let controlledByName: String?
    public let activeSessionId: String?
    public let controllingOwnerPid: Int32?
    public let controllingSessionId: String?

    public init(
        isBeingControlled: Bool,
        isControllingOther: Bool,
        controlledByDeviceKey: String? = nil,
        controlledByName: String? = nil,
        activeSessionId: String? = nil,
        controllingOwnerPid: Int32? = nil,
        controllingSessionId: String? = nil
    ) {
        self.isBeingControlled = isBeingControlled
        self.isControllingOther = isControllingOther
        self.controlledByDeviceKey = controlledByDeviceKey
        self.controlledByName = controlledByName
        self.activeSessionId = activeSessionId
        self.controllingOwnerPid = controllingOwnerPid
        self.controllingSessionId = controllingSessionId
    }
}

public final class PeerSessionLeaseTracker: @unchecked Sendable {
    public static let defaultLeaseTtlSeconds: Int64 = 45
    public static let minLeaseTtlSeconds: Int64 = 10
    public static let maxLeaseTtlSeconds: Int64 = 300

    private struct ActiveIncomingLease {
        let sessionId: String
        let controllerDeviceKey: String
        let controllerName: String
        let lastHeartbeatUtc: Int64
    }

    private struct ControllingLease {
        let ownerPid: Int32?
        let sessionId: String?
        let lastHeartbeatUtc: Int64
        let leaseTtlSeconds: Int64
    }

    private let lock = NSLock()
    private let leaseTtlSeconds: Int64
    private let isProcessAlive: @Sendable (Int32) -> Bool
    private var controllingLease: ControllingLease?
    private var activeIncoming: ActiveIncomingLease?
    private var pendingExpiredIncomingSessionId: String?

    public init(
        leaseTtlSeconds: Int64 = PeerSessionLeaseTracker.defaultLeaseTtlSeconds,
        isProcessAlive: (@Sendable (Int32) -> Bool)? = nil
    ) {
        self.leaseTtlSeconds = leaseTtlSeconds > 0 ? leaseTtlSeconds : Self.defaultLeaseTtlSeconds
        self.isProcessAlive = isProcessAlive ?? Self.defaultIsProcessAlive
    }

    public static func defaultIsProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if Darwin.kill(pid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }

    public func setControllingOther(
        _ isControlling: Bool,
        ownerPid: Int32? = nil,
        leaseTtlSeconds: Int64? = nil,
        sessionId: String? = nil,
        nowUtc: Int64? = nil
    ) {
        let now = nowUtc ?? Int64(Date().timeIntervalSince1970)
        let rawTtl = leaseTtlSeconds ?? self.leaseTtlSeconds
        let clampedTtl = min(max(rawTtl, Self.minLeaseTtlSeconds), Self.maxLeaseTtlSeconds)
        let cleanSid = sessionId?.trimmingCharacters(in: .whitespacesAndNewlines)

        lock.lock()
        defer { lock.unlock() }
        if isControlling {
            controllingLease = ControllingLease(
                ownerPid: (ownerPid ?? 0) > 0 ? ownerPid : nil,
                sessionId: (cleanSid?.isEmpty == false) ? cleanSid : nil,
                lastHeartbeatUtc: now,
                leaseTtlSeconds: clampedTtl
            )
        } else {
            controllingLease = nil
        }
    }

    public func tryClaim(
        sessionId: String,
        controllerDeviceKey: String,
        controllerName: String,
        nowUtc: Int64? = nil
    ) -> PeerSessionClaimDecision {
        let trimmedSession = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSession.isEmpty else {
            return PeerSessionClaimDecision(ok: false, errorCode: "INVALID_SESSION", message: "远控会话标识无效。")
        }

        let now = nowUtc ?? Int64(Date().timeIntervalSince1970)
        let cleanName = controllerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = cleanName.isEmpty
            ? (controllerDeviceKey.isEmpty ? "其他设备" : controllerDeviceKey)
            : cleanName

        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(nowUtc: now)

        if controllingLease != nil {
            return PeerSessionClaimDecision(
                ok: false,
                errorCode: "HOST_IS_CONTROLLING",
                message: "目标设备当前正在远控其他设备，暂不可被远控。"
            )
        }

        if let active = activeIncoming, active.sessionId != trimmedSession {
            return PeerSessionClaimDecision(
                ok: false,
                errorCode: "HOST_BEING_CONTROLLED",
                message: "目标设备当前正被「\(active.controllerName)」远控，暂不可连接。"
            )
        }

        activeIncoming = ActiveIncomingLease(
            sessionId: trimmedSession,
            controllerDeviceKey: controllerDeviceKey,
            controllerName: resolvedName,
            lastHeartbeatUtc: now
        )
        pendingExpiredIncomingSessionId = nil
        return PeerSessionClaimDecision(ok: true, errorCode: nil, message: "已锁定远控会话。")
    }

    @discardableResult
    public func release(sessionId: String?, nowUtc: Int64? = nil) -> Bool {
        _ = nowUtc
        guard let raw = sessionId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        if pendingExpiredIncomingSessionId == raw {
            pendingExpiredIncomingSessionId = nil
        }
        if let active = activeIncoming, active.sessionId == raw {
            activeIncoming = nil
            return true
        }
        return false
    }

    public func pruneExpiredIncoming(nowUtc: Int64? = nil) -> String? {
        let now = nowUtc ?? Int64(Date().timeIntervalSince1970)
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(nowUtc: now)
        let expired = pendingExpiredIncomingSessionId
        pendingExpiredIncomingSessionId = nil
        return expired
    }

    @discardableResult
    public func forceResetAll() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let hadIncoming = activeIncoming != nil
        activeIncoming = nil
        controllingLease = nil
        pendingExpiredIncomingSessionId = nil
        return hadIncoming
    }

    public func getSnapshot(nowUtc: Int64? = nil) -> PeerSessionSnapshot {
        let now = nowUtc ?? Int64(Date().timeIntervalSince1970)
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(nowUtc: now)
        return PeerSessionSnapshot(
            isBeingControlled: activeIncoming != nil,
            isControllingOther: controllingLease != nil,
            controlledByDeviceKey: activeIncoming?.controllerDeviceKey,
            controlledByName: activeIncoming?.controllerName,
            activeSessionId: activeIncoming?.sessionId,
            controllingOwnerPid: controllingLease?.ownerPid,
            controllingSessionId: controllingLease?.sessionId
        )
    }

    private func pruneExpiredLocked(nowUtc: Int64) {
        if let active = activeIncoming, nowUtc - active.lastHeartbeatUtc > leaseTtlSeconds {
            pendingExpiredIncomingSessionId = active.sessionId
            activeIncoming = nil
        }
        if let ctrl = controllingLease {
            let ttlExpired = nowUtc - ctrl.lastHeartbeatUtc > ctrl.leaseTtlSeconds
            let pidDead = ctrl.ownerPid.map { $0 > 0 && !isProcessAlive($0) } ?? false
            if ttlExpired || pidDead {
                controllingLease = nil
            }
        }
    }
}

public enum RemoteControlLockPolicy {
    public static func parseStatus(_ rawState: String?) -> DeviceRemoteControlStatus {
        guard let rawState else { return .idle }
        if rawState.caseInsensitiveCompare("controlled") == .orderedSame {
            return .beingControlled
        }
        if rawState.caseInsensitiveCompare("controlling") == .orderedSame {
            return .controlling
        }
        return .idle
    }

    public static func canInitiateConnection(
        targetStatus: DeviceRemoteControlStatus,
        isControlledByLocal: Bool
    ) -> (allowed: Bool, blockReason: String?) {
        if targetStatus == .beingControlled && !isControlledByLocal {
            return (false, "该设备当前正被其他设备远控，暂不可连接。")
        }
        if targetStatus == .controlling {
            return (false, "该设备当前正在远控其他设备，期间不可被远控。")
        }
        return (true, nil)
    }
}
