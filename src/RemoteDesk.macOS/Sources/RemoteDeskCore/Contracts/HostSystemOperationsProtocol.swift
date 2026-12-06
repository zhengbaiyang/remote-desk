import Foundation
import Darwin

/// Shared contract implemented by `macos-agent` (`MacHostSystemOperations`) and consumed by
/// `AgentPeerServer` and `RemoteDeskApp` so both targets can develop independently.
public protocol HostSystemOperationsProtocol: AnyObject, Sendable {
    func getClipboard() async -> AgentClipboardDto
    func setClipboard(_ request: AgentClipboardSetRequestDto) async -> AgentClipboardSetResponseDto
    func resolveUploadDirectory() async -> URL
    func getDisplayState() async -> AgentDisplayStateDto
    func applyDisplayMode(_ request: AgentDisplayApplyRequestDto) async -> AgentDisplayApplyResultDto
    func restoreDisplayMode() async -> AgentDisplayApplyResultDto
    func setPrivacyScreen(enabled: Bool) async -> AgentPrivacyResultDto
    func executePowerAction(_ action: String) async -> AgentPowerResultDto
    func detectGpuEncoders() -> [GpuEncoderInfo]
    func checkPermissions() -> MacPermissionStatus
    func cleanupOnStop() async
}

public extension HostSystemOperationsProtocol {
    func createPeerFeatureHandlers(onSessionEnded: (@Sendable (String) async -> Void)? = nil) -> AgentPeerFeatureHandlers {
        AgentPeerFeatureHandlers(
            getClipboard: { [weak self] in
                guard let self else {
                    return AgentClipboardDto(sequence: 0, kind: "empty")
                }
                return await self.getClipboard()
            },
            setClipboard: { [weak self] req in
                guard let self else {
                    return AgentClipboardSetResponseDto(ok: false, error: "UNAVAILABLE", message: "宿主服务不可用。")
                }
                return await self.setClipboard(req)
            },
            resolveUploadDirectory: { [weak self] in
                guard let self else {
                    return AgentIpcConstants.getDefaultDownloadsReceiveDirectory()
                }
                return await self.resolveUploadDirectory()
            },
            getDisplayState: { [weak self] in
                guard let self else {
                    return AgentDisplayStateDto(
                        current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60),
                        supported: [],
                        overrideActive: false
                    )
                }
                return await self.getDisplayState()
            },
            applyDisplayMode: { [weak self] req in
                guard let self else {
                    return AgentDisplayApplyResultDto(ok: false, changed: false, error: "UNAVAILABLE", message: "宿主服务不可用。")
                }
                return await self.applyDisplayMode(req)
            },
            restoreDisplayMode: { [weak self] in
                guard let self else {
                    return AgentDisplayApplyResultDto(ok: false, changed: false, error: "UNAVAILABLE", message: "宿主服务不可用。")
                }
                return await self.restoreDisplayMode()
            },
            setPrivacyScreen: { [weak self] enabled in
                guard let self else {
                    return AgentPrivacyResultDto(ok: false, enabled: false, error: "UNAVAILABLE", message: "宿主服务不可用。")
                }
                return await self.setPrivacyScreen(enabled: enabled)
            },
            executePowerAction: { [weak self] action in
                guard let self else {
                    return AgentPowerResultDto(ok: false, action: action, error: "UNAVAILABLE", message: "宿主服务不可用。")
                }
                return await self.executePowerAction(action)
            },
            onSessionEnded: onSessionEnded
        )
    }
}

/// Cross-module macOS local network interface helper using POSIX `getifaddrs`.
public enum HostNetworkInfoProvider {
    private static let virtualOrProxyPrefixes = [
        "lo", "utun", "tun", "tap", "wg", "awdl", "llw", "bridge", "ap",
        "docker", "br-", "veth", "virbr", "cni", "flannel", "podman", "anpi", "gif", "stf",
    ]

    public static func isVirtualOrProxyInterface(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        for prefix in virtualOrProxyPrefixes {
            if lower.hasPrefix(prefix) { return true }
        }
        return false
    }

    public static func getLocalNetworkInfo() -> LocalNetworkInfo {
        let hostName = ProcessInfo.processInfo.hostName
        var ipv4List: [String] = []
        var ipv6List: [String] = []
        var seenV4 = Set<String>()
        var seenV6 = Set<String>()

        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr {
            defer { freeifaddrs(first) }
            var current: UnsafeMutablePointer<ifaddrs>? = first
            while let ptr = current {
                let ifa = ptr.pointee
                let flags = Int32(ifa.ifa_flags)
                let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                let isLoopback = (flags & IFF_LOOPBACK) != 0
                let ifName = String(cString: ifa.ifa_name)

                if isUp && !isLoopback && !isVirtualOrProxyInterface(ifName), let addrPtr = ifa.ifa_addr {
                    let family = Int32(addrPtr.pointee.sa_family)
                    if family == AF_INET {
                        var addr = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        if let cStr = inet_ntop(AF_INET, &addr, &buf, socklen_t(buf.count)) {
                            let ip = String(cString: cStr)
                            if isValidLanIpv4(ip) && seenV4.insert(ip).inserted {
                                ipv4List.append(ip)
                            }
                        }
                    } else if family == AF_INET6 {
                        var addr = addrPtr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                        if let cStr = inet_ntop(AF_INET6, &addr, &buf, socklen_t(buf.count)) {
                            let ip = String(cString: cStr)
                            if isValidLanIpv6(ip) && seenV6.insert(ip.lowercased()).inserted {
                                ipv6List.append(ip)
                            }
                        }
                    }
                }
                current = ifa.ifa_next
            }
        }

        return LocalNetworkInfo(hostName: hostName, ipv4Addresses: ipv4List, ipv6Addresses: ipv6List)
    }

    public static func isValidLanIpv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 127 || parts[0] == 0 { return false }
        if parts == [255, 255, 255, 255] { return false }
        // Skip APIPA (169.254.0.0/16) and Fake-IP / RFC 2544 (198.18.0.0/15)
        if parts[0] == 169 && parts[1] == 254 { return false }
        if parts[0] == 198 && (parts[1] == 18 || parts[1] == 19) { return false }
        return true
    }

    public static func isValidLanIpv6(_ ip: String) -> Bool {
        let lower = ip.lowercased()
        if lower == "::" || lower == "::1" { return false }
        if lower.hasPrefix("fe80:") || lower.hasPrefix("ff") || lower.hasPrefix("fec0:") { return false }
        return true
    }
}
