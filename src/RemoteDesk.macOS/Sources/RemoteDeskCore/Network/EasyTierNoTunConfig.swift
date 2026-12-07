import Foundation

public enum EasyTierPortForwardProto: String, Codable, CaseIterable, Equatable, Sendable {
    case tcp
    case udp
}

public struct EasyTierPortForwardRule: Codable, Equatable, Hashable, Sendable {
    public let bindAddr: String
    public let dstAddr: String
    public let proto: EasyTierPortForwardProto

    public init(bindAddr: String, dstAddr: String, proto: EasyTierPortForwardProto) {
        self.bindAddr = bindAddr.trimmingCharacters(in: .whitespacesAndNewlines)
        self.dstAddr = dstAddr.trimmingCharacters(in: .whitespacesAndNewlines)
        self.proto = proto
    }

    public init(
        localPort: Int,
        targetVirtualIp: String,
        targetPort: Int? = nil,
        proto: EasyTierPortForwardProto,
        bindHost: String = "127.0.0.1"
    ) {
        let cleanTarget = EasyTierPeerHelpers.stripCidrSuffix(targetVirtualIp)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedTarget = cleanTarget.contains(":") && !cleanTarget.hasPrefix("[")
            ? "[\(cleanTarget)]"
            : cleanTarget
        let cleanBind = bindHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedBind = cleanBind.contains(":") && !cleanBind.hasPrefix("[")
            ? "[\(cleanBind)]"
            : cleanBind
        let resolvedDstPort = targetPort ?? localPort

        self.bindAddr = "\(formattedBind):\(localPort)"
        self.dstAddr = "\(formattedTarget):\(resolvedDstPort)"
        self.proto = proto
    }
}

public struct EasyTierNoTunConfig: Codable, Equatable, Sendable {
    public var instanceName: String
    public var hostname: String
    public var networkName: String
    public var networkSecret: String
    public var virtualIpv4: String?
    public var useDhcpFallback: Bool
    public var peerUrls: [String]
    public var portForwards: [EasyTierPortForwardRule]
    public var enableEncryption: Bool
    public var latencyFirst: Bool
    public var listeners: [String]

    public init(
        instanceName: String = EasyTierNoTunConfigBuilder.defaultInstanceName,
        hostname: String = "remotedesk-ios",
        networkName: String,
        networkSecret: String,
        virtualIpv4: String? = nil,
        useDhcpFallback: Bool = true,
        peerUrls: [String] = [],
        portForwards: [EasyTierPortForwardRule] = [],
        enableEncryption: Bool = true,
        latencyFirst: Bool = true,
        listeners: [String] = []
    ) {
        self.instanceName = instanceName
        self.hostname = hostname
        self.networkName = networkName
        self.networkSecret = networkSecret
        self.virtualIpv4 = virtualIpv4
        self.useDhcpFallback = useDhcpFallback
        self.peerUrls = peerUrls
        self.portForwards = portForwards
        self.enableEncryption = enableEncryption
        self.latencyFirst = latencyFirst
        self.listeners = listeners
    }

    /// Returns a normalized and validated copy of this configuration.
    public func validated() throws -> EasyTierNoTunConfig {
        let cleanInstance = EasyTierPeerHelpers.sanitizeHostname(instanceName)
        let cleanHostname = EasyTierPeerHelpers.sanitizeHostname(hostname)
        let cleanNetName = try EasyTierConfig.validateNetworkToken(networkName)
        let cleanNetSecret = try EasyTierConfig.validateNetworkToken(networkSecret)

        var normalizedPeers: [String] = []
        var seenPeers = Set<String>()
        for rawPeer in peerUrls {
            let trimmed = rawPeer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let validPeer = try EasyTierConfig.validatePeerUrl(trimmed)
            if !validPeer.isEmpty && seenPeers.insert(validPeer.lowercased()).inserted {
                normalizedPeers.append(validPeer)
            }
        }

        let normalizedIpv4: String?
        if let rawIp = virtualIpv4?.trimmingCharacters(in: .whitespacesAndNewlines), !rawIp.isEmpty {
            let validatedIp = try EasyTierConfig.validateVirtualIpv4(rawIp)
            normalizedIpv4 = validatedIp.contains("/") ? validatedIp : "\(validatedIp)/24"
        } else {
            normalizedIpv4 = nil
        }

        if normalizedIpv4 == nil && !useDhcpFallback {
            throw RemoteDeskError.validationError("EasyTier no-tun 配置必须指定静态虚拟 IP 或启用 DHCP。")
        }

        for rule in portForwards {
            guard !rule.bindAddr.isEmpty, !rule.dstAddr.isEmpty else {
                throw RemoteDeskError.validationError("port_forward 规则的 bind_addr 与 dst_addr 不能为空。")
            }
        }

        return EasyTierNoTunConfig(
            instanceName: cleanInstance,
            hostname: cleanHostname,
            networkName: cleanNetName,
            networkSecret: cleanNetSecret,
            virtualIpv4: normalizedIpv4,
            useDhcpFallback: normalizedIpv4 == nil ? true : useDhcpFallback,
            peerUrls: normalizedPeers,
            portForwards: portForwards,
            enableEncryption: enableEncryption,
            latencyFirst: latencyFirst,
            listeners: listeners
        )
    }

