package com.remotedesk.android.models

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import java.net.URI

@Serializable
data class EasyTierConfig(
    val enabled: Boolean = false,
    val networkName: String = "",
    val networkSecret: String = "",
    val virtualIpv4: String? = null,
    val autoAssignIpv4: Boolean = true,
    val peerUrl: String = "",
    val fallbackPeerUrl: String? = null,
    val enableRelayFallback: Boolean = true,
    val autoStartWithApp: Boolean = false,
) {
    fun getEffectivePeerUrls(): List<String> {
        val urls = mutableListOf<String>()
        val primary = peerUrl.trim()
        if (primary.isNotEmpty()) {
            urls.add(primary)
        }
        val fb = fallbackPeerUrl?.trim()
        if (!fb.isNullOrEmpty() && urls.none { it.equals(fb, ignoreCase = true) }) {
            urls.add(fb)
        }
        return urls
    }

    companion object {
        private const val MAX_TOKEN_LENGTH = 128
        private const val MAX_PEER_URL_LENGTH = 256
        private val ALLOWED_PEER_SCHEMES = setOf("tcp", "udp", "wg", "ws", "wss")
        private val FORBIDDEN_TOKEN_CHARS = setOf(
            '&', '|', ';', '<', '>', '$', '`', '"', '\'', '\\',
            '%', '^', '(', ')', '{', '}', '[', ']', '*', '?', '!',
        )
        private val FORBIDDEN_URL_CHARS = setOf(
            '&', '|', ';', '<', '>', '$', '`', '"', '\'', '\\',
            '%', '^', '(', ')', '{', '}', '*', '?', '!',
        )

        fun validate(config: EasyTierConfig): EasyTierConfig {
            val name = validateNetworkToken(config.networkName)
            val secret = validateNetworkToken(config.networkSecret)
            val peer = validatePeerUrl(config.peerUrl)
            var fallback: String? = null
            val rawFallback = config.fallbackPeerUrl
            if (!rawFallback.isNullOrEmpty()) {
                val validatedFallback = validatePeerUrl(rawFallback)
                if (!validatedFallback.equals(peer, ignoreCase = true)) {
                    fallback = validatedFallback
                }
            }

            var v4 = config.virtualIpv4
            if (!config.autoAssignIpv4 && !v4.isNullOrEmpty()) {
                v4 = validateVirtualIpv4(v4)
            }

            return config.copy(
                networkName = name,
                networkSecret = secret,
                virtualIpv4 = v4,
                peerUrl = peer,
                fallbackPeerUrl = fallback,
            )
        }

        fun validateNetworkToken(value: String?): String {
            if (value.isNullOrEmpty()) {
                throw RemoteDeskException.ValidationError("组网名称或密钥不能为空。")
            }
            if (value.length > MAX_TOKEN_LENGTH) {
                throw RemoteDeskException.ValidationError("组网参数长度不能超过 $MAX_TOKEN_LENGTH 个字符。")
            }
            if (value.startsWith("-")) {
                throw RemoteDeskException.ValidationError("组网参数不能以连字符 '-' 开头。")
            }
            if (DeviceProfile.containsControlCharacter(value) || value.any { it.isWhitespace() }) {
                throw RemoteDeskException.ValidationError("组网参数不能包含控制字符或空白字符。")
            }
            for (ch in value) {
                if (ch in FORBIDDEN_TOKEN_CHARS) {
                    throw RemoteDeskException.ValidationError("组网参数包含不允许的特殊字符 '$ch'。")
                }
            }
            return value
        }

        fun validatePeerUrl(url: String?): String {
            if (url.isNullOrEmpty()) return ""
            if (url.length > MAX_PEER_URL_LENGTH) {
                throw RemoteDeskException.ValidationError("节点地址长度不能超过 $MAX_PEER_URL_LENGTH 个字符。")
            }
            if (url.startsWith("-")) {
                throw RemoteDeskException.ValidationError("节点地址不能以连字符 '-' 开头。")
            }
            if (DeviceProfile.containsControlCharacter(url) || url.any { it.isWhitespace() }) {
                throw RemoteDeskException.ValidationError("节点地址不能包含控制字符或空白字符。")
            }
            for (ch in url) {
                if (ch in FORBIDDEN_URL_CHARS) {
                    throw RemoteDeskException.ValidationError("节点地址包含不允许的特殊字符 '$ch'。")
                }
            }

            val uri = try {
                URI(url)
            } catch (_: Exception) {
                throw RemoteDeskException.ValidationError("请输入有效的 EasyTier 节点地址（支持 tcp、udp、wg、ws、wss）。")
            }

            val scheme = uri.scheme?.lowercase()
            if (scheme == null || scheme !in ALLOWED_PEER_SCHEMES) {
                throw RemoteDeskException.ValidationError("请输入有效的 EasyTier 节点地址（支持 tcp、udp、wg、ws、wss）。")
            }
            if (uri.userInfo != null || uri.query != null || uri.fragment != null) {
                throw RemoteDeskException.ValidationError("节点地址不能包含用户信息、查询参数或片段。")
            }

            val rawHost = uri.host?.trim()
            if (rawHost.isNullOrEmpty()) {
                throw RemoteDeskException.ValidationError("节点地址的主机名或 IP 无效。")
            }
            val host = if (rawHost.startsWith("[") && rawHost.endsWith("]") && rawHost.length > 2) {
                rawHost.substring(1, rawHost.length - 1)
            } else {
                rawHost
            }
            if (host.startsWith("-")) {
                throw RemoteDeskException.ValidationError("节点地址的主机名或 IP 无效。")
            }

            val isHostValid = DeviceProfile.isValidIPv4(host) ||
                DeviceProfile.isValidIPv6(host) ||
                DeviceProfile.isValidHostname(host)
            if (!isHostValid) {
                throw RemoteDeskException.ValidationError("节点地址的主机名或 IP 无效。")
            }

            val port = uri.port
            val isWs = scheme == "ws" || scheme == "wss"
            if (isWs) {
                if (port != -1 && (port <= 0 || port > 65535)) {
                    throw RemoteDeskException.ValidationError("节点地址端口号无效（需在 1-65535 之间）。")
                }
            } else {
                if (port < 1 || port > 65535) {
                    throw RemoteDeskException.ValidationError("节点地址必须包含有效的端口号（1-65535）。")
                }
                val path = uri.path ?: ""
                if (path.isNotEmpty() && path != "/") {
                    throw RemoteDeskException.ValidationError("tcp/udp/wg 节点地址不能包含路径。")
                }
            }
            return url
        }

        fun validateVirtualIpv4(value: String?): String {
            if (value.isNullOrEmpty()) {
                throw RemoteDeskException.ValidationError("虚拟 IPv4 地址不能为空。")
            }
            if (value.startsWith("-")) {
                throw RemoteDeskException.ValidationError("虚拟 IPv4 地址不能以连字符 '-' 开头。")
            }
            if (DeviceProfile.containsControlCharacter(value) || value.any { it.isWhitespace() }) {
                throw RemoteDeskException.ValidationError("虚拟 IPv4 地址不能包含控制字符或空白字符。")
            }
            for (ch in value) {
                if (ch in FORBIDDEN_TOKEN_CHARS) {
                    throw RemoteDeskException.ValidationError("虚拟 IPv4 地址包含不允许的特殊字符 '$ch'。")
                }
            }

            val parts = value.split('/')
            if (parts.size > 2) {
                throw RemoteDeskException.ValidationError("虚拟 IPv4 地址格式无效。")
            }
            val ipPart = parts[0]
            if (parts.size == 2) {
                val cidr = parts[1]
                if (cidr.isEmpty() || cidr.length > 2 || !cidr.all { it in '0'..'9' } || (cidr.length > 1 && cidr[0] == '0')) {
                    throw RemoteDeskException.ValidationError("虚拟 IPv4 子网掩码前缀长度必须在 8 到 30 之间（如 /24）。")
                }
                val prefix = cidr.toIntOrNull()
                if (prefix == null || prefix < 8 || prefix > 30) {
                    throw RemoteDeskException.ValidationError("虚拟 IPv4 子网掩码前缀长度必须在 8 到 30 之间（如 /24）。")
                }
            }

            if (!isValidStrictIpv4(ipPart)) {
                throw RemoteDeskException.ValidationError("请输入有效的虚拟 IPv4 地址（例如 10.126.126.1 或 10.126.126.1/24）。")
            }
            return value
        }

        private fun isValidStrictIpv4(value: String): Boolean {
            if (!DeviceProfile.isValidIPv4(value)) return false
            val octets = value.split('.').mapNotNull { it.toIntOrNull() }
            if (octets.size != 4) return false
            if (octets == listOf(0, 0, 0, 0) || octets[0] == 127 || octets == listOf(255, 255, 255, 255)) {
                return false
            }
            return true
        }
    }
}

