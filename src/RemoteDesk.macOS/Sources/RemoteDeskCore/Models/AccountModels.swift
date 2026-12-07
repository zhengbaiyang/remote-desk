import Foundation

public struct AccountMeshConfig: Codable, Equatable, Sendable {
    public var peerUrl: String
    public var fallbackWsUrl: String
    public var networkName: String
    public var networkSecret: String
    public var agentAuthKey: String
    public var subnetCidr: String

    public init(
        peerUrl: String,
        fallbackWsUrl: String,
        networkName: String,
        networkSecret: String,
        agentAuthKey: String,
        subnetCidr: String
    ) {
        self.peerUrl = peerUrl
        self.fallbackWsUrl = fallbackWsUrl
        self.networkName = networkName
        self.networkSecret = networkSecret
        self.agentAuthKey = agentAuthKey
        self.subnetCidr = subnetCidr
    }
}

public struct AccountUserInfo: Codable, Equatable, Sendable {
    public var id: String
    public var username: String
    public var createdAtUtc: Int64

    public init(id: String, username: String, createdAtUtc: Int64) {
        self.id = id
        self.username = username
        self.createdAtUtc = createdAtUtc
    }
}

public struct AccountSettings: Codable, Equatable, Sendable {
    public var serverUrl: String
    public var serverCertThumbprint: String?
    public var userId: String
    public var username: String
    public var protectedSessionToken: String
    public var meshConfig: AccountMeshConfig?
    public var assignedVirtualIpv4: String?
    public var autoSyncEnabled: Bool

    public init(
        serverUrl: String = "",
        serverCertThumbprint: String? = nil,
        userId: String = "",
        username: String = "",
        protectedSessionToken: String = "",
        meshConfig: AccountMeshConfig? = nil,
        assignedVirtualIpv4: String? = nil,
        autoSyncEnabled: Bool = true
    ) {
        self.serverUrl = serverUrl
        self.serverCertThumbprint = serverCertThumbprint
        self.userId = userId
        self.username = username
        self.protectedSessionToken = protectedSessionToken
        self.meshConfig = meshConfig
        self.assignedVirtualIpv4 = assignedVirtualIpv4
        self.autoSyncEnabled = autoSyncEnabled
    }

    enum CodingKeys: String, CodingKey {
        case serverUrl
        case serverCertThumbprint
        case userId
        case username
        case protectedSessionToken
        case meshConfig
        case assignedVirtualIpv4
        case autoSyncEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.serverUrl = try c.decodeIfPresent(String.self, forKey: .serverUrl) ?? ""
        self.serverCertThumbprint = try c.decodeIfPresent(String.self, forKey: .serverCertThumbprint)
        self.userId = try c.decodeIfPresent(String.self, forKey: .userId) ?? ""
        self.username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        self.protectedSessionToken = try c.decodeIfPresent(String.self, forKey: .protectedSessionToken) ?? ""
        self.meshConfig = try c.decodeIfPresent(AccountMeshConfig.self, forKey: .meshConfig)
        self.assignedVirtualIpv4 = try c.decodeIfPresent(String.self, forKey: .assignedVirtualIpv4)
        self.autoSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSyncEnabled) ?? true
    }
}

