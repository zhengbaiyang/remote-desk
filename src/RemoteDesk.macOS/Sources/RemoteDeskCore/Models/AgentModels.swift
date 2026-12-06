import Foundation
import Darwin

public enum AgentIpcConstants {
    public static let serviceLabel = "com.remotedesk.agent"
    public static let userAgentLabel = "com.remotedesk.useragent"
    public static let serviceName = "RemoteDeskAgent"
    public static let serviceDisplayName = "RemoteDesk 后台守护服务"
    public static let serviceDescription = "自动维护 EasyTier 虚拟网卡与 Sunshine 高刷被控端，支持锁屏与无人值守远控。"
    public static let defaultAgentPort = 47999
    public static let errorSunshineReprovisionedRetry = "SUNSHINE_REPROVISIONED_RETRY"
    public static let agentVersion = "2.2.1"

    public static func getUserApplicationSupportDirectory() -> URL {
        #if os(macOS)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #endif
        return base.appendingPathComponent("RemoteDesk", isDirectory: true)
    }

    public static func getSystemApplicationSupportDirectory() -> URL {
        URL(fileURLWithPath: "/Library/Application Support/RemoteDesk", isDirectory: true)
    }

    public static func isRoot() -> Bool {
        geteuid() == 0
    }

    public static func getDataDirectory(isSystemService: Bool = isRoot()) -> URL {
        isSystemService ? getSystemApplicationSupportDirectory() : getUserApplicationSupportDirectory()
    }

    public static func getAgentConfigPath(isSystemService: Bool = isRoot()) -> URL {
        getDataDirectory(isSystemService: isSystemService).appendingPathComponent("agent-config.json")
    }

    public static func getAgentLogPath(isSystemService: Bool = isRoot()) -> URL {
        getDataDirectory(isSystemService: isSystemService)
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("agent.log")
    }

    public static func getAgentSocketPath(isSystemService: Bool) -> String {
        if isSystemService {
            return "/var/run/remotedesk/agent.sock"
        }
        return "/tmp/remotedesk-\(geteuid())/agent.sock"
    }

    public static func getSessionBridgeSocketPath() -> String {
        "/tmp/remotedesk-\(geteuid())/session-bridge.sock"
    }

    public static func getDefaultDownloadsReceiveDirectory() -> URL {
        #if os(macOS)
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        #else
        let downloads = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        #endif
        return downloads.appendingPathComponent("RemoteDesk", isDirectory: true)
    }

    public static func getOsVersionDisplay() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif
        #if os(iOS)
        return "iOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (\(arch))"
        #else
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (\(arch))"
        #endif
    }
}

public struct AgentConfigDocument: Codable, Equatable, Sendable {
    public var easyTierExecutablePath: String?
    public var sunshineExecutablePath: String?
    public var easyTier: EasyTierConfig?
    public var hostModeEnabled: Bool
    public var deviceKey: String?
    public var deviceName: String?
    public var accountId: String?
    public var protectedAgentAuthKey: String?
    public var agentPort: Int
    public var securityPinRequired: Bool
    public var securityPinSalt: String?
    public var securityPinHash: String?
    public var sunshineAdminUser: String?
    public var protectedSunshineAdminPassword: String?
    public var syncServerUrl: String?
    public var syncServerCertThumbprint: String?
    public var protectedSyncSessionToken: String?

    public init(
        easyTierExecutablePath: String? = nil,
        sunshineExecutablePath: String? = nil,
        easyTier: EasyTierConfig? = nil,
        hostModeEnabled: Bool = false,
        deviceKey: String? = nil,
        deviceName: String? = nil,
        accountId: String? = nil,
        protectedAgentAuthKey: String? = nil,
        agentPort: Int = AgentIpcConstants.defaultAgentPort,
        securityPinRequired: Bool = false,
        securityPinSalt: String? = nil,
        securityPinHash: String? = nil,
        sunshineAdminUser: String? = nil,
        protectedSunshineAdminPassword: String? = nil,
        syncServerUrl: String? = nil,
        syncServerCertThumbprint: String? = nil,
        protectedSyncSessionToken: String? = nil
    ) {
        self.easyTierExecutablePath = easyTierExecutablePath
        self.sunshineExecutablePath = sunshineExecutablePath
        self.easyTier = easyTier
        self.hostModeEnabled = hostModeEnabled
        self.deviceKey = deviceKey
        self.deviceName = deviceName
        self.accountId = accountId
        self.protectedAgentAuthKey = protectedAgentAuthKey
        self.agentPort = agentPort
        self.securityPinRequired = securityPinRequired
        self.securityPinSalt = securityPinSalt
        self.securityPinHash = securityPinHash
        self.sunshineAdminUser = sunshineAdminUser
        self.protectedSunshineAdminPassword = protectedSunshineAdminPassword
        self.syncServerUrl = syncServerUrl
        self.syncServerCertThumbprint = syncServerCertThumbprint
        self.protectedSyncSessionToken = protectedSyncSessionToken
    }
}

