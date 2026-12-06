package com.remotedesk.android.models

import kotlinx.serialization.Serializable
import java.net.Inet6Address
import java.net.InetAddress

@Serializable
data class DeviceProfile(
    val name: String,
    val hostAddress: String,
    val stream: StreamOptions = StreamOptions.fromPreset(StreamQualityPreset.High2K),
    val streamAppName: String = DEFAULT_STREAM_APP_NAME,
) {
    val supportsStream: Boolean
        get() = hostAddress.isNotEmpty()

    companion object {
        const val DEFAULT_STREAM_APP_NAME: String = "Desktop"

        fun create(
            name: String,
            hostAddress: String,
            stream: StreamOptions? = null,
            streamAppName: String? = null,
        ): DeviceProfile {
            val trimmedName = name.trim()
            if (trimmedName.isEmpty() || trimmedName.length > 40 || containsControlCharacter(trimmedName)) {
                throw RemoteDeskException.ValidationError("请输入 1 到 40 个字符的电脑名称。")
            }
            val normalizedHost = validateHostAddress(hostAddress)
            val normalizedStream = (stream ?: StreamOptions.fromPreset(StreamQualityPreset.High2K)).validate()
            val normalizedAppName = normalizeStreamAppName(streamAppName)
            return DeviceProfile(
                name = trimmedName,
                hostAddress = normalizedHost,
                stream = normalizedStream,
                streamAppName = normalizedAppName,
            )
        }

        fun validateHostAddress(hostAddress: String?): String {
            if (hostAddress == null) {
                throw RemoteDeskException.ValidationError("请输入有效的主机 IP 地址或域名。")
            }
            if (containsControlCharacter(hostAddress)) {
                throw RemoteDeskException.ValidationError("主机地址不能包含控制字符。")
            }
            val trimmed = hostAddress.trim()
            if (trimmed.isEmpty() || trimmed.length > 253) {
                throw RemoteDeskException.ValidationError("请输入有效的主机 IP 地址或域名。")
            }
            if (trimmed.startsWith("-") || trimmed.any { it.isWhitespace() }) {
                throw RemoteDeskException.ValidationError("主机地址不能包含空白字符或以连字符开头。")
            }
            if (isValidIPv4(trimmed) || isValidIPv6(trimmed) || isValidHostname(trimmed)) {
                return trimmed
            }
            throw RemoteDeskException.ValidationError("请输入有效的 IPv4、IPv6 或主机名（禁止包含特殊字符）。")
        }

        fun normalizeStreamAppName(streamAppName: String?): String {
            if (streamAppName == null) {
                return DEFAULT_STREAM_APP_NAME
            }
            if (containsControlCharacter(streamAppName)) {
                throw RemoteDeskException.ValidationError("串流应用名称不能包含控制字符。")
            }
            val trimmed = streamAppName.trim()
            if (trimmed.isEmpty() || trimmed.length > 64 || trimmed.startsWith("-")) {
                throw RemoteDeskException.ValidationError("串流应用名称需为 1 到 64 个字符，且不能以连字符开头。")
            }
            return trimmed
        }

        fun formatHostForUri(host: String): String {
            val validated = validateHostAddress(host)
            return if (validated.contains(":")) "[$validated]" else validated
        }

        fun containsControlCharacter(value: String): Boolean {
            for (ch in value) {
                val code = ch.code
                if (code < 0x20 || (code in 0x7F..0x9F)) {
                    return true
                }
            }
            return false
        }

        fun isValidIPv4(value: String): Boolean {
            val parts = value.split('.')
            if (parts.size != 4) return false
            for (part in parts) {
                if (part.isEmpty() || part.length > 3) return false
                if (!part.all { it in '0'..'9' }) return false
                if (part.length > 1 && part[0] == '0') return false
                val num = part.toIntOrNull() ?: return false
                if (num < 0 || num > 255) return false
            }
            return true
        }

        fun isValidIPv6(value: String): Boolean {
            if (!value.contains(':')) return false
            if (value.contains('%')) return false
            for (ch in value) {
                val isHex = ch in '0'..'9' || ch in 'A'..'F' || ch in 'a'..'f'
                if (!isHex && ch != ':' && ch != '.') {
                    return false
                }
            }
            return try {
                // Only numeric IPv6 characters reach here, so getByName never triggers DNS.
                InetAddress.getByName(value) is Inet6Address
            } catch (_: Exception) {
                false
            }
        }

        fun isValidHostname(value: String): Boolean {
            if (value.isEmpty() || value.startsWith(".") || value.endsWith(".")) return false
            val labels = value.split('.')
            if (labels.isEmpty()) return false

            var allNumeric = true
            for (label in labels) {
                if (label.isEmpty() || label.length > 63) return false
                if (!isAsciiLetterOrDigit(label.first()) || !isAsciiLetterOrDigit(label.last())) return false
                for (ch in label) {
                    if (!isAsciiLetterOrDigit(ch) && ch != '-') {
                        return false
                    }
                    if (!isAsciiDigit(ch)) {
                        allNumeric = false
                    }
                }
            }
            if (allNumeric) return false
            if (labels.size > 1 && labels.last().all { isAsciiDigit(it) }) return false
            return true
        }

        private fun isAsciiDigit(ch: Char): Boolean = ch in '0'..'9'

        private fun isAsciiLetterOrDigit(ch: Char): Boolean =
            ch in '0'..'9' || ch in 'A'..'Z' || ch in 'a'..'z'
    }
}
