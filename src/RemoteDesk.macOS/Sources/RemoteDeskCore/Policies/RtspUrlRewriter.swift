import Foundation

/// Rewrites RTSP session URLs returned by Sunshine `/launch` or `/resume` so StreamCore
/// connects through the local EasyTier no-tun `[[port_forward]]` endpoint (`127.0.0.1`).
public enum RtspUrlRewriter {
    public static let defaultTunnelHost = "127.0.0.1"

    /// Replaces the host portion of `urlString` with `targetHost` while preserving scheme,
    /// userinfo, port, path, query, and fragment.
    public static func rewriteHost(_ urlString: String, to targetHost: String = defaultTunnelHost) -> String {
        let trimmedUrl = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return trimmedUrl }

        let cleanTarget = normalizeHostToken(targetHost)
        guard !cleanTarget.isEmpty else { return trimmedUrl }

        guard var comps = URLComponents(string: trimmedUrl),
              let existingHost = comps.host, !existingHost.isEmpty else {
            return trimmedUrl
        }

        if cleanTarget.contains(":") {
            // URLComponents.host requires IPv6 literals unbracketed on newer SDKs, or bracketed in encodedHost;
            // reconstruct authority cleanly to stay consistent across macOS 13+ and iOS 16+.
            comps.host = cleanTarget
            if let str = comps.string, str.contains("[\(cleanTarget)]") {
                return str
            }
            return replaceHostInAuthority(urlString: trimmedUrl, newHost: "[\(cleanTarget)]")
        }

        comps.host = cleanTarget
        return comps.string ?? trimmedUrl
    }

    /// Extracts the explicit numeric port from an RTSP/RTSPENC session URL, if present.
    public static func extractPort(_ urlString: String) -> Int? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let port = URLComponents(string: trimmed)?.port, (1...65535).contains(port) {
            return port
        }
        guard let schemeEnd = trimmed.range(of: "://") else { return nil }
        let afterScheme = trimmed[schemeEnd.upperBound...]
        let pathStart = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        let authority = afterScheme[..<pathStart]
        let hostStart = authority.lastIndex(of: "@").map { authority.index(after: $0) } ?? authority.startIndex
        let hostAndPort = authority[hostStart...]
        let portSlice: Substring
        if hostAndPort.hasPrefix("["), let closeBracket = hostAndPort.firstIndex(of: "]") {
            let afterBracket = hostAndPort[hostAndPort.index(after: closeBracket)...]
            guard afterBracket.hasPrefix(":") else { return nil }
            portSlice = afterBracket.dropFirst()
        } else if let colonIdx = hostAndPort.lastIndex(of: ":") {
            portSlice = hostAndPort[hostAndPort.index(after: colonIdx)...]
        } else {
            return nil
        }
        guard let port = Int(portSlice), (1...65535).contains(port) else { return nil }
        return port
    }

    /// Convenience helper returning a copy of `GameStreamLaunchResult` with `sessionUrl` rewritten to `targetHost`.
    public static func rewriteLaunchResult(
        _ launch: GameStreamLaunchResult,
        to targetHost: String = defaultTunnelHost
    ) -> GameStreamLaunchResult {
        GameStreamLaunchResult(
            sessionUrl: rewriteHost(launch.sessionUrl, to: targetHost),
            remoteInputAesKey: launch.remoteInputAesKey,
            remoteInputAesIv: launch.remoteInputAesIv
        )
    }

    private static func normalizeHostToken(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count > 2 {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func replaceHostInAuthority(urlString: String, newHost: String) -> String {
        guard let schemeEnd = urlString.range(of: "://") else { return urlString }
        let afterScheme = schemeEnd.upperBound
        let pathStart = urlString[afterScheme...].firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? urlString.endIndex
        let authority = urlString[afterScheme..<pathStart]

        let hostStart: String.Index
        if let atIdx = authority.lastIndex(of: "@") {
            hostStart = authority.index(after: atIdx)
        } else {
            hostStart = authority.startIndex
        }

        let hostAndPort = authority[hostStart..<authority.endIndex]
        let portSuffix: Substring
        if hostAndPort.hasPrefix("["), let closeBracket = hostAndPort.firstIndex(of: "]") {
            portSuffix = hostAndPort[hostAndPort.index(after: closeBracket)..<hostAndPort.endIndex]
        } else if let colonIdx = hostAndPort.lastIndex(of: ":") {
            portSuffix = hostAndPort[colonIdx..<hostAndPort.endIndex]
        } else {
            portSuffix = ""
        }

        return String(urlString[..<hostStart]) + newHost + String(portSuffix) + String(urlString[pathStart...])
    }
}