public struct AgentRuntimeStatus: Codable, Equatable, Sendable {
    public var serviceRunning: Bool
    public var isSystemService: Bool
    public var easyTierRunning: Bool
    public var easyTierVirtualIpv4: String?
    public var easyTierPeers: [EasyTierPeerInfo]
    public var easyTierDetail: String?
    public var sunshineRunning: Bool
    public var sunshineManagedReady: Bool
    public var agentPort: Int
    public var hostModeEnabled: Bool
    public var securityPinRequired: Bool
    public var lastCheckinUtc: Int64?
    public var lastError: String?

    public init(
        serviceRunning: Bool,
        isSystemService: Bool,
        easyTierRunning: Bool,
        easyTierVirtualIpv4: String? = nil,
        easyTierPeers: [EasyTierPeerInfo] = [],
        easyTierDetail: String? = nil,
        sunshineRunning: Bool,
        sunshineManagedReady: Bool,
        agentPort: Int = AgentIpcConstants.defaultAgentPort,
        hostModeEnabled: Bool,
        securityPinRequired: Bool,
        lastCheckinUtc: Int64? = nil,
        lastError: String? = nil
    ) {
        self.serviceRunning = serviceRunning
        self.isSystemService = isSystemService
        self.easyTierRunning = easyTierRunning
        self.easyTierVirtualIpv4 = easyTierVirtualIpv4
        self.easyTierPeers = easyTierPeers
        self.easyTierDetail = easyTierDetail
        self.sunshineRunning = sunshineRunning
        self.sunshineManagedReady = sunshineManagedReady
        self.agentPort = agentPort
        self.hostModeEnabled = hostModeEnabled
        self.securityPinRequired = securityPinRequired
        self.lastCheckinUtc = lastCheckinUtc
        self.lastError = lastError
    }
}

public struct AgentIpcRequest: Codable, Equatable, Sendable {
    public var command: String
    public var payloadJson: String?

    public init(command: String, payloadJson: String? = nil) {
        self.command = command
        self.payloadJson = payloadJson
    }
}

public struct AgentIpcResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var payloadJson: String?
    public var error: String?

    public init(ok: Bool, payloadJson: String? = nil, error: String? = nil) {
        self.ok = ok
        self.payloadJson = payloadJson
        self.error = error
    }
}

public struct AgentApplyConfigPayload: Codable, Equatable, Sendable {
    public var easyTierExecutablePath: String?
    public var sunshineExecutablePath: String?
    public var easyTier: EasyTierConfig?
    public var hostModeEnabled: Bool
    public var deviceKey: String?
    public var deviceName: String?
    public var accountId: String?
    public var agentAuthKey: String?
    public var agentPort: Int
    public var securityPinRequired: Bool
    public var securityPinSalt: String?
    public var securityPinHash: String?
    public var syncServerUrl: String?
    public var syncServerCertThumbprint: String?
    public var syncSessionToken: String?

    public init(
        easyTierExecutablePath: String? = nil,
        sunshineExecutablePath: String? = nil,
        easyTier: EasyTierConfig? = nil,
        hostModeEnabled: Bool = false,
        deviceKey: String? = nil,
        deviceName: String? = nil,
        accountId: String? = nil,
        agentAuthKey: String? = nil,
        agentPort: Int = AgentIpcConstants.defaultAgentPort,
        securityPinRequired: Bool = false,
        securityPinSalt: String? = nil,
        securityPinHash: String? = nil,
        syncServerUrl: String? = nil,
        syncServerCertThumbprint: String? = nil,
        syncSessionToken: String? = nil
    ) {
        self.easyTierExecutablePath = easyTierExecutablePath
        self.sunshineExecutablePath = sunshineExecutablePath
        self.easyTier = easyTier
        self.hostModeEnabled = hostModeEnabled
        self.deviceKey = deviceKey
        self.deviceName = deviceName
        self.accountId = accountId
        self.agentAuthKey = agentAuthKey
        self.agentPort = agentPort
        self.securityPinRequired = securityPinRequired
        self.securityPinSalt = securityPinSalt
        self.securityPinHash = securityPinHash
        self.syncServerUrl = syncServerUrl
        self.syncServerCertThumbprint = syncServerCertThumbprint
        self.syncSessionToken = syncSessionToken
    }
}

public struct AgentSetSecurityPinPayload: Codable, Equatable, Sendable {
    public var required: Bool
    public var newPin: String?