@Serializable
data class EasyTierPeerInfo(
    val hostname: String,
    val virtualIpv4: String,
    val connectionType: String,
    val latencyMs: Double? = null,
    @SerialName("protocol")
    val protocolName: String = "",
    val isSelf: Boolean = false,
)

@Serializable
data class EasyTierStatus(
    val installed: Boolean,
    val running: Boolean,
    val coreExecutablePath: String? = null,
    val virtualIpv4: String? = null,
    val networkName: String? = null,
    val peerUrl: String? = null,
    val peers: List<EasyTierPeerInfo> = emptyList(),
    val detailMessage: String? = null,
    val needsElevationWarning: Boolean = false,
    val managedByService: Boolean = false,
)

data class EasyTierRunningInfo(
    val running: Boolean,
    val errorMessage: String? = null,
    val localVirtualIpv4: String? = null,
    val peers: List<EasyTierPeerInfo> = emptyList(),
)

object EasyTierPeerHelpers {
    const val CONNECTION_TYPE_SELF = "本机"
    const val CONNECTION_TYPE_P2P = "直连 (P2P)"
    const val CONNECTION_TYPE_RELAY = "中继 (Relay)"
    const val CONNECTION_TYPE_UNKNOWN = "未知"

    private const val FALLBACK_HOSTNAME = "remotedesk-node"
    private const val MAX_HOSTNAME_LENGTH = 63
    private val jsonParser = Json { ignoreUnknownKeys = true }