    /// Serializes this configuration into EasyTier v2.x TOML with `[flags] no_tun = true` and `[[port_forward]]`.
    public func toToml() -> String {
        var lines: [String] = []
        lines.append("instance_name = \(Self.tomlString(EasyTierPeerHelpers.sanitizeHostname(instanceName)))")
        lines.append("hostname = \(Self.tomlString(EasyTierPeerHelpers.sanitizeHostname(hostname)))")

        if let rawIp = virtualIpv4?.trimmingCharacters(in: .whitespacesAndNewlines), !rawIp.isEmpty {
            let ipWithCidr = rawIp.contains("/") ? rawIp : "\(rawIp)/24"
            lines.append("ipv4 = \(Self.tomlString(ipWithCidr))")
            lines.append("dhcp = false")
        } else {
            // Never leave both ipv4 and dhcp unset in EasyTier no-tun mode.
            lines.append("dhcp = true")
        }

        let cleanListeners = listeners
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if cleanListeners.isEmpty {
            lines.append("listeners = []")
        } else {
            let joined = cleanListeners.map { Self.tomlString($0) }.joined(separator: ", ")
            lines.append("listeners = [\(joined)]")
        }

        lines.append("")
        lines.append("[network_identity]")
        lines.append("network_name = \(Self.tomlString(networkName))")
        lines.append("network_secret = \(Self.tomlString(networkSecret))")

        for peer in peerUrls {
            let trimmed = peer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            lines.append("")
            lines.append("[[peer]]")
            lines.append("uri = \(Self.tomlString(trimmed))")
        }

        for rule in portForwards {
            lines.append("")
            lines.append("[[port_forward]]")
            lines.append("bind_addr = \(Self.tomlString(rule.bindAddr))")
            lines.append("dst_addr = \(Self.tomlString(rule.dstAddr))")
            lines.append("proto = \(Self.tomlString(rule.proto.rawValue))")
        }

        lines.append("")
        lines.append("[flags]")
        lines.append("no_tun = true")
        lines.append("enable_encryption = \(enableEncryption ? "true" : "false")")
        lines.append("latency_first = \(latencyFirst ? "true" : "false")")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func tomlString(_ raw: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(raw.count + 2)
        escaped.append("\"")
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x22: escaped.append("\\\"")
            case 0x5C: escaped.append("\\\\")
            case 0x08: escaped.append("\\b")
            case 0x09: escaped.append("\\t")
            case 0x0A: escaped.append("\\n")
            case 0x0C: escaped.append("\\f")
            case 0x0D: escaped.append("\\r")
            case 0x00..<0x20, 0x7F:
                escaped.append(String(format: "\\u%04X", scalar.value))
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        escaped.append("\"")
        return escaped
    }
}

public enum EasyTierNoTunConfigBuilder {
    public static let defaultInstanceName = "remotedesk-ios"
    public static let defaultBindHost = "127.0.0.1"
    public static let defaultListeners = ["udp://0.0.0.0:0"]
    public static let defaultHttpsPort = 47984
    public static let defaultSunshinePort = 47989
    public static let defaultAgentPort = 47999
    public static let defaultRtspPort = 48010
    public static let defaultVideoUdpPort = 47998
    public static let defaultControlUdpPort = 47999
    public static let defaultAudioUdpPort = 48000