    public init(required: Bool, newPin: String? = nil) {
        self.required = required
        self.newPin = newPin
    }
}

public struct AgentSubmitLocalPinPayload: Codable, Equatable, Sendable {
    public var pin: String
    public var clientName: String

    public init(pin: String, clientName: String) {
        self.pin = pin
        self.clientName = clientName
    }
}

public struct AgentSetControllingStatePayload: Codable, Equatable, Sendable {
    public var isControlling: Bool
    public var ownerPid: Int32?
    public var leaseTtlSeconds: Int64?
    public var sessionId: String?

    public init(
        isControlling: Bool,
        ownerPid: Int32? = nil,
        leaseTtlSeconds: Int64? = nil,
        sessionId: String? = nil
    ) {
        self.isControlling = isControlling
        self.ownerPid = ownerPid
        self.leaseTtlSeconds = leaseTtlSeconds
        self.sessionId = sessionId
    }
}

public struct AgentPeerInfoDto: Codable, Equatable, Sendable {
    public var deviceKey: String
    public var hostname: String
    public var sunshineReady: Bool
    public var sunshinePort: Int
    public var securityPinRequired: Bool
    public var agentVersion: String?
    public var isBeingControlled: Bool
    public var isControllingOther: Bool
    public var controlledByName: String?

    public init(
        deviceKey: String,
        hostname: String,
        sunshineReady: Bool,
        sunshinePort: Int,
        securityPinRequired: Bool,
        agentVersion: String? = nil,
        isBeingControlled: Bool = false,
        isControllingOther: Bool = false,
        controlledByName: String? = nil
    ) {
        self.deviceKey = deviceKey
        self.hostname = hostname
        self.sunshineReady = sunshineReady
        self.sunshinePort = sunshinePort
        self.securityPinRequired = securityPinRequired
        self.agentVersion = agentVersion
        self.isBeingControlled = isBeingControlled
        self.isControllingOther = isControllingOther
        self.controlledByName = controlledByName
    }

    enum CodingKeys: String, CodingKey {
        case deviceKey, hostname, sunshineReady, sunshinePort, securityPinRequired
        case agentVersion, isBeingControlled, isControllingOther, controlledByName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.deviceKey = try c.decode(String.self, forKey: .deviceKey)
        self.hostname = try c.decode(String.self, forKey: .hostname)
        self.sunshineReady = try c.decode(Bool.self, forKey: .sunshineReady)
        self.sunshinePort = try c.decode(Int.self, forKey: .sunshinePort)
        self.securityPinRequired = try c.decode(Bool.self, forKey: .securityPinRequired)
        self.agentVersion = try c.decodeIfPresent(String.self, forKey: .agentVersion)
        self.isBeingControlled = try c.decodeIfPresent(Bool.self, forKey: .isBeingControlled) ?? false
        self.isControllingOther = try c.decodeIfPresent(Bool.self, forKey: .isControllingOther) ?? false
        self.controlledByName = try c.decodeIfPresent(String.self, forKey: .controlledByName)
    }
}

public struct AgentSessionClaimRequestDto: Codable, Equatable, Sendable {
    public var sessionId: String
    public var controllerDeviceKey: String
    public var controllerName: String

    public init(sessionId: String, controllerDeviceKey: String, controllerName: String) {
        self.sessionId = sessionId
        self.controllerDeviceKey = controllerDeviceKey
        self.controllerName = controllerName
    }
}

public struct AgentSessionClaimResponseDto: Codable, Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public var message: String?
    public var unsupported: Bool

    public init(ok: Bool, error: String? = nil, message: String? = nil, unsupported: Bool = false) {
        self.ok = ok
        self.error = error
        self.message = message
        self.unsupported = unsupported
    }

    enum CodingKeys: String, CodingKey {
        case ok, error, message, unsupported
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decode(Bool.self, forKey: .ok)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
        self.message = try c.decodeIfPresent(String.self, forKey: .message)
        self.unsupported = try c.decodeIfPresent(Bool.self, forKey: .unsupported) ?? false
    }
}

public struct AgentSessionReleaseRequestDto: Codable, Equatable, Sendable {
    public var sessionId: String

    public init(sessionId: String) {
        self.sessionId = sessionId
    }
}

public struct AgentPairRequestDto: Codable, Equatable, Sendable {
    public var pin: String
    public var clientName: String
    public var securityPin: String?

    public init(pin: String, clientName: String, securityPin: String? = nil) {
        self.pin = pin
        self.clientName = clientName
        self.securityPin = securityPin
    }
}

public struct AgentPairResponseDto: Codable, Equatable, Sendable {
    public var ok: Bool
    public var error: String?
    public var message: String?

    public init(ok: Bool, error: String? = nil, message: String? = nil) {
        self.ok = ok
        self.error = error
        self.message = message
    }
}

