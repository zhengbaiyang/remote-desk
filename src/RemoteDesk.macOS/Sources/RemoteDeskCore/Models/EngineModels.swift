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

/// Cross-platform helpers for EasyTier peer parsing, hostname sanitization, and FFI running-info decoding.
public enum EasyTierPeerHelpers {
    public static let connectionTypeSelf = "本机"
    public static let connectionTypeP2P = "直连 (P2P)"
    public static let connectionTypeRelay = "中继 (Relay)"
    public static let connectionTypeUnknown = "未知"

    private static let fallbackHostname = "remotedesk-node"
    private static let maxHostnameLength = 63

    public static func isRelayOnlyPeer(_ peer: EasyTierPeerInfo) -> Bool {
        if peer.isSelf || !peer.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        return peer.hostname.localizedCaseInsensitiveContains("relay") ||
               peer.hostname.localizedCaseInsensitiveContains("server")
    }

    public static func sanitizeHostname(_ rawHostname: String?) -> String {
        guard let rawHostname, !rawHostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fallbackHostname
        }
        var out = ""
        var prevDash = false
        for ch in rawHostname.trimmingCharacters(in: .whitespacesAndNewlines) {
            if let ascii = ch.asciiValue,
               (ascii >= 0x30 && ascii <= 0x39) || (ascii >= 0x41 && ascii <= 0x5A) || (ascii >= 0x61 && ascii <= 0x7A) || ch == "_" || ch == "." {
                out.append(ch)
                prevDash = false
            } else if ch == "-" || ch.isWhitespace {
                if !out.isEmpty && !prevDash {
                    out.append("-")
                    prevDash = true
                }
            }
            if out.count >= maxHostnameLength { break }
        }
        let cleaned = out.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        if cleaned.isEmpty || cleaned.first == "-" {
            return fallbackHostname
        }
        return cleaned
    }

    public static func parsePeersJson(_ json: String) -> [EasyTierPeerInfo] {
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let items: [[String: Any]]
        if let arr = parsed as? [[String: Any]] {
            items = arr
        } else if let obj = parsed as? [String: Any], let arr = obj["peers"] as? [[String: Any]] {
            items = arr
        } else {
            return []
        }

        var peers: [EasyTierPeerInfo] = []
        for item in items {
            let hostname = normalizeDashString(
                (item["hostname"] as? String) ??
                (item["host_name"] as? String) ??
                (item["name"] as? String)
            )
            let rawIpv4 = normalizeDashString(
                (item["ipv4"] as? String) ??
                (item["virtual_ipv4"] as? String) ??
                (item["virtualIpv4"] as? String)
            )
            let virtualIpv4 = stripCidrSuffix(rawIpv4)
            let (connectionType, isSelf) = parseConnectionType(item)
            let latencyMs = parseLatencyMs(item)
            let proto = normalizeDashString(
                (item["tunnel_proto"] as? String) ??
                (item["protocol"] as? String) ??
                (item["proto"] as? String)
            )
            peers.append(EasyTierPeerInfo(
                hostname: hostname,
                virtualIpv4: virtualIpv4,
                connectionType: connectionType,
                latencyMs: latencyMs,
                protocolName: proto,
                isSelf: isSelf
            ))
        }
        return peers
    }

    /// Parses EasyTier `NetworkInstanceRunningInfo` JSON returned by `easytier-ffi`'s `collect_network_infos`.
    public static func parseRunningInfoJson(_ json: String) -> (running: Bool, errorMessage: String?, localVirtualIpv4: String?, peers: [EasyTierPeerInfo]) {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (false, nil, nil, [])
        }

        let running = (root["running"] as? Bool) ?? true
        let errorMsg = (root["error_msg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveError = (errorMsg?.isEmpty == false) ? errorMsg : nil

        // If `peers` already uses flat CLI schema, parse directly as fallback.
        var peers: [EasyTierPeerInfo] = []
        var localVirtualIpv4: String? = nil

        if let myNode = root["my_node_info"] as? [String: Any] {
            let selfIp = stripCidrSuffix(decodeEasyTierIpv4(myNode["virtual_ipv4"]))
            if !selfIp.isEmpty {
                localVirtualIpv4 = selfIp
            }
            let selfHost = normalizeDashString(
                (myNode["hostname"] as? String) ?? (myNode["host_name"] as? String)
            )
            if !selfHost.isEmpty || !selfIp.isEmpty {
                peers.append(EasyTierPeerInfo(
                    hostname: selfHost.isEmpty ? "self" : selfHost,
                    virtualIpv4: selfIp,
                    connectionType: connectionTypeSelf,
                    latencyMs: nil,
                    protocolName: "",
                    isSelf: true
                ))
            }
        }

        // Index peer connections by peer_id so routes can resolve latency and tunnel protocol.
        var connInfoByPeerId: [UInt64: (proto: String, latencyMs: Double?, isDirect: Bool)] = [:]
        if let rawPeers = root["peers"] as? [[String: Any]] {
            // Check if flat format (has ipv4/hostname directly without peer_id/conns).
            let looksFlat = rawPeers.first.map { $0["ipv4"] != nil || $0["virtual_ipv4"] != nil } ?? false
            if looksFlat {
                let flatPeers = parsePeersJson(json)
                return (running, effectiveError, localVirtualIpv4 ?? tryExtractLocalIpv4(flatPeers), flatPeers)
            }
            for peerObj in rawPeers {
                guard let pid = parsePeerId(peerObj["peer_id"]) else { continue }
                let conns = peerObj["conns"] as? [[String: Any]] ?? []
                var bestProto = ""
                var bestLatency: Double? = nil
                var hasDirect = false
                for conn in conns {
                    let isClient = (conn["is_client"] as? Bool) ?? false
                    _ = isClient
                    let tunnel = conn["tunnel"] as? [String: Any]
                    let proto = normalizeDashString(
                        (tunnel?["tunnel_type"] as? String) ??
                        (conn["tunnel_proto"] as? String)
                    )
                    let stats = conn["stats"] as? [String: Any]
                    let latUs = (stats?["latency_us"] as? Double) ?? (stats?["latency_us"] as? Int).map(Double.init)
                    let latMs = latUs.map { $0 / 1000.0 } ?? parseLatencyMs(conn)
                    if bestProto.isEmpty && !proto.isEmpty { bestProto = proto }
                    if let latMs, bestLatency == nil || (bestLatency != nil && latMs < bestLatency!) {
                        bestLatency = latMs
                        if !proto.isEmpty { bestProto = proto }
                    }
                    hasDirect = true
                }
                connInfoByPeerId[pid] = (bestProto, bestLatency, hasDirect)
            }
        }

        if let routes = root["routes"] as? [[String: Any]] {
            for route in routes {
                let hostname = normalizeDashString(route["hostname"] as? String)
                let v4 = stripCidrSuffix(decodeEasyTierIpv4(route["ipv4_addr"] ?? route["virtual_ipv4"]))
                let cost = (route["cost"] as? Int) ?? 0
                let pid = parsePeerId(route["peer_id"])
                let conn = pid.flatMap { connInfoByPeerId[$0] }
                let connType: String
                if cost == 1 || (conn?.isDirect == true && cost <= 1) {
                    connType = connectionTypeP2P
                } else if cost > 1 {
                    connType = connectionTypeRelay
                } else {
                    connType = (conn?.isDirect == true) ? connectionTypeP2P : connectionTypeRelay
                }
                peers.append(EasyTierPeerInfo(
                    hostname: hostname,
                    virtualIpv4: v4,
                    connectionType: connType,
                    latencyMs: conn?.latencyMs,
                    protocolName: conn?.proto ?? "",
                    isSelf: false
                ))
            }
        }

        return (running, effectiveError, localVirtualIpv4 ?? tryExtractLocalIpv4(peers), peers)
    }

    public static func tryExtractLocalIpv4(_ peers: [EasyTierPeerInfo]) -> String? {
        for peer in peers where peer.isSelf {
            let ip = stripCidrSuffix(normalizeDashString(peer.virtualIpv4))
            if !ip.isEmpty { return ip }
        }
        return nil
    }

    public static func normalizeDashString(_ value: String?) -> String {
        guard let value else { return "" }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "-" ? "" : trimmed
    }

    public static func stripCidrSuffix(_ ipv4: String) -> String {
        guard !ipv4.isEmpty else { return "" }
        if let slash = ipv4.firstIndex(of: "/") {
            return String(ipv4[..<slash]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ipv4
    }

    public static func classifyCostString(_ text: String) -> (String, Bool) {
        if text.isEmpty || text == "-" { return (connectionTypeUnknown, false) }
        if text.caseInsensitiveCompare("local") == .orderedSame ||
           text.caseInsensitiveCompare("self") == .orderedSame ||
           text == connectionTypeSelf {
            return (connectionTypeSelf, true)
        }
        if text.localizedCaseInsensitiveContains("p2p") ||
           text.localizedCaseInsensitiveContains("direct") ||
           text.contains("直连") {
            return (connectionTypeP2P, false)
        }
        if text.localizedCaseInsensitiveContains("relay") ||
           text.contains("中继") {
            return (connectionTypeRelay, false)
        }
        if let n = Int(text) {
            switch n {
            case 0: return (connectionTypeSelf, true)
            case 1: return (connectionTypeP2P, false)
            case let x where x > 1: return (connectionTypeRelay, false)
            default: return (connectionTypeUnknown, false)
            }
        }
        return (connectionTypeUnknown, false)
    }

    private static func parseConnectionType(_ item: [String: Any]) -> (String, Bool) {
        if let isSelf = item["is_self"] as? Bool, isSelf {
            return (connectionTypeSelf, true)
        }
        if let costStr = item["cost"] as? String {
            return classifyCostString(costStr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let costNum = item["cost"] as? Int {
            switch costNum {
            case 0: return (connectionTypeSelf, true)
            case 1: return (connectionTypeP2P, false)
            case let x where x > 1: return (connectionTypeRelay, false)
            default: return (connectionTypeUnknown, false)
            }
        }
        if let fallback = (item["connection_type"] as? String) ?? (item["type"] as? String) {
            return classifyCostString(fallback.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (connectionTypeUnknown, false)
    }

    private static func parseLatencyMs(_ item: [String: Any]) -> Double? {
        for key in ["lat_ms", "latency_ms", "latencyMs"] {
            guard let val = item[key] else { continue }
            if let num = val as? Double, num.isFinite && num >= 0 {
                return num
            }
            if let num = val as? Int, num >= 0 {
                return Double(num)
            }
            if let str = val as? String {
                var raw = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty || raw == "-" { return nil }
                if raw.lowercased().hasSuffix("ms") {
                    raw = String(raw.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let parsed = Double(raw), parsed.isFinite && parsed >= 0 {
                    return parsed
                }
                return nil
            }
        }
        return nil
    }

    private static func parsePeerId(_ raw: Any?) -> UInt64? {
        if let v = raw as? UInt64 { return v }
        if let v = raw as? Int, v >= 0 { return UInt64(v) }
        if let v = raw as? String { return UInt64(v) }
        return nil
    }

    private static func decodeEasyTierIpv4(_ raw: Any?) -> String {
        if let str = raw as? String {
            return normalizeDashString(str)
        }
        if let obj = raw as? [String: Any] {
            let addrObj = (obj["address"] as? [String: Any]) ?? obj
            if let num = addrObj["addr"] as? UInt32 {
                return ipv4String(fromUInt32: num)
            }
            if let num = addrObj["addr"] as? Int, num >= 0 {
                return ipv4String(fromUInt32: UInt32(truncatingIfNeeded: num))
            }
            if let s = addrObj["addr"] as? String {
                return normalizeDashString(s)
            }
        }
        return ""
    }

    private static func ipv4String(fromUInt32 val: UInt32) -> String {
        let a = (val >> 24) & 0xFF
        let b = (val >> 16) & 0xFF
        let c = (val >> 8) & 0xFF
        let d = val & 0xFF
        return "\(a).\(b).\(c).\(d)"
    }
}
