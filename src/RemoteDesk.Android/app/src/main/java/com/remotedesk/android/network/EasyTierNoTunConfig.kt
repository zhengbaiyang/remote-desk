package com.remotedesk.android.network

import com.remotedesk.android.models.AccountMeshConfig
import com.remotedesk.android.models.DeviceProfile
import com.remotedesk.android.models.EasyTierConfig
import com.remotedesk.android.models.EasyTierPeerHelpers
import com.remotedesk.android.models.RemoteDeskException
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class EasyTierPortForwardProto(val wireValue: String) {
    @SerialName("tcp")
    TCP("tcp"),
    @SerialName("udp")
    UDP("udp"),
}

@Serializable
data class EasyTierPortForwardRule(
    val bindAddr: String,
    val dstAddr: String,
    val proto: EasyTierPortForwardProto,
) {
    companion object {
        fun forPort(
            localPort: Int,
            targetVirtualIp: String,
            targetPort: Int? = null,
            proto: EasyTierPortForwardProto,
            bindHost: String = EasyTierNoTunConfigBuilder.DEFAULT_BIND_HOST,
        ): EasyTierPortForwardRule {
            val cleanTarget = EasyTierPeerHelpers.stripCidrSuffix(targetVirtualIp).trim()
            val formattedTarget = if (cleanTarget.contains(":") && !cleanTarget.startsWith("[")) {
                "[$cleanTarget]"
            } else {
                cleanTarget
            }
            val cleanBind = bindHost.trim()
            val formattedBind = if (cleanBind.contains(":") && !cleanBind.startsWith("[")) {
                "[$cleanBind]"
            } else {
                cleanBind
            }
            val resolvedDstPort = targetPort ?: localPort
            return EasyTierPortForwardRule(
                bindAddr = "$formattedBind:$localPort",
                dstAddr = "$formattedTarget:$resolvedDstPort",
                proto = proto,
            )
        }
    }
}

