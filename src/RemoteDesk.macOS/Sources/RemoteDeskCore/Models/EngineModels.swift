import Foundation

public enum MacCpuArchitecture: String, Codable, CaseIterable, Equatable, Sendable {
    case arm64
    case x86_64

    public static var current: MacCpuArchitecture {
        #if arch(arm64)
        return .arm64
        #else
        return .x86_64
        #endif
    }
}

public enum EngineKind: String, Codable, CaseIterable, Equatable, Sendable {
    case sunshine = "Sunshine"
    case easyTier = "EasyTier"
}

public enum EngineInstallState: String, Codable, Equatable, Sendable {
    case notInstalled = "NotInstalled"
    case systemInstalled = "SystemInstalled"
    case managedInstalled = "ManagedInstalled"
    case installing = "Installing"
    case plannedPhase2 = "PlannedPhase2"
}

public struct EngineDescriptor: Equatable, Sendable {
    public let kind: EngineKind
    public let id: String
    public let displayName: String
    public let roleTag: String
    public let description: String
    public let license: String
    public let homepageUrl: String
    public let releasesApiUrl: String
    public let releasesPageUrl: String
    public let executableName: String
    public let preferredAssetKeywords: [String]
    public let excludedAssetKeywords: [String]
    public let isPhase2Placeholder: Bool

    public init(
        kind: EngineKind,
        id: String,
        displayName: String,
        roleTag: String,
        description: String,
        license: String,
        homepageUrl: String,
        releasesApiUrl: String,
        releasesPageUrl: String,
        executableName: String,
        preferredAssetKeywords: [String],
        excludedAssetKeywords: [String],
        isPhase2Placeholder: Bool = false
    ) {
        self.kind = kind
        self.id = id
        self.displayName = displayName
        self.roleTag = roleTag
        self.description = description
        self.license = license
        self.homepageUrl = homepageUrl
        self.releasesApiUrl = releasesApiUrl
        self.releasesPageUrl = releasesPageUrl
        self.executableName = executableName
        self.preferredAssetKeywords = preferredAssetKeywords
        self.excludedAssetKeywords = excludedAssetKeywords
        self.isPhase2Placeholder = isPhase2Placeholder
    }
}

public struct EngineStatus: Equatable, Sendable {
    public let descriptor: EngineDescriptor
    public let state: EngineInstallState
    public let executablePath: String?
    public let installedVersion: String?
    public let detailMessage: String?

    public init(
        descriptor: EngineDescriptor,
        state: EngineInstallState,
        executablePath: String? = nil,
        installedVersion: String? = nil,
        detailMessage: String? = nil
    ) {
        self.descriptor = descriptor
        self.state = state
        self.executablePath = executablePath
        self.installedVersion = installedVersion
        self.detailMessage = detailMessage
    }
}

public struct EngineInstallProgress: Equatable, Sendable {
    public let kind: EngineKind
    public let stage: String
    public let percentage: Double?

    public init(kind: EngineKind, stage: String, percentage: Double?) {
        self.kind = kind
        self.stage = stage
        self.percentage = percentage
    }
}

public struct EasyTierConfig: Codable, Equatable, Sendable {
    private static let maxTokenLength = 128
    private static let maxPeerUrlLength = 256
    private static let allowedPeerSchemes: Set<String> = ["tcp", "udp", "wg", "ws", "wss"]
    private static let forbiddenTokenChars: Set<Character> = [
        "&", "|", ";", "<", ">", "$", "`", "\"", "'", "\\",
        "%", "^", "(", ")", "{", "}", "[", "]", "*", "?", "!",
    ]
    private static let forbiddenUrlChars: Set<Character> = [
        "&", "|", ";", "<", ">", "$", "`", "\"", "'", "\\",
        "%", "^", "(", ")", "{", "}", "*", "?", "!",
    ]

    public var enabled: Bool
    public var networkName: String
    public var networkSecret: String
    public var virtualIpv4: String?
    public var autoAssignIpv4: Bool
    public var peerUrl: String
    public var fallbackPeerUrl: String?
    public var enableRelayFallback: Bool
    public var autoStartWithApp: Bool

    public init(
        enabled: Bool = false,
        networkName: String = "",
        networkSecret: String = "",
        virtualIpv4: String? = nil,
        autoAssignIpv4: Bool = true,
        peerUrl: String = "",
        fallbackPeerUrl: String? = nil,
        enableRelayFallback: Bool = true,
        autoStartWithApp: Bool = false
    ) {
        self.enabled = enabled
        self.networkName = networkName
        self.networkSecret = networkSecret
        self.virtualIpv4 = virtualIpv4
        self.autoAssignIpv4 = autoAssignIpv4
        self.peerUrl = peerUrl
        self.fallbackPeerUrl = fallbackPeerUrl
        self.enableRelayFallback = enableRelayFallback
        self.autoStartWithApp = autoStartWithApp
    }