    /// Builds the standard Sunshine + Agent TCP/UDP `[[port_forward]]` rules pointing to `targetVirtualIp`.
    public static func defaultPortForwards(
        targetVirtualIp: String,
        sunshinePort: Int = defaultSunshinePort,
        agentPort: Int = defaultAgentPort,
        bindHost: String = defaultBindHost
    ) throws -> [EasyTierPortForwardRule] {
        let stripped = EasyTierPeerHelpers.stripCidrSuffix(targetVirtualIp)
        let validatedHost = try DeviceProfile.validateHostAddress(stripped)
        guard (1...65535).contains(sunshinePort), (1...65535).contains(agentPort) else {
            throw RemoteDeskError.outOfRange("端口号必须在 1 到 65535 之间。")
        }

        let tcpPorts = deduplicated([defaultHttpsPort, sunshinePort, agentPort, defaultRtspPort])
        let udpPorts = deduplicated([defaultVideoUdpPort, defaultControlUdpPort, defaultAudioUdpPort, defaultRtspPort])

        var rules: [EasyTierPortForwardRule] = []
        rules.reserveCapacity(tcpPorts.count + udpPorts.count)
        for port in tcpPorts {
            rules.append(EasyTierPortForwardRule(
                localPort: port,
                targetVirtualIp: validatedHost,
                targetPort: port,
                proto: .tcp,
                bindHost: bindHost
            ))
        }
        for port in udpPorts {
            rules.append(EasyTierPortForwardRule(
                localPort: port,
                targetVirtualIp: validatedHost,
                targetPort: port,
                proto: .udp,
                bindHost: bindHost
            ))
        }
        return rules
    }

    public static func build(
        networkName: String,
        networkSecret: String,
        peerUrls: [String],
        assignedVirtualIp: String? = nil,
        targetVirtualIp: String? = nil,
        sunshinePort: Int = defaultSunshinePort,
        agentPort: Int = defaultAgentPort,
        hostname: String? = nil,
        instanceName: String = defaultInstanceName,
        enableEncryption: Bool = true,
        latencyFirst: Bool = true,
        listeners: [String] = defaultListeners
    ) throws -> EasyTierNoTunConfig {
        let rules: [EasyTierPortForwardRule]
        if let rawTarget = targetVirtualIp?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTarget.isEmpty {
            rules = try defaultPortForwards(
                targetVirtualIp: rawTarget,
                sunshinePort: sunshinePort,
                agentPort: agentPort
            )
        } else {
            rules = []
        }

        let resolvedHost = EasyTierPeerHelpers.sanitizeHostname(hostname ?? ProcessInfo.processInfo.hostName)
        let config = EasyTierNoTunConfig(
            instanceName: instanceName,
            hostname: resolvedHost,
            networkName: networkName,
            networkSecret: networkSecret,
            virtualIpv4: assignedVirtualIp,
            useDhcpFallback: true,
            peerUrls: peerUrls,
            portForwards: rules,
            enableEncryption: enableEncryption,
            latencyFirst: latencyFirst,
            listeners: listeners
        )
        return try config.validated()
    }

    public static func build(
        meshConfig: AccountMeshConfig,
        assignedVirtualIp: String? = nil,
        targetVirtualIp: String? = nil,
        sunshinePort: Int = defaultSunshinePort,
        agentPort: Int = defaultAgentPort,
        hostname: String? = nil,
        instanceName: String = defaultInstanceName,
        enableEncryption: Bool = true
    ) throws -> EasyTierNoTunConfig {
        try build(
            networkName: meshConfig.networkName,
            networkSecret: meshConfig.networkSecret,
            peerUrls: [meshConfig.peerUrl, meshConfig.fallbackWsUrl],
            assignedVirtualIp: assignedVirtualIp,
            targetVirtualIp: targetVirtualIp,
            sunshinePort: sunshinePort,
            agentPort: agentPort,
            hostname: hostname,
            instanceName: instanceName,
            enableEncryption: enableEncryption
        )
    }

    public static func build(
        easyTierConfig: EasyTierConfig,
        targetVirtualIp: String? = nil,
        sunshinePort: Int = defaultSunshinePort,
        agentPort: Int = defaultAgentPort,
        hostname: String? = nil,
        instanceName: String = defaultInstanceName,
        enableEncryption: Bool = true
    ) throws -> EasyTierNoTunConfig {
        let assignedIp = easyTierConfig.autoAssignIpv4 ? nil : easyTierConfig.virtualIpv4
        return try build(
            networkName: easyTierConfig.networkName,
            networkSecret: easyTierConfig.networkSecret,
            peerUrls: easyTierConfig.getEffectivePeerUrls(),
            assignedVirtualIp: assignedIp,
            targetVirtualIp: targetVirtualIp,
            sunshinePort: sunshinePort,
            agentPort: agentPort,
            hostname: hostname,
            instanceName: instanceName,
            enableEncryption: enableEncryption
        )
    }

    private static func deduplicated(_ ports: [Int]) -> [Int] {
        var result: [Int] = []
        var seen = Set<Int>()
        for port in ports where seen.insert(port).inserted {
            result.append(port)
        }
        return result
    }
}
