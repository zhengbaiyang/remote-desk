import Foundation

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

    public init(
        isBeingControlled: Bool,
        isControllingOther: Bool,
        controlledByDeviceKey: String? = nil,
        controlledByName: String? = nil,
        activeSessionId: String? = nil
    ) {
        self.isBeingControlled = isBeingControlled
        self.isControllingOther = isControllingOther
        self.controlledByDeviceKey = controlledByDeviceKey
        self.controlledByName = controlledByName
        self.activeSessionId = activeSessionId
    }
}

public final class PeerSessionLeaseTracker: @unchecked Sendable {
    public static let defaultLeaseTtlSeconds: Int64 = 45

    private struct ActiveIncomingLease {
        let sessionId: String
        let controllerDeviceKey: String
        let controllerName: String
        let lastHeartbeatUtc: Int64
    }

    private let lock = NSLock()
    private let leaseTtlSeconds: Int64
    private var isControllingOther = false
    private var activeIncoming: ActiveIncomingLease?

    public init(leaseTtlSeconds: Int64 = PeerSessionLeaseTracker.defaultLeaseTtlSeconds) {
        self.leaseTtlSeconds = leaseTtlSeconds > 0 ? leaseTtlSeconds : Self.defaultLeaseTtlSeconds
    }

    public func setControllingOther(_ isControlling: Bool) {
        lock.lock()
        defer { lock.unlock() }
        self.isControllingOther = isControlling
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

        if isControllingOther {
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
        return PeerSessionClaimDecision(ok: true, errorCode: nil, message: "已锁定远控会话。")
    }

    public func release(sessionId: String?) {
        guard let sessionId, !sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let active = activeIncoming, active.sessionId == sessionId {
            activeIncoming = nil
        }
    }

    public func getSnapshot(nowUtc: Int64? = nil) -> PeerSessionSnapshot {
        let now = nowUtc ?? Int64(Date().timeIntervalSince1970)
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked(nowUtc: now)
        return PeerSessionSnapshot(
            isBeingControlled: activeIncoming != nil,
            isControllingOther: isControllingOther,
            controlledByDeviceKey: activeIncoming?.controllerDeviceKey,
            controlledByName: activeIncoming?.controllerName,
            activeSessionId: activeIncoming?.sessionId
        )
    }

    private func pruneExpiredLocked(nowUtc: Int64) {
        if let active = activeIncoming, nowUtc - active.lastHeartbeatUtc > leaseTtlSeconds {
            activeIncoming = nil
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