    enum CodingKeys: String, CodingKey {
        case enabled, networkName, networkSecret, virtualIpv4, autoAssignIpv4
        case peerUrl, fallbackPeerUrl, enableRelayFallback, autoStartWithApp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.networkName = try c.decodeIfPresent(String.self, forKey: .networkName) ?? ""
        self.networkSecret = try c.decodeIfPresent(String.self, forKey: .networkSecret) ?? ""
        self.virtualIpv4 = try c.decodeIfPresent(String.self, forKey: .virtualIpv4)
        self.autoAssignIpv4 = try c.decodeIfPresent(Bool.self, forKey: .autoAssignIpv4) ?? true
        self.peerUrl = try c.decodeIfPresent(String.self, forKey: .peerUrl) ?? ""
        self.fallbackPeerUrl = try c.decodeIfPresent(String.self, forKey: .fallbackPeerUrl)
        self.enableRelayFallback = try c.decodeIfPresent(Bool.self, forKey: .enableRelayFallback) ?? true
        self.autoStartWithApp = try c.decodeIfPresent(Bool.self, forKey: .autoStartWithApp) ?? false
    }

    public func getEffectivePeerUrls() -> [String] {
        var urls: [String] = []
        let primary = peerUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty {
            urls.append(primary)
        }
        if let fb = fallbackPeerUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !fb.isEmpty {
            if !urls.contains(where: { $0.caseInsensitiveCompare(fb) == .orderedSame }) {
                urls.append(fb)
            }
        }
        return urls
    }

    public static func validate(_ config: EasyTierConfig) throws -> EasyTierConfig {
        let name = try validateNetworkToken(config.networkName)
        let secret = try validateNetworkToken(config.networkSecret)
        let peer = try validatePeerUrl(config.peerUrl)
        var fallback: String? = nil
        if let rawFallback = config.fallbackPeerUrl, !rawFallback.isEmpty {
            let validatedFallback = try validatePeerUrl(rawFallback)
            if validatedFallback.caseInsensitiveCompare(peer) != .orderedSame {
                fallback = validatedFallback
            }
        }

        var v4 = config.virtualIpv4
        if !config.autoAssignIpv4, let rawV4 = v4, !rawV4.isEmpty {
            v4 = try validateVirtualIpv4(rawV4)
        }

        var copy = config
        copy.networkName = name
        copy.networkSecret = secret
        copy.virtualIpv4 = v4
        copy.peerUrl = peer
        copy.fallbackPeerUrl = fallback
        return copy
    }

    public static func validateNetworkToken(_ value: String?) throws -> String {
        guard let value, !value.isEmpty else {
            throw RemoteDeskError.validationError("组网名称或密钥不能为空。")
        }
        if value.count > maxTokenLength {
            throw RemoteDeskError.validationError("组网参数长度不能超过 \(maxTokenLength) 个字符。")
        }
        if value.first == "-" {
            throw RemoteDeskError.validationError("组网参数不能以连字符 '-' 开头。")
        }
        if DeviceProfile.containsControlCharacter(value) || value.contains(where: { $0.isWhitespace }) {
            throw RemoteDeskError.validationError("组网参数不能包含控制字符或空白字符。")
        }
        for ch in value where forbiddenTokenChars.contains(ch) {
            throw RemoteDeskError.validationError("组网参数包含不允许的特殊字符 '\(ch)'。")
        }
        return value
    }

    public static func validatePeerUrl(_ url: String?) throws -> String {
        guard let url, !url.isEmpty else { return "" }
        if url.count > maxPeerUrlLength {
            throw RemoteDeskError.validationError("节点地址长度不能超过 \(maxPeerUrlLength) 个字符。")
        }
        if url.first == "-" {
            throw RemoteDeskError.validationError("节点地址不能以连字符 '-' 开头。")
        }
        if DeviceProfile.containsControlCharacter(url) || url.contains(where: { $0.isWhitespace }) {
            throw RemoteDeskError.validationError("节点地址不能包含控制字符或空白字符。")
        }
        for ch in url where forbiddenUrlChars.contains(ch) {
            throw RemoteDeskError.validationError("节点地址包含不允许的特殊字符 '\(ch)'。")
        }
        guard let comps = URLComponents(string: url),
              let scheme = comps.scheme?.lowercased(),
              allowedPeerSchemes.contains(scheme) else {
            throw RemoteDeskError.validationError("请输入有效的 EasyTier 节点地址（支持 tcp、udp、wg、ws、wss）。")
        }
        if comps.user != nil || comps.password != nil || comps.query != nil || comps.fragment != nil {
            throw RemoteDeskError.validationError("节点地址不能包含用户信息、查询参数或片段。")
        }
        guard let host = comps.host, !host.isEmpty, host.first != "-" else {
            throw RemoteDeskError.validationError("节点地址的主机名或 IP 无效。")
        }
        let isHostValid = DeviceProfile.isValidIPv4(host) || DeviceProfile.isValidIPv6(host) || DeviceProfile.isValidHostname(host)
        guard isHostValid else {
            throw RemoteDeskError.validationError("节点地址的主机名或 IP 无效。")
        }
        let isWs = scheme == "ws" || scheme == "wss"
        if isWs {
            if let p = comps.port, p <= 0 || p > 65535 {
                throw RemoteDeskError.validationError("节点地址端口号无效（需在 1-65535 之间）。")
            }
        } else {
            guard let p = comps.port, p >= 1 && p <= 65535 else {
                throw RemoteDeskError.validationError("节点地址必须包含有效的端口号（1-65535）。")
            }
            if !comps.path.isEmpty && comps.path != "/" {
                throw RemoteDeskError.validationError("tcp/udp/wg 节点地址不能包含路径。")
            }
        }
        return url
    }

