package com.remotedesk.android.policies

import com.remotedesk.android.gamestream.GameStreamLaunchResult
import java.net.URI

object RtspUrlRewriter {
    const val DEFAULT_TUNNEL_HOST = "127.0.0.1"

    fun rewriteHost(urlString: String, targetHost: String = DEFAULT_TUNNEL_HOST): String {
        val trimmedUrl = urlString.trim()
        if (trimmedUrl.isEmpty()) return trimmedUrl

        val cleanTarget = normalizeHostToken(targetHost)
        if (cleanTarget.isEmpty()) return trimmedUrl

        val uri = try {
            URI(trimmedUrl)
        } catch (_: Exception) {
            return trimmedUrl
        }
        if (uri.scheme.isNullOrEmpty() || uri.host.isNullOrEmpty()) {
            return trimmedUrl
        }

        val formattedHost = if (cleanTarget.contains(":")) "[$cleanTarget]" else cleanTarget
        return replaceHostInAuthority(trimmedUrl, formattedHost)
    }

    fun rewriteLaunchResult(
        launch: GameStreamLaunchResult,
        targetHost: String = DEFAULT_TUNNEL_HOST,
    ): GameStreamLaunchResult = launch.copy(
        sessionUrl = rewriteHost(launch.sessionUrl, targetHost),
    )

    private fun normalizeHostToken(raw: String): String {
        var trimmed = raw.trim()
        if (trimmed.startsWith("[") && trimmed.endsWith("]") && trimmed.length > 2) {
            trimmed = trimmed.substring(1, trimmed.length - 1)
        }
        return trimmed
    }

    private fun replaceHostInAuthority(urlString: String, newHost: String): String {
        val schemeIdx = urlString.indexOf("://")
        if (schemeIdx < 0) return urlString
        val afterScheme = schemeIdx + 3
        var pathStart = urlString.length
        for (i in afterScheme until urlString.length) {
            val ch = urlString[i]
            if (ch == '/' || ch == '?' || ch == '#') {
                pathStart = i
                break
            }
        }
        val authority = urlString.substring(afterScheme, pathStart)
        val atIdx = authority.lastIndexOf('@')
        val hostStartInAuth = if (atIdx >= 0) atIdx + 1 else 0
        val hostAndPort = authority.substring(hostStartInAuth)

        val portSuffix = if (hostAndPort.startsWith("[")) {
            val closeBracket = hostAndPort.indexOf(']')
            if (closeBracket >= 0) hostAndPort.substring(closeBracket + 1) else ""
        } else {
            val colonIdx = hostAndPort.lastIndexOf(':')
            if (colonIdx >= 0) hostAndPort.substring(colonIdx) else ""
        }

        val prefix = urlString.substring(0, afterScheme + hostStartInAuth)
        val suffix = urlString.substring(pathStart)
        return prefix + newHost + portSuffix + suffix
    }
}