    fun isRelayOnlyPeer(peer: EasyTierPeerInfo): Boolean {
        if (peer.isSelf || peer.virtualIpv4.trim().isNotEmpty()) {
            return false
        }
        return peer.hostname.contains("relay", ignoreCase = true) ||
            peer.hostname.contains("server", ignoreCase = true)
    }

    fun sanitizeHostname(rawHostname: String?): String {
        val trimmed = rawHostname?.trim()
        if (trimmed.isNullOrEmpty()) return FALLBACK_HOSTNAME

        val sb = StringBuilder()
        var prevDash = false
        for (ch in trimmed) {
            val isAsciiAlnum = ch in '0'..'9' || ch in 'A'..'Z' || ch in 'a'..'z'
            if (isAsciiAlnum || ch == '_' || ch == '.') {
                sb.append(ch)
                prevDash = false
            } else if (ch == '-' || ch.isWhitespace()) {
                if (sb.isNotEmpty() && !prevDash) {
                    sb.append('-')
                    prevDash = true
                }
            }
            if (sb.length >= MAX_HOSTNAME_LENGTH) break
        }
        val cleaned = sb.toString().trim('-', '.')
        if (cleaned.isEmpty() || cleaned.startsWith("-")) {
            return FALLBACK_HOSTNAME
        }
        return cleaned
    }

    fun parsePeersJson(json: String): List<EasyTierPeerInfo> {
        val element = try {
            jsonParser.parseToJsonElement(json)
        } catch (_: Exception) {
            return emptyList()
        }
        val items: List<JsonObject> = when (element) {
            is JsonArray -> element.mapNotNull { it as? JsonObject }
            is JsonObject -> (element["peers"] as? JsonArray)?.mapNotNull { it as? JsonObject } ?: return emptyList()
            else -> return emptyList()
        }
        return items.map { item ->
            val hostname = normalizeDashString(
                item.str("hostname") ?: item.str("host_name") ?: item.str("name"),
            )
            val rawIpv4 = normalizeDashString(
                item.str("ipv4") ?: item.str("virtual_ipv4") ?: item.str("virtualIpv4"),
            )
            val virtualIpv4 = stripCidrSuffix(rawIpv4)
            val (connType, isSelf) = parseConnectionType(item)
            val latencyMs = parseLatencyMs(item)
            val proto = normalizeDashString(
                item.str("tunnel_proto") ?: item.str("protocol") ?: item.str("proto"),
            )
            EasyTierPeerInfo(
                hostname = hostname,
                virtualIpv4 = virtualIpv4,
                connectionType = connType,
                latencyMs = latencyMs,
                protocolName = proto,
                isSelf = isSelf,
            )
        }
    }

    private data class ConnSummary(
        val proto: String,
        val latencyMs: Double?,
        val isDirect: Boolean,
    )