    public static func validateVirtualIpv4(_ value: String?) throws -> String {
        guard let value, !value.isEmpty else {
            throw RemoteDeskError.validationError("虚拟 IPv4 地址不能为空。")
        }
        if value.first == "-" {
            throw RemoteDeskError.validationError("虚拟 IPv4 地址不能以连字符 '-' 开头。")
        }
        if DeviceProfile.containsControlCharacter(value) || value.contains(where: { $0.isWhitespace }) {
            throw RemoteDeskError.validationError("虚拟 IPv4 地址不能包含控制字符或空白字符。")
        }
        for ch in value where forbiddenTokenChars.contains(ch) {
            throw RemoteDeskError.validationError("虚拟 IPv4 地址包含不允许的特殊字符 '\(ch)'。")
        }

        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count > 2 {
            throw RemoteDeskError.validationError("虚拟 IPv4 地址格式无效。")
        }
        let ipPart = String(parts[0])
        if parts.count == 2 {
            let cidr = String(parts[1])
            if cidr.isEmpty || cidr.count > 2 ||
               !cidr.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) ||
               (cidr.count > 1 && cidr.first == "0") {
                throw RemoteDeskError.validationError("虚拟 IPv4 子网掩码前缀长度必须在 8 到 30 之间（如 /24）。")
            }
            guard let prefix = Int(cidr), prefix >= 8 && prefix <= 30 else {
                throw RemoteDeskError.validationError("虚拟 IPv4 子网掩码前缀长度必须在 8 到 30 之间（如 /24）。")
            }
        }

        guard isValidStrictIpv4(ipPart) else {
            throw RemoteDeskError.validationError("请输入有效的虚拟 IPv4 地址（例如 10.126.126.1 或 10.126.126.1/24）。")
        }
        return value
    }

    private static func isValidStrictIpv4(_ value: String) -> Bool {
        guard DeviceProfile.isValidIPv4(value) else { return false }
        let octets = value.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        if octets == [0, 0, 0, 0] || octets[0] == 127 || octets == [255, 255, 255, 255] {
            return false
        }
        return true
    }
}

public struct EasyTierPeerInfo: Codable, Equatable, Sendable {
    public var hostname: String
    public var virtualIpv4: String
    public var connectionType: String
    public var latencyMs: Double?
    public var protocolName: String
    public var isSelf: Bool

    enum CodingKeys: String, CodingKey {
        case hostname
        case virtualIpv4
        case connectionType
        case latencyMs
        case protocolName = "protocol"
        case isSelf
    }

    public init(
        hostname: String,
        virtualIpv4: String,
        connectionType: String,
        latencyMs: Double? = nil,
        protocolName: String = "",
        isSelf: Bool = false
    ) {
        self.hostname = hostname
        self.virtualIpv4 = virtualIpv4
        self.connectionType = connectionType
        self.latencyMs = latencyMs
        self.protocolName = protocolName
        self.isSelf = isSelf
    }
}

public struct EasyTierStatus: Codable, Equatable, Sendable {
    public var installed: Bool
    public var running: Bool
    public var coreExecutablePath: String?
    public var virtualIpv4: String?
    public var networkName: String?
    public var peerUrl: String?
    public var peers: [EasyTierPeerInfo]
    public var detailMessage: String?
    public var needsElevationWarning: Bool
    public var managedByService: Bool

    public init(
        installed: Bool,
        running: Bool,
        coreExecutablePath: String? = nil,
        virtualIpv4: String? = nil,
        networkName: String? = nil,
        peerUrl: String? = nil,
        peers: [EasyTierPeerInfo] = [],
        detailMessage: String? = nil,
        needsElevationWarning: Bool = false,
        managedByService: Bool = false
    ) {
        self.installed = installed
        self.running = running
        self.coreExecutablePath = coreExecutablePath
        self.virtualIpv4 = virtualIpv4
        self.networkName = networkName
        self.peerUrl = peerUrl
        self.peers = peers
        self.detailMessage = detailMessage
        self.needsElevationWarning = needsElevationWarning
        self.managedByService = managedByService
    }
}
