import Foundation
import Darwin

public struct TargetHostCandidate: Equatable, Sendable {
    public let host: String
    public let isLanFallback: Bool

    public init(host: String, isLanFallback: Bool) {
        self.host = host
        self.isLanFallback = isLanFallback
    }
}

public struct TargetHostResolution: Equatable, Sendable {
    public let succeeded: Bool
    public let resolvedHost: String?
    public let usedLanFallback: Bool
    public let peerInfo: AgentPeerInfoDto?
    public let failureMessage: String?
    public let triedHosts: [String]

    public init(
        succeeded: Bool,
        resolvedHost: String?,
        usedLanFallback: Bool,
        peerInfo: AgentPeerInfoDto?,
        failureMessage: String?,
        triedHosts: [String]
    ) {
        self.succeeded = succeeded
        self.resolvedHost = resolvedHost
        self.usedLanFallback = usedLanFallback
        self.peerInfo = peerInfo
        self.failureMessage = failureMessage
        self.triedHosts = triedHosts
    }
}

public enum TargetHostResolver {
    private static let defaultLanProbeTimeout: TimeInterval = 3.0
    private static let defaultReachableVirtualProbeTimeout: TimeInterval = 6.0
    private static let defaultUnreachableVirtualProbeTimeout: TimeInterval = 3.5

    public static func buildCandidates(
        synced: SyncedDeviceInfo,
        easyTierPeers: [EasyTierPeerInfo]?
    ) -> [TargetHostCandidate] {
        let virtualIp = normalizeCandidateHost(synced.virtualIpv4)
        let lanIp = normalizeCandidateHost(synced.lanIpv4)

        let hasVirtual = virtualIp != nil
        let hasLan = lanIp != nil && (virtualIp == nil || lanIp!.caseInsensitiveCompare(virtualIp!) != .orderedSame)

        let virtualPeerReachable: Bool
        if let virtualIp, let easyTierPeers {
            virtualPeerReachable = easyTierPeers.contains { peer in
                !peer.isSelf && peer.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(virtualIp) == .orderedSame
            }
        } else {
            virtualPeerReachable = false
        }

        var candidates: [TargetHostCandidate] = []
        if virtualPeerReachable, let virtualIp {
            candidates.append(TargetHostCandidate(host: virtualIp, isLanFallback: false))
            if hasLan, let lanIp {
                candidates.append(TargetHostCandidate(host: lanIp, isLanFallback: true))
            }
        } else if hasLan, let lanIp {
            candidates.append(TargetHostCandidate(host: lanIp, isLanFallback: true))
            if hasVirtual, let virtualIp {
                candidates.append(TargetHostCandidate(host: virtualIp, isLanFallback: false))
            }
        } else if hasVirtual, let virtualIp {
            candidates.append(TargetHostCandidate(host: virtualIp, isLanFallback: false))
        }

        return candidates
    }

    public static func resolve(
        synced: SyncedDeviceInfo,
        easyTierPeers: [EasyTierPeerInfo]?,
        agentPort: Int,
        agentAuthKey: String,
        peerClient: AgentPeerClient,
        virtualProbeTimeout: TimeInterval? = nil,
        lanProbeTimeout: TimeInterval? = nil
    ) async -> TargetHostResolution {
        let candidates = buildCandidates(synced: synced, easyTierPeers: easyTierPeers)
        if candidates.isEmpty {
            return TargetHostResolution(
                succeeded: false,
                resolvedHost: nil,
                usedLanFallback: false,
                peerInfo: nil,
                failureMessage: "该设备尚未分配有效地址，请等待目标设备在线同步。",
                triedHosts: []
            )
        }

        let virtualIp = normalizeCandidateHost(synced.virtualIpv4)
        let virtualPeerReachable = virtualIp != nil && (easyTierPeers?.contains {
            !$0.isSelf && $0.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(virtualIp!) == .orderedSame
        } ?? false)
        let hasAnyRemoteMeshPeer = easyTierPeers?.contains(where: { !$0.isSelf }) ?? false

        var triedHosts: [String] = []
        var lastError: String? = nil

        for candidate in candidates {
            if Task.isCancelled { break }
            triedHosts.append(candidate.host)

            let timeout = candidate.isLanFallback
                ? (lanProbeTimeout ?? defaultLanProbeTimeout)
                : (virtualProbeTimeout ?? (virtualPeerReachable ? defaultReachableVirtualProbeTimeout : defaultUnreachableVirtualProbeTimeout))

            let (ok, info, err) = await peerClient.getInfo(
                targetHost: candidate.host,
                agentPort: agentPort,
                agentAuthKey: agentAuthKey,
                timeoutOverride: timeout
            )

            guard ok, let info else {
                lastError = err
                continue
            }

            if candidate.isLanFallback &&
               !synced.deviceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
               !info.deviceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
               info.deviceKey.caseInsensitiveCompare(synced.deviceKey) != .orderedSame {
                lastError = "局域网地址 \(candidate.host) 响应设备 (\(info.hostname)) 与目标设备标识不匹配，已跳过。"
                continue
            }

            return TargetHostResolution(
                succeeded: true,
                resolvedHost: candidate.host,
                usedLanFallback: candidate.isLanFallback,
                peerInfo: info,
                failureMessage: nil,
                triedHosts: triedHosts
            )
        }

        let failureMessage: String
        if !hasAnyRemoteMeshPeer && !synced.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let suffix = (lastError?.isEmpty == false) ? "（\(lastError!)）" : ""
            failureMessage = "无法连接目标节点「\(synced.name)」：当前 EasyTier 虚拟内网尚未连上任何远端节点，且局域网直连不可达\(suffix)。请在「网络节点」重新同步或检查代理/防火墙设置后重试。"
        } else {
            failureMessage = lastError ?? "无法连接目标节点「\(synced.name)」的控制服务。"
        }

