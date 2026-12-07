import Foundation
import Darwin
import RemoteDeskCore

/// Non-blocking iOS local interface collector using POSIX `getifaddrs` without calling
/// `ProcessInfo.processInfo.hostName`.
///
/// Why this exists:
/// On iOS 14+, `ProcessInfo.processInfo.hostName` performs a synchronous mDNS (`<name>.local`)
/// lookup via `mDNSResponder`, which both blocks the calling thread and immediately triggers
/// the iOS Local Network permission alert. Calling it during app startup on the main thread
/// stalls first-frame presentation (white launch screen) and defers the permission alert until
/// the user swipes away.
///
/// `getifaddrs` reads only the kernel's local interface table without sending LAN/mDNS packets
/// and therefore never triggers Local Network authorization or blocks UI rendering.
public enum IOSLocalNetworkProbe {
    public static func collectLocalNetworkInfo(hostName: String) -> LocalNetworkInfo {
        let resolvedHost = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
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

                if isUp && !isLoopback && !HostNetworkInfoProvider.isVirtualOrProxyInterface(ifName),
                   let addrPtr = ifa.ifa_addr {
                    let family = Int32(addrPtr.pointee.sa_family)
                    if family == AF_INET {
                        var addr = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                            $0.pointee.sin_addr
                        }
                        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        if let cStr = inet_ntop(AF_INET, &addr, &buf, socklen_t(buf.count)) {
                            let ip = String(cString: cStr)
                            if HostNetworkInfoProvider.isValidLanIpv4(ip) && seenV4.insert(ip).inserted {
                                ipv4List.append(ip)
                            }
                        }
                    } else if family == AF_INET6 {
                        var addr = addrPtr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                            $0.pointee.sin6_addr
                        }
                        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                        if let cStr = inet_ntop(AF_INET6, &addr, &buf, socklen_t(buf.count)) {
                            let ip = String(cString: cStr)
                            if HostNetworkInfoProvider.isValidLanIpv6(ip) && seenV6.insert(ip.lowercased()).inserted {
                                ipv6List.append(ip)
                            }
                        }
                    }
                }
                current = ifa.ifa_next
            }
        }

        return LocalNetworkInfo(
            hostName: resolvedHost.isEmpty ? "iPhone" : resolvedHost,
            ipv4Addresses: ipv4List,
            ipv6Addresses: ipv6List
        )
    }
}