@Serializable
data class EasyTierNoTunConfig(
    val instanceName: String = EasyTierNoTunConfigBuilder.DEFAULT_INSTANCE_NAME,
    val hostname: String = EasyTierNoTunConfigBuilder.DEFAULT_INSTANCE_NAME,
    val networkName: String,
    val networkSecret: String,
    val virtualIpv4: String? = null,
    val useDhcpFallback: Boolean = true,
    val peerUrls: List<String> = emptyList(),
    val portForwards: List<EasyTierPortForwardRule> = emptyList(),
    val enableEncryption: Boolean = true,
    val listeners: List<String> = emptyList(),
) {
    fun validated(): EasyTierNoTunConfig {
        val cleanInstance = EasyTierPeerHelpers.sanitizeHostname(instanceName)
        val cleanHostname = EasyTierPeerHelpers.sanitizeHostname(hostname)
        val cleanNetName = EasyTierConfig.validateNetworkToken(networkName)
        val cleanNetSecret = EasyTierConfig.validateNetworkToken(networkSecret)

        val normalizedPeers = mutableListOf<String>()
        val seenPeers = HashSet<String>()
        for (rawPeer in peerUrls) {
            val trimmed = rawPeer.trim()
            if (trimmed.isEmpty()) continue
            val validPeer = EasyTierConfig.validatePeerUrl(trimmed)
            if (validPeer.isNotEmpty() && seenPeers.add(validPeer.lowercase())) {
                normalizedPeers.add(validPeer)
            }
        }

        val rawIp = virtualIpv4?.trim().orEmpty()
        val normalizedIpv4: String? = if (rawIp.isNotEmpty()) {
            val validatedIp = EasyTierConfig.validateVirtualIpv4(rawIp)
            if (validatedIp.contains("/")) validatedIp else "$validatedIp/24"
        } else {
            null
        }

        if (normalizedIpv4 == null && !useDhcpFallback) {
            throw RemoteDeskException.ValidationError("EasyTier no-tun 配置必须指定静态虚拟 IP 或启用 DHCP。")
        }

        for (rule in portForwards) {
            if (rule.bindAddr.trim().isEmpty() || rule.dstAddr.trim().isEmpty()) {
                throw RemoteDeskException.ValidationError("port_forward 规则的 bind_addr 与 dst_addr 不能为空。")
            }
        }

        return copy(
            instanceName = cleanInstance,
            hostname = cleanHostname,
            networkName = cleanNetName,
            networkSecret = cleanNetSecret,
            virtualIpv4 = normalizedIpv4,
            useDhcpFallback = if (normalizedIpv4 == null) true else useDhcpFallback,
            peerUrls = normalizedPeers,
        )
    }

    fun toToml(): String {
        val lines = mutableListOf<String>()
        lines.add("instance_name = ${tomlString(EasyTierPeerHelpers.sanitizeHostname(instanceName))}")
        lines.add("hostname = ${tomlString(EasyTierPeerHelpers.sanitizeHostname(hostname))}")

        val rawIp = virtualIpv4?.trim().orEmpty()
        if (rawIp.isNotEmpty()) {
            val ipWithCidr = if (rawIp.contains("/")) rawIp else "$rawIp/24"
            lines.add("ipv4 = ${tomlString(ipWithCidr)}")
            lines.add("dhcp = false")
        } else {
            lines.add("dhcp = true")
        }

        val cleanListeners = listeners.map { it.trim() }.filter { it.isNotEmpty() }
        if (cleanListeners.isEmpty()) {
            lines.add("listeners = []")
        } else {
            lines.add("listeners = [${cleanListeners.joinToString(", ") { tomlString(it) }}]")
        }

        lines.add("")
        lines.add("[network_identity]")
        lines.add("network_name = ${tomlString(networkName)}")
        lines.add("network_secret = ${tomlString(networkSecret)}")

        for (peer in peerUrls) {
            val trimmed = peer.trim()
            if (trimmed.isEmpty()) continue
            lines.add("")
            lines.add("[[peer]]")
            lines.add("uri = ${tomlString(trimmed)}")
        }

        for (rule in portForwards) {
            lines.add("")
            lines.add("[[port_forward]]")
            lines.add("bind_addr = ${tomlString(rule.bindAddr)}")
            lines.add("dst_addr = ${tomlString(rule.dstAddr)}")
            lines.add("proto = ${tomlString(rule.proto.wireValue)}")
        }

        lines.add("")
        lines.add("[flags]")
        lines.add("no_tun = true")
        lines.add("enable_encryption = ${if (enableEncryption) "true" else "false"}")
        lines.add("")
        return lines.joinToString("\n")
    }

    companion object {
        private fun tomlString(raw: String): String {
            val sb = StringBuilder(raw.length + 2)
            sb.append('"')
            for (ch in raw) {
                when (ch) {
                    '"' -> sb.append("\\\"")
                    '\\' -> sb.append("\\\\")
                    '\b' -> sb.append("\\b")
                    '\t' -> sb.append("\\t")
                    '\n' -> sb.append("\\n")
                    '\u000C' -> sb.append("\\f")
                    '\r' -> sb.append("\\r")
                    else -> {
                        val code = ch.code
                        if (code < 0x20 || code == 0x7F) {
                            sb.append(String.format("\\u%04X", code))
                        } else {
                            sb.append(ch)
                        }
                    }
                }
            }
            sb.append('"')
            return sb.toString()
        }
    }
}

object EasyTierNoTunConfigBuilder {
    const val DEFAULT_INSTANCE_NAME = "remotedesk-android"
    const val DEFAULT_BIND_HOST = "127.0.0.1"
    const val DEFAULT_HTTPS_PORT = 47984
    const val DEFAULT_SUNSHINE_PORT = 47989
    const val DEFAULT_AGENT_PORT = 47999
    const val DEFAULT_RTSP_PORT = 48010
    const val DEFAULT_VIDEO_UDP_PORT = 47998
    const val DEFAULT_CONTROL_UDP_PORT = 47999
    const val DEFAULT_AUDIO_UDP_PORT = 48000