        return TargetHostResolution(
            succeeded: false,
            resolvedHost: nil,
            usedLanFallback: false,
            peerInfo: nil,
            failureMessage: failureMessage,
            triedHosts: triedHosts
        )
    }

    private static func normalizeCandidateHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let slash = trimmed.firstIndex(of: "/") {
            trimmed = String(trimmed[..<slash]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty else { return nil }

        // Reject loopback, unspecified, APIPA (169.254.x.x), and link-local IPv6 (fe80::)
        if DeviceProfile.isValidIPv4(trimmed) {
            let octets = trimmed.split(separator: ".").compactMap { UInt8($0) }
            if octets.count == 4 {
                if octets[0] == 127 || octets[0] == 0 || (octets[0] == 169 && octets[1] == 254) {
                    return nil
                }
            }
        } else if DeviceProfile.isValidIPv6(trimmed) {
            let lower = trimmed.lowercased()
            if lower == "::1" || lower == "::" || lower.hasPrefix("fe80:") {
                return nil
            }
        }

        return try? DeviceProfile.validateHostAddress(trimmed)
    }
}

public enum PeerAddState: String, Equatable, Sendable {
    case canAdd
    case isSelf
    case relayOnly
    case waitingIp
    case alreadySynced
    case alreadyLocal
}

public struct PeerClassification: Equatable, Sendable {
    public let state: PeerAddState
    public let existingDeviceUniqueKey: String?
    public let existingDeviceName: String?

    public init(state: PeerAddState, existingDeviceUniqueKey: String? = nil, existingDeviceName: String? = nil) {
        self.state = state
        self.existingDeviceUniqueKey = existingDeviceUniqueKey
        self.existingDeviceName = existingDeviceName
    }
}

public enum DeviceIdentityHelper {
    public static let maxDeviceNameLength = 40

    /// Returns true when an `osVersion` string identifies a mobile controller OS (iOS / iPadOS / Android).
    public static func isMobileOsVersion(_ osVersion: String?) -> Bool {
        guard let raw = osVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()
        let tokens = lower.split { ch in
            !(ch.isASCII && (ch.isLetter || ch.isNumber))
        }
        return tokens.contains { token in
            token == "ios" || token == "ipados" || token == "android"
        }
    }

    /// Returns true when a synced device represents a controllable host rather than a controller-only / mobile node.
    public static func isControllableDevice(_ device: SyncedDeviceInfo) -> Bool {
        if device.controllable == false {
            return false
        }
        if let role = device.deviceRole?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           role == "controller" {
            return false
        }
        if isMobileOsVersion(device.osVersion) {
            return false
        }
        return true
    }

    /// Parses a concise OS badge label without leaving dangling punctuation such as `"iOS 27.2.1 ("`.
    public static func parseOsBadge(_ osVersion: String?) -> String? {
        guard let raw = osVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        if lower.contains("windows") || lower.contains("win32") { return "Windows" }
        if lower.contains("darwin") || lower.contains("macos") || lower.contains("os x") { return "macOS" }
        if lower.contains("ipados") { return "iPadOS" }
        if isMobileOsVersion(raw) {
            return lower.contains("android") ? "Android" : "iOS"
        }
        if lower.contains("ubuntu") { return "Ubuntu" }
        if lower.contains("linux") || lower.contains("debian") { return "Linux" }
        let beforeParen = raw.split(separator: "(", maxSplits: 1).first.map(String.init) ?? raw
        let cleaned = beforeParen.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return cleaned.count > 12 ? String(cleaned.prefix(12)).trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
    }

    public static func normalizeDeviceName(_ rawName: String?) throws -> String {
        guard let rawName else {
            throw RemoteDeskError.validationError("请输入 1 到 40 个字符的设备名称。")
        }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.count > maxDeviceNameLength || DeviceProfile.containsControlCharacter(trimmed) {
            throw RemoteDeskError.validationError("请输入 1 到 40 个字符的设备名称（不能包含控制字符）。")
        }
        return trimmed
    }