    fun parseRunningInfoJson(json: String): EasyTierRunningInfo {
        val root = try {
            jsonParser.parseToJsonElement(json) as? JsonObject
        } catch (_: Exception) {
            null
        } ?: return EasyTierRunningInfo(running = false)

        val running = root["running"]?.jsonPrimitive?.booleanOrNull ?: true
        val errorMsg = root.str("error_msg")?.trim()?.takeIf { it.isNotEmpty() }

        val peers = mutableListOf<EasyTierPeerInfo>()
        var localVirtualIpv4: String? = null

        val myNode = root["my_node_info"] as? JsonObject
        if (myNode != null) {
            val selfIp = stripCidrSuffix(decodeEasyTierIpv4(myNode["virtual_ipv4"]))
            if (selfIp.isNotEmpty()) {
                localVirtualIpv4 = selfIp
            }
            val selfHost = normalizeDashString(myNode.str("hostname") ?: myNode.str("host_name"))
            if (selfHost.isNotEmpty() || selfIp.isNotEmpty()) {
                peers.add(
                    EasyTierPeerInfo(
                        hostname = selfHost.ifEmpty { "self" },
                        virtualIpv4 = selfIp,
                        connectionType = CONNECTION_TYPE_SELF,
                        latencyMs = null,
                        protocolName = "",
                        isSelf = true,
                    ),
                )
            }
        }

        val connInfoByPeerId = mutableMapOf<Long, ConnSummary>()
        val rawPeers = (root["peers"] as? JsonArray)?.mapNotNull { it as? JsonObject }
        if (rawPeers != null) {
            val looksFlat = rawPeers.firstOrNull()?.let { it.containsKey("ipv4") || it.containsKey("virtual_ipv4") } == true
            if (looksFlat) {
                val flatPeers = parsePeersJson(json)
                return EasyTierRunningInfo(
                    running = running,
                    errorMessage = errorMsg,
                    localVirtualIpv4 = localVirtualIpv4 ?: tryExtractLocalIpv4(flatPeers),
                    peers = flatPeers,
                )
            }
            for (peerObj in rawPeers) {
                val pid = parsePeerId(peerObj["peer_id"]) ?: continue
                val conns = (peerObj["conns"] as? JsonArray)?.mapNotNull { it as? JsonObject }.orEmpty()
                var bestProto = ""
                var bestLatency: Double? = null
                var hasDirect = false
                for (conn in conns) {
                    val tunnel = conn["tunnel"] as? JsonObject
                    val proto = normalizeDashString(tunnel?.str("tunnel_type") ?: conn.str("tunnel_proto"))
                    val stats = conn["stats"] as? JsonObject
                    val latUs = (stats?.get("latency_us") as? JsonPrimitive)?.doubleOrNull
                    val latMs = latUs?.div(1000.0) ?: parseLatencyMs(conn)
                    if (bestProto.isEmpty() && proto.isNotEmpty()) bestProto = proto
                    if (latMs != null && (bestLatency == null || latMs < bestLatency)) {
                        bestLatency = latMs
                        if (proto.isNotEmpty()) bestProto = proto
                    }
                    hasDirect = true
                }
                connInfoByPeerId[pid] = ConnSummary(bestProto, bestLatency, hasDirect)
            }
        }

        val routes = (root["routes"] as? JsonArray)?.mapNotNull { it as? JsonObject }
        if (routes != null) {
            for (route in routes) {
                val hostname = normalizeDashString(route.str("hostname"))
                val v4 = stripCidrSuffix(decodeEasyTierIpv4(route["ipv4_addr"] ?: route["virtual_ipv4"]))
                val cost = (route["cost"] as? JsonPrimitive)?.intOrNull ?: 0
                val pid = parsePeerId(route["peer_id"])
                val conn = pid?.let { connInfoByPeerId[it] }
                val connType = when {
                    cost == 1 || (conn?.isDirect == true && cost <= 1) -> CONNECTION_TYPE_P2P
                    cost > 1 -> CONNECTION_TYPE_RELAY
                    conn?.isDirect == true -> CONNECTION_TYPE_P2P
                    else -> CONNECTION_TYPE_RELAY
                }
                peers.add(
                    EasyTierPeerInfo(
                        hostname = hostname,
                        virtualIpv4 = v4,
                        connectionType = connType,
                        latencyMs = conn?.latencyMs,
                        protocolName = conn?.proto ?: "",
                        isSelf = false,
                    ),
                )
            }
        }

        return EasyTierRunningInfo(
            running = running,
            errorMessage = errorMsg,
            localVirtualIpv4 = localVirtualIpv4 ?: tryExtractLocalIpv4(peers),
            peers = peers,
        )
    }

    fun tryExtractLocalIpv4(peers: List<EasyTierPeerInfo>): String? {
        for (peer in peers) {
            if (!peer.isSelf) continue
            val ip = stripCidrSuffix(normalizeDashString(peer.virtualIpv4))
            if (ip.isNotEmpty()) return ip
        }
        return null
    }