    fun defaultPortForwards(
        targetVirtualIp: String,
        sunshinePort: Int = DEFAULT_SUNSHINE_PORT,
        agentPort: Int = DEFAULT_AGENT_PORT,
        bindHost: String = DEFAULT_BIND_HOST,
    ): List<EasyTierPortForwardRule> {
        val stripped = EasyTierPeerHelpers.stripCidrSuffix(targetVirtualIp)
        val validatedHost = DeviceProfile.validateHostAddress(stripped)
        if (sunshinePort !in 1..65535 || agentPort !in 1..65535) {
            throw RemoteDeskException.OutOfRange("端口号必须在 1 到 65535 之间。")
        }

        val tcpPorts = listOf(DEFAULT_HTTPS_PORT, sunshinePort, agentPort, DEFAULT_RTSP_PORT).distinct()
        val udpPorts = listOf(DEFAULT_VIDEO_UDP_PORT, DEFAULT_CONTROL_UDP_PORT, DEFAULT_AUDIO_UDP_PORT, DEFAULT_RTSP_PORT).distinct()

        val rules = ArrayList<EasyTierPortForwardRule>(tcpPorts.size + udpPorts.size)
        for (port in tcpPorts) {
            rules.add(
                EasyTierPortForwardRule.forPort(
                    localPort = port,
                    targetVirtualIp = validatedHost,
                    targetPort = port,
                    proto = EasyTierPortForwardProto.TCP,
                    bindHost = bindHost,
                ),
            )
        }
        for (port in udpPorts) {
            rules.add(
                EasyTierPortForwardRule.forPort(
                    localPort = port,
                    targetVirtualIp = validatedHost,
                    targetPort = port,
                    proto = EasyTierPortForwardProto.UDP,
                    bindHost = bindHost,
                ),
            )
        }
        return rules
    }

    fun build(
        networkName: String,
        networkSecret: String,
        peerUrls: List<String>,
        assignedVirtualIp: String? = null,
        targetVirtualIp: String? = null,
        sunshinePort: Int = DEFAULT_SUNSHINE_PORT,
        agentPort: Int = DEFAULT_AGENT_PORT,
        hostname: String? = null,
        instanceName: String = DEFAULT_INSTANCE_NAME,
        enableEncryption: Boolean = true,
    ): EasyTierNoTunConfig {
        val rawTarget = targetVirtualIp?.trim().orEmpty()
        val rules = if (rawTarget.isNotEmpty()) {
            defaultPortForwards(
                targetVirtualIp = rawTarget,
                sunshinePort = sunshinePort,
                agentPort = agentPort,
            )
        } else {
            emptyList()
        }

        val resolvedHost = EasyTierPeerHelpers.sanitizeHostname(hostname ?: DEFAULT_INSTANCE_NAME)
        return EasyTierNoTunConfig(
            instanceName = instanceName,
            hostname = resolvedHost,
            networkName = networkName,
            networkSecret = networkSecret,
            virtualIpv4 = assignedVirtualIp,
            useDhcpFallback = true,
            peerUrls = peerUrls,
            portForwards = rules,
            enableEncryption = enableEncryption,
            listeners = emptyList(),
        ).validated()
    }

    fun build(
        meshConfig: AccountMeshConfig,
        assignedVirtualIp: String? = null,
        targetVirtualIp: String? = null,
        sunshinePort: Int = DEFAULT_SUNSHINE_PORT,
        agentPort: Int = DEFAULT_AGENT_PORT,
        hostname: String? = null,
        instanceName: String = DEFAULT_INSTANCE_NAME,
        enableEncryption: Boolean = true,
    ): EasyTierNoTunConfig = build(
        networkName = meshConfig.networkName,
        networkSecret = meshConfig.networkSecret,
        peerUrls = listOf(meshConfig.peerUrl, meshConfig.fallbackWsUrl),
        assignedVirtualIp = assignedVirtualIp,
        targetVirtualIp = targetVirtualIp,
        sunshinePort = sunshinePort,
        agentPort = agentPort,
        hostname = hostname,
        instanceName = instanceName,
        enableEncryption = enableEncryption,
    )

    fun build(
        easyTierConfig: EasyTierConfig,
        targetVirtualIp: String? = null,
        sunshinePort: Int = DEFAULT_SUNSHINE_PORT,
        agentPort: Int = DEFAULT_AGENT_PORT,
        hostname: String? = null,
        instanceName: String = DEFAULT_INSTANCE_NAME,
        enableEncryption: Boolean = true,
    ): EasyTierNoTunConfig {
        val assignedIp = if (easyTierConfig.autoAssignIpv4) null else easyTierConfig.virtualIpv4
        return build(
            networkName = easyTierConfig.networkName,
            networkSecret = easyTierConfig.networkSecret,
            peerUrls = easyTierConfig.getEffectivePeerUrls(),
            assignedVirtualIp = assignedIp,
            targetVirtualIp = targetVirtualIp,
            sunshinePort = sunshinePort,
            agentPort = agentPort,
            hostname = hostname,
            instanceName = instanceName,
            enableEncryption = enableEncryption,
        )
    }
}