    public static func getEffectiveLocalDeviceName(configuredLocalName: String?, osHostName: String?) -> String {
        if let configured = configuredLocalName?.trimmingCharacters(in: .whitespacesAndNewlines), !configured.isEmpty {
            return configured
        }
        if let os = osHostName?.trimmingCharacters(in: .whitespacesAndNewlines), !os.isEmpty {
            return os
        }
        return "本机"
    }

    public static func resolveSyncedDeviceDisplayName(
        device: SyncedDeviceInfo,
        aliases: [String: String]?,
        localDeviceKey: String,
        configuredLocalName: String?
    ) -> String {
        if !localDeviceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
           device.deviceKey.caseInsensitiveCompare(localDeviceKey) == .orderedSame,
           let configured = configuredLocalName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configured.isEmpty {
            return configured
        }

        if let aliases {
            if let direct = aliases[device.deviceKey]?.trimmingCharacters(in: .whitespacesAndNewlines), !direct.isEmpty {
                return direct
            }
            if let matched = aliases.first(where: { $0.key.caseInsensitiveCompare(device.deviceKey) == .orderedSame })?
                .value.trimmingCharacters(in: .whitespacesAndNewlines),
               !matched.isEmpty {
                return matched
            }
        }

        return device.name
    }

    public static func isLocalHostAddress(
        _ hostAddress: String?,
        localVirtualIpv4: String?,
        localLanIpv4s: [String]?,
        localLanIpv6s: [String]?,
        localHostName: String?
    ) -> Bool {
        guard let raw = hostAddress?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        if raw.caseInsensitiveCompare("localhost") == .orderedSame ||
           raw == "127.0.0.1" || raw == "::1" || raw.hasPrefix("127.") {
            return true
        }
        if let v4 = localVirtualIpv4?.trimmingCharacters(in: .whitespacesAndNewlines), !v4.isEmpty,
           raw.caseInsensitiveCompare(v4) == .orderedSame {
            return true
        }
        if let hn = localHostName?.trimmingCharacters(in: .whitespacesAndNewlines), !hn.isEmpty,
           raw.caseInsensitiveCompare(hn) == .orderedSame {
            return true
        }
        if let lan4 = localLanIpv4s, lan4.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(raw) == .orderedSame }) {
            return true
        }
        if let lan6 = localLanIpv6s, lan6.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(raw) == .orderedSame }) {
            return true
        }
        return false
    }

    public static func isLocalPeer(
        _ peer: EasyTierPeerInfo,
        localVirtualIpv4: String?,
        assignedVirtualIpv4: String?,
        localHostName: String?
    ) -> Bool {
        if peer.isSelf { return true }

        let peerIp = peer.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines)
        if !peerIp.isEmpty {
            if let v4 = localVirtualIpv4?.trimmingCharacters(in: .whitespacesAndNewlines), !v4.isEmpty,
               peerIp.caseInsensitiveCompare(v4) == .orderedSame {
                return true
            }
            if let av4 = assignedVirtualIpv4?.trimmingCharacters(in: .whitespacesAndNewlines), !av4.isEmpty,
               peerIp.caseInsensitiveCompare(av4) == .orderedSame {
                return true
            }
        }

        if peer.latencyMs == nil &&
           peer.protocolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let localHostName, !localHostName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           peer.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
               .caseInsensitiveCompare(EasyTierPeerHelpers.sanitizeHostname(localHostName)) == .orderedSame {
            return true
        }

        return false
    }

    public static func classifyPeer(
        _ peer: EasyTierPeerInfo,
        isSelf: Bool,
        syncedDevices: [SyncedDeviceInfo],
        localDevices: [DeviceProfile]
    ) -> PeerClassification {
        if isSelf { return PeerClassification(state: .isSelf) }
        if EasyTierPeerHelpers.isRelayOnlyPeer(peer) { return PeerClassification(state: .relayOnly) }

        let peerIp = peer.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines)
        if peerIp.isEmpty { return PeerClassification(state: .waitingIp) }

        for synced in syncedDevices {
            let sv = synced.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines)
            let sl = synced.lanIpv4?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if (!sv.isEmpty && sv.caseInsensitiveCompare(peerIp) == .orderedSame) ||
               (!sl.isEmpty && sl.caseInsensitiveCompare(peerIp) == .orderedSame) {
                return PeerClassification(state: .alreadySynced, existingDeviceUniqueKey: "cloud:\(synced.id)", existingDeviceName: synced.name)
            }
        }

        for local in localDevices {
            if local.hostAddress.caseInsensitiveCompare(peerIp) == .orderedSame {
                return PeerClassification(state: .alreadyLocal, existingDeviceUniqueKey: "local:\(local.name):\(local.hostAddress)", existingDeviceName: local.name)
            }
        }

        return PeerClassification(state: .canAdd)
    }
}