public struct SyncedDeviceInfo: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var deviceKey: String
    public var name: String
    public var hostname: String
    public var virtualIpv4: String
    public var lanIpv4: String?
    public var lanIpv6: String?
    public var sunshineReady: Bool
    public var sunshinePort: Int
    public var agentPort: Int
    public var securityPinRequired: Bool
    public var gpuEncoder: String?
    public var osVersion: String?
    public var controllable: Bool?
    public var deviceRole: String?
    public var lastSeenAtUtc: Int64
    public var isOnline: Bool
    public var remoteControlState: String?
    public var controlledByDeviceKey: String?
    public var controlledByDeviceName: String?
    public var controllingTargetDeviceKey: String?
    public var controllingTargetDeviceName: String?

    public var isControllableDevice: Bool {
        DeviceIdentityHelper.isControllableDevice(self)
    }

    public init(
        id: String,
        deviceKey: String,
        name: String,
        hostname: String,
        virtualIpv4: String,
        lanIpv4: String? = nil,
        lanIpv6: String? = nil,
        sunshineReady: Bool,
        sunshinePort: Int,
        agentPort: Int,
        securityPinRequired: Bool,
        gpuEncoder: String? = nil,
        osVersion: String? = nil,
        controllable: Bool? = nil,
        deviceRole: String? = nil,
        lastSeenAtUtc: Int64,
        isOnline: Bool,
        remoteControlState: String? = nil,
        controlledByDeviceKey: String? = nil,
        controlledByDeviceName: String? = nil,
        controllingTargetDeviceKey: String? = nil,
        controllingTargetDeviceName: String? = nil
    ) {
        self.id = id
        self.deviceKey = deviceKey
        self.name = name
        self.hostname = hostname
        self.virtualIpv4 = virtualIpv4
        self.lanIpv4 = lanIpv4
        self.lanIpv6 = lanIpv6
        self.sunshineReady = sunshineReady
        self.sunshinePort = sunshinePort
        self.agentPort = agentPort
        self.securityPinRequired = securityPinRequired
        self.gpuEncoder = gpuEncoder
        self.osVersion = osVersion
        self.controllable = controllable
        self.deviceRole = deviceRole
        self.lastSeenAtUtc = lastSeenAtUtc
        self.isOnline = isOnline
        self.remoteControlState = remoteControlState
        self.controlledByDeviceKey = controlledByDeviceKey
        self.controlledByDeviceName = controlledByDeviceName
        self.controllingTargetDeviceKey = controllingTargetDeviceKey
        self.controllingTargetDeviceName = controllingTargetDeviceName
    }

    enum CodingKeys: String, CodingKey {
        case id, deviceKey, name, hostname, virtualIpv4, lanIpv4, lanIpv6
        case sunshineReady, sunshinePort, agentPort, securityPinRequired
        case gpuEncoder, osVersion, controllable, deviceRole, lastSeenAtUtc, isOnline
        case remoteControlState, controlledByDeviceKey, controlledByDeviceName
        case controllingTargetDeviceKey, controllingTargetDeviceName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.deviceKey = try c.decode(String.self, forKey: .deviceKey)
        self.name = try c.decode(String.self, forKey: .name)
        self.hostname = try c.decodeIfPresent(String.self, forKey: .hostname) ?? self.name
        self.virtualIpv4 = try c.decodeIfPresent(String.self, forKey: .virtualIpv4) ?? ""
        self.lanIpv4 = try c.decodeIfPresent(String.self, forKey: .lanIpv4)
        self.lanIpv6 = try c.decodeIfPresent(String.self, forKey: .lanIpv6)
        self.sunshineReady = try c.decodeIfPresent(Bool.self, forKey: .sunshineReady) ?? false
        self.sunshinePort = try c.decodeIfPresent(Int.self, forKey: .sunshinePort) ?? 47989
        self.agentPort = try c.decodeIfPresent(Int.self, forKey: .agentPort) ?? 47999
        self.securityPinRequired = try c.decodeIfPresent(Bool.self, forKey: .securityPinRequired) ?? false
        self.gpuEncoder = try c.decodeIfPresent(String.self, forKey: .gpuEncoder)
        self.osVersion = try c.decodeIfPresent(String.self, forKey: .osVersion)
        self.controllable = try c.decodeIfPresent(Bool.self, forKey: .controllable)
        self.deviceRole = try c.decodeIfPresent(String.self, forKey: .deviceRole)
        self.lastSeenAtUtc = try c.decodeIfPresent(Int64.self, forKey: .lastSeenAtUtc) ?? 0
        self.isOnline = try c.decodeIfPresent(Bool.self, forKey: .isOnline) ?? false
        self.remoteControlState = try c.decodeIfPresent(String.self, forKey: .remoteControlState)
        self.controlledByDeviceKey = try c.decodeIfPresent(String.self, forKey: .controlledByDeviceKey)
        self.controlledByDeviceName = try c.decodeIfPresent(String.self, forKey: .controlledByDeviceName)
        self.controllingTargetDeviceKey = try c.decodeIfPresent(String.self, forKey: .controllingTargetDeviceKey)
        self.controllingTargetDeviceName = try c.decodeIfPresent(String.self, forKey: .controllingTargetDeviceName)
    }
}

public struct SyncHealthResponse: Codable, Equatable, Sendable {
    public var ok: Bool
    public var version: String
    public var registrationMode: String
    public var supportsControllerNodes: Bool?

    public init(ok: Bool, version: String, registrationMode: String, supportsControllerNodes: Bool? = nil) {
        self.ok = ok
        self.version = version
        self.registrationMode = registrationMode
        self.supportsControllerNodes = supportsControllerNodes
    }
}

public struct SyncAuthResult: Equatable, Sendable {
    public var token: String
    public var user: AccountUserInfo
    public var meshConfig: AccountMeshConfig
    public var observedCertThumbprint: String?