    fun normalizeDashString(value: String?): String {
        if (value == null) return ""
        val trimmed = value.trim()
        return if (trimmed == "-") "" else trimmed
    }

    fun stripCidrSuffix(ipv4: String): String {
        if (ipv4.isEmpty()) return ""
        val slash = ipv4.indexOf('/')
        return if (slash >= 0) ipv4.substring(0, slash).trim() else ipv4
    }

    fun classifyCostString(text: String): Pair<String, Boolean> {
        if (text.isEmpty() || text == "-") return CONNECTION_TYPE_UNKNOWN to false
        if (text.equals("local", ignoreCase = true) ||
            text.equals("self", ignoreCase = true) ||
            text == CONNECTION_TYPE_SELF
        ) {
            return CONNECTION_TYPE_SELF to true
        }
        if (text.contains("p2p", ignoreCase = true) ||
            text.contains("direct", ignoreCase = true) ||
            text.contains("直连")
        ) {
            return CONNECTION_TYPE_P2P to false
        }
        if (text.contains("relay", ignoreCase = true) || text.contains("中继")) {
            return CONNECTION_TYPE_RELAY to false
        }
        val n = text.toIntOrNull()
        if (n != null) {
            return when {
                n == 0 -> CONNECTION_TYPE_SELF to true
                n == 1 -> CONNECTION_TYPE_P2P to false
                n > 1 -> CONNECTION_TYPE_RELAY to false
                else -> CONNECTION_TYPE_UNKNOWN to false
            }
        }
        return CONNECTION_TYPE_UNKNOWN to false
    }

    private fun parseConnectionType(item: JsonObject): Pair<String, Boolean> {
        if ((item["is_self"] as? JsonPrimitive)?.booleanOrNull == true) {
            return CONNECTION_TYPE_SELF to true
        }
        val costPrim = item["cost"] as? JsonPrimitive
        if (costPrim != null) {
            if (costPrim.isString) {
                return classifyCostString(costPrim.content.trim())
            }
            val costNum = costPrim.intOrNull
            if (costNum != null) {
                return when {
                    costNum == 0 -> CONNECTION_TYPE_SELF to true
                    costNum == 1 -> CONNECTION_TYPE_P2P to false
                    costNum > 1 -> CONNECTION_TYPE_RELAY to false
                    else -> CONNECTION_TYPE_UNKNOWN to false
                }
            }
        }
        val fallback = item.str("connection_type") ?: item.str("type")
        if (fallback != null) {
            return classifyCostString(fallback.trim())
        }
        return CONNECTION_TYPE_UNKNOWN to false
    }

    private fun parseLatencyMs(item: JsonObject): Double? {
        for (key in listOf("lat_ms", "latency_ms", "latencyMs")) {
            val prim = item[key] as? JsonPrimitive ?: continue
            if (!prim.isString) {
                val d = prim.doubleOrNull
                if (d != null && d.isFinite() && d >= 0.0) return d
                continue
            }
            var raw = prim.content.trim()
            if (raw.isEmpty() || raw == "-") return null
            if (raw.lowercase().endsWith("ms")) {
                raw = raw.dropLast(2).trim()
            }
            val parsed = raw.toDoubleOrNull()
            return if (parsed != null && parsed.isFinite() && parsed >= 0.0) parsed else null
        }
        return null
    }

    private fun parsePeerId(raw: JsonElement?): Long? {
        val prim = raw as? JsonPrimitive ?: return null
        return prim.longOrNull ?: prim.content.toLongOrNull()
    }

    private fun decodeEasyTierIpv4(raw: JsonElement?): String {
        if (raw is JsonPrimitive && raw.isString) {
            return normalizeDashString(raw.content)
        }
        if (raw is JsonObject) {
            val addrObj = (raw["address"] as? JsonObject) ?: raw
            val addrPrim = addrObj["addr"] as? JsonPrimitive ?: return ""
            if (addrPrim.isString) {
                return normalizeDashString(addrPrim.content)
            }
            val num = addrPrim.longOrNull
            if (num != null && num >= 0L) {
                return ipv4StringFromUInt32(num)
            }
        }
        return ""
    }

    private fun ipv4StringFromUInt32(value: Long): String {
        val a = (value ushr 24) and 0xFFL
        val b = (value ushr 16) and 0xFFL
        val c = (value ushr 8) and 0xFFL
        val d = value and 0xFFL
        return "$a.$b.$c.$d"
    }

    private fun JsonObject.str(key: String): String? {
        val prim = this[key] as? JsonPrimitive ?: return null
        return if (prim.isString) prim.content else null
    }
}