public struct AgentSunshineCredsDto: Codable, Equatable, Sendable {
    public var username: String
    public var password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }
}

public struct AgentClipboardDto: Codable, Equatable, Sendable {
    public var sequence: Int64
    public var kind: String
    public var text: String?
    public var imageBase64: String?
    public var sha256: String?

    public init(sequence: Int64, kind: String, text: String? = nil, imageBase64: String? = nil, sha256: String? = nil) {
        self.sequence = sequence
        self.kind = kind
        self.text = text
        self.imageBase64 = imageBase64
        self.sha256 = sha256
    }
}

public struct AgentClipboardSetRequestDto: Codable, Equatable, Sendable {
    public var kind: String
    public var text: String?
    public var imageBase64: String?

    public init(kind: String, text: String? = nil, imageBase64: String? = nil) {
        self.kind = kind
        self.text = text
        self.imageBase64 = imageBase64
    }
}

public struct AgentClipboardSetResponseDto: Codable, Equatable, Sendable {
    public var ok: Bool
    public var sha256: String?
    public var error: String?
    public var message: String?

    public init(ok: Bool, sha256: String? = nil, error: String? = nil, message: String? = nil) {
        self.ok = ok
        self.sha256 = sha256
        self.error = error
        self.message = message
    }
}

public struct AgentFileUploadResultDto: Codable, Equatable, Sendable {
    public var ok: Bool
    public var fileName: String?
    public var savedPath: String?
    public var sizeBytes: Int64
    public var sha256: String?
    public var error: String?
    public var message: String?

    public init(
        ok: Bool,
        fileName: String? = nil,
        savedPath: String? = nil,
        sizeBytes: Int64 = 0,
        sha256: String? = nil,
        error: String? = nil,
        message: String? = nil
    ) {
        self.ok = ok
        self.fileName = fileName
        self.savedPath = savedPath
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.error = error
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case ok, fileName, savedPath, sizeBytes, sha256, error, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decode(Bool.self, forKey: .ok)
        self.fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        self.savedPath = try c.decodeIfPresent(String.self, forKey: .savedPath)
        self.sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        self.sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
        self.message = try c.decodeIfPresent(String.self, forKey: .message)
    }
}

public struct DisplayModeInfo: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var refreshRate: Int

    public init(width: Int, height: Int, refreshRate: Int) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
    }
}

public struct AgentDisplayStateDto: Codable, Equatable, Sendable {
    public var current: DisplayModeInfo
    public var supported: [DisplayModeInfo]
    public var overrideActive: Bool
    public var original: DisplayModeInfo?

    public init(
        current: DisplayModeInfo,
        supported: [DisplayModeInfo],
        overrideActive: Bool,
        original: DisplayModeInfo? = nil
    ) {
        self.current = current
        self.supported = supported
        self.overrideActive = overrideActive
        self.original = original
    }
}

public struct AgentDisplayApplyRequestDto: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var refreshRate: Int
    public var sessionId: String?

    public init(width: Int, height: Int, refreshRate: Int, sessionId: String? = nil) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.sessionId = sessionId
    }
}

public struct AgentDisplayApplyResultDto: Codable, Equatable, Sendable {
    public var ok: Bool
    public var changed: Bool
    public var applied: DisplayModeInfo?
    public var original: DisplayModeInfo?
    public var error: String?
    public var message: String?

    public init(
        ok: Bool,
        changed: Bool,
        applied: DisplayModeInfo? = nil,
        original: DisplayModeInfo? = nil,
        error: String? = nil,
        message: String? = nil
    ) {
        self.ok = ok
        self.changed = changed
        self.applied = applied
        self.original = original
        self.error = error
        self.message = message
    }
}

public struct AgentPrivacyRequestDto: Codable, Equatable, Sendable {
    public var enabled: Bool

    public init(enabled: Bool) {
        self.enabled = enabled
    }
}

public struct AgentPrivacyResultDto: Codable, Equatable, Sendable {
    public var ok: Bool
    public var enabled: Bool
    public var error: String?
    public var message: String?

    public init(ok: Bool, enabled: Bool, error: String? = nil, message: String? = nil) {
        self.ok = ok
        self.enabled = enabled
        self.error = error
        self.message = message
    }
}

public struct AgentPowerRequestDto: Codable, Equatable, Sendable {
    public var action: String

    public init(action: String) {
        self.action = action
    }
}

public struct AgentPowerResultDto: Codable, Equatable, Sendable {
    public var ok: Bool
    public var action: String
    public var error: String?
    public var message: String?

    public init(ok: Bool, action: String, error: String? = nil, message: String? = nil) {
        self.ok = ok
        self.action = action
        self.error = error
        self.message = message
    }
}