    public init(token: String, user: AccountUserInfo, meshConfig: AccountMeshConfig, observedCertThumbprint: String?) {
        self.token = token
        self.user = user
        self.meshConfig = meshConfig
        self.observedCertThumbprint = observedCertThumbprint
    }
}

public struct SyncProfileResult: Equatable, Sendable {
    public var user: AccountUserInfo
    public var meshConfig: AccountMeshConfig
    public var observedCertThumbprint: String?

    public init(user: AccountUserInfo, meshConfig: AccountMeshConfig, observedCertThumbprint: String?) {
        self.user = user
        self.meshConfig = meshConfig
        self.observedCertThumbprint = observedCertThumbprint
    }
}

public struct SyncCheckinRequest: Codable, Equatable, Sendable {
    public var deviceKey: String
    public var name: String
    public var hostname: String
    public var lanIpv4: String?
    public var lanIpv6: String?
    public var sunshineReady: Bool
    public var sunshinePort: Int
    public var agentPort: Int
    public var securityPinRequired: Bool
    public var gpuEncoder: String?
    public var osVersion: String?
    public var controllable: Bool?
    public var deviceRole: String?

    public init(
        deviceKey: String,
        name: String,
        hostname: String,
        lanIpv4: String? = nil,
        lanIpv6: String? = nil,
        sunshineReady: Bool,
        sunshinePort: Int = 47989,
        agentPort: Int = 47999,
        securityPinRequired: Bool = false,
        gpuEncoder: String? = nil,
        osVersion: String? = nil,
        controllable: Bool? = nil,
        deviceRole: String? = nil
    ) {
        self.deviceKey = deviceKey
        self.name = name
        self.hostname = hostname
        self.lanIpv4 = lanIpv4
        self.lanIpv6 = lanIpv6
        self.sunshineReady = sunshineReady
        self.sunshinePort = sunshinePort
        self.agentPort = agentPort
        self.securityPinRequired = securityPinRequired
        self.gpuEncoder = gpuEncoder
        self.osVersion = osVersion
        self.controllable = controllable
        self.deviceRole = deviceRole
    }
}

public struct SyncCheckinResult: Equatable, Sendable {
    public var device: SyncedDeviceInfo
    public var devices: [SyncedDeviceInfo]
    public var serverTimeUtc: Int64
    public var observedCertThumbprint: String?

    public init(device: SyncedDeviceInfo, devices: [SyncedDeviceInfo], serverTimeUtc: Int64, observedCertThumbprint: String?) {
        self.device = device
        self.devices = devices
        self.serverTimeUtc = serverTimeUtc
        self.observedCertThumbprint = observedCertThumbprint
    }
}

public struct SyncDevicesResult: Codable, Equatable, Sendable {
    public var devices: [SyncedDeviceInfo]
    public var serverTimeUtc: Int64

    public init(devices: [SyncedDeviceInfo], serverTimeUtc: Int64) {
        self.devices = devices
        self.serverTimeUtc = serverTimeUtc
    }
}

public struct SyncSessionLeaseResult: Equatable, Sendable {
    public var ok: Bool
    public var unsupportedByServer: Bool
    public var errorCode: String?
    public var message: String?
    public var devices: [SyncedDeviceInfo]?
    public var serverTimeUtc: Int64

    public init(
        ok: Bool,
        unsupportedByServer: Bool = false,
        errorCode: String? = nil,
        message: String? = nil,
        devices: [SyncedDeviceInfo]? = nil,
        serverTimeUtc: Int64 = 0
    ) {
        self.ok = ok
        self.unsupportedByServer = unsupportedByServer
        self.errorCode = errorCode
        self.message = message
        self.devices = devices
        self.serverTimeUtc = serverTimeUtc
    }
}

public enum SyncApiError: Error, LocalizedError, Equatable, Sendable {
    case apiError(statusCode: Int, errorCode: String, message: String)
    case certificateMismatch(expectedThumbprint: String, actualThumbprint: String)
    case invalidServerUrl(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .apiError(_, _, let message):
            return message
        case .certificateMismatch(let expected, let actual):
            let expPrefix = String(expected.prefix(12))
            let actPrefix = String(actual.prefix(12))
            return "同步服务器 TLS 证书指纹与本地已信任记录不一致（预期 \(expPrefix)...，实际 \(actPrefix)...）。如果服务器刚重装，请重新验证或清空信任指纹后登录。"
        case .invalidServerUrl(let msg), .invalidResponse(let msg):
            return msg
        }
    }
}
