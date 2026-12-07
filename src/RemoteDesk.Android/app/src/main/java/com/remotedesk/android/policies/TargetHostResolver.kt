package com.remotedesk.android.policies

import com.remotedesk.android.models.AgentPeerInfoDto
import com.remotedesk.android.models.DeviceProfile
import com.remotedesk.android.models.EasyTierPeerHelpers
import com.remotedesk.android.models.EasyTierPeerInfo
import com.remotedesk.android.models.RemoteDeskException
import com.remotedesk.android.models.SyncedDeviceInfo
import com.remotedesk.android.network.AgentPeerClient
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

data class TargetHostCandidate(
    val host: String,
    val isLanFallback: Boolean,
)

data class TargetHostResolution(
    val succeeded: Boolean,
    val resolvedHost: String? = null,
    val usedLanFallback: Boolean = false,
    val peerInfo: AgentPeerInfoDto? = null,
    val failureMessage: String? = null,
    val triedHosts: List<String> = emptyList(),
)

object TargetHostResolver {
    private const val DEFAULT_LAN_PROBE_TIMEOUT = 3.0
    private const val DEFAULT_REACHABLE_VIRTUAL_PROBE_TIMEOUT = 6.0
    private const val DEFAULT_UNREACHABLE_VIRTUAL_PROBE_TIMEOUT = 3.5

    fun buildCandidates(
        synced: SyncedDeviceInfo,
        easyTierPeers: List<EasyTierPeerInfo>?,
    ): List<TargetHostCandidate> {
        val virtualIp = normalizeCandidateHost(synced.virtualIpv4)
        val lanIp = normalizeCandidateHost(synced.lanIpv4)

        val hasVirtual = virtualIp != null
        val hasLan = lanIp != null && (virtualIp == null || !lanIp.equals(virtualIp, ignoreCase = true))

        val virtualPeerReachable = if (virtualIp != null && easyTierPeers != null) {
            easyTierPeers.any { peer ->
                !peer.isSelf && peer.virtualIpv4.trim().equals(virtualIp, ignoreCase = true)
            }
        } else {
            false
        }

        val candidates = mutableListOf<TargetHostCandidate>()
        if (virtualPeerReachable && virtualIp != null) {
            candidates.add(TargetHostCandidate(host = virtualIp, isLanFallback = false))
            if (hasLan && lanIp != null) {
                candidates.add(TargetHostCandidate(host = lanIp, isLanFallback = true))
            }
        } else if (hasLan && lanIp != null) {
            candidates.add(TargetHostCandidate(host = lanIp, isLanFallback = true))
            if (hasVirtual && virtualIp != null) {
                candidates.add(TargetHostCandidate(host = virtualIp, isLanFallback = false))
            }
        } else if (hasVirtual && virtualIp != null) {
            candidates.add(TargetHostCandidate(host = virtualIp, isLanFallback = false))
        }
        return candidates
    }

    suspend fun resolve(
        synced: SyncedDeviceInfo,
        easyTierPeers: List<EasyTierPeerInfo>?,
        agentPort: Int,
        agentAuthKey: String,
        peerClient: AgentPeerClient,
        virtualProbeTimeoutSeconds: Double? = null,
        lanProbeTimeoutSeconds: Double? = null,
    ): TargetHostResolution {
        val candidates = buildCandidates(synced, easyTierPeers)
        if (candidates.isEmpty()) {
            return TargetHostResolution(
                succeeded = false,
                failureMessage = "该设备尚未分配有效地址，请等待目标设备在线同步。",
            )
        }

        val virtualIp = normalizeCandidateHost(synced.virtualIpv4)
        val virtualPeerReachable = virtualIp != null && (easyTierPeers?.any {
            !it.isSelf && it.virtualIpv4.trim().equals(virtualIp, ignoreCase = true)
        } == true)
        val hasAnyRemoteMeshPeer = easyTierPeers?.any { !it.isSelf } == true

        val triedHosts = mutableListOf<String>()
        var lastError: String? = null

        for (candidate in candidates) {
            currentCoroutineContext().ensureActive()
            triedHosts.add(candidate.host)

            val timeout = if (candidate.isLanFallback) {
                lanProbeTimeoutSeconds ?: DEFAULT_LAN_PROBE_TIMEOUT
            } else {
                virtualProbeTimeoutSeconds
                    ?: if (virtualPeerReachable) DEFAULT_REACHABLE_VIRTUAL_PROBE_TIMEOUT else DEFAULT_UNREACHABLE_VIRTUAL_PROBE_TIMEOUT
            }

            val res = peerClient.getInfo(
                targetHost = candidate.host,
                agentPort = agentPort,
                agentAuthKey = agentAuthKey,
                timeoutOverrideSeconds = timeout,
            )

            val info = res.info
            if (!res.ok || info == null) {
                lastError = res.error
                continue
            }

            if (candidate.isLanFallback &&
                synced.deviceKey.trim().isNotEmpty() &&
                info.deviceKey.trim().isNotEmpty() &&
                !info.deviceKey.equals(synced.deviceKey, ignoreCase = true)
            ) {
                lastError = "局域网地址 ${candidate.host} 响应设备 (${info.hostname}) 与目标设备标识不匹配，已跳过。"
                continue
            }

            return TargetHostResolution(
                succeeded = true,
                resolvedHost = candidate.host,
                usedLanFallback = candidate.isLanFallback,
                peerInfo = info,
                failureMessage = null,
                triedHosts = triedHosts,
            )
        }

        val failureMessage = if (!hasAnyRemoteMeshPeer && synced.virtualIpv4.trim().isNotEmpty()) {
            val suffix = if (!lastError.isNullOrEmpty()) "（$lastError）" else ""
            "无法连接目标节点「${synced.name}」：当前 EasyTier 虚拟内网尚未连上任何远端节点，且局域网直连不可达$suffix。请在「网络节点」重新同步或检查代理/防火墙设置后重试。"
        } else {
            lastError ?: "无法连接目标节点「${synced.name}」的控制服务。"
        }

        return TargetHostResolution(
            succeeded = false,
            failureMessage = failureMessage,
            triedHosts = triedHosts,
        )
    }

    private fun normalizeCandidateHost(raw: String?): String? {
        if (raw == null) return null
        var trimmed = raw.trim()
        val slash = trimmed.indexOf('/')
        if (slash >= 0) {
            trimmed = trimmed.substring(0, slash).trim()
        }
        if (trimmed.isEmpty()) return null

        if (DeviceProfile.isValidIPv4(trimmed)) {
            val octets = trimmed.split('.').mapNotNull { it.toIntOrNull() }
            if (octets.size == 4) {
                if (octets[0] == 127 || octets[0] == 0 || (octets[0] == 169 && octets[1] == 254)) {
                    return null
                }
            }
        } else if (DeviceProfile.isValidIPv6(trimmed)) {
            val lower = trimmed.lowercase()
            if (lower == "::1" || lower == "::" || lower.startsWith("fe80:")) {
                return null
            }
        }

        return try {
            DeviceProfile.validateHostAddress(trimmed)
        } catch (_: Exception) {
            null
        }
    }
}

enum class PeerAddState {
    CanAdd,
    IsSelf,
    RelayOnly,
    WaitingIp,
    AlreadySynced,
    AlreadyLocal,
}

data class PeerClassification(
    val state: PeerAddState,
    val existingDeviceUniqueKey: String? = null,
    val existingDeviceName: String? = null,
)

object DeviceIdentityHelper {
    const val MAX_DEVICE_NAME_LENGTH = 40
    private val MOBILE_OS_TOKEN_REGEX = Regex("[^a-z0-9]+")

    fun isMobileOsVersion(osVersion: String?): Boolean {
        val raw = osVersion?.trim()?.lowercase()
        if (raw.isNullOrEmpty()) return false
        return raw.split(MOBILE_OS_TOKEN_REGEX).any { token ->
            token == "ios" || token == "ipados" || token == "android"
        }
    }

    fun isControllableDevice(device: SyncedDeviceInfo): Boolean {
        if (device.controllable == false) return false
        if (device.deviceRole?.trim().equals("controller", ignoreCase = true)) return false
        if (isMobileOsVersion(device.osVersion)) return false
        return true
    }

    fun normalizeDeviceName(rawName: String?): String {
        if (rawName == null) {
            throw RemoteDeskException.ValidationError("请输入 1 到 40 个字符的设备名称。")
        }
        val trimmed = rawName.trim()
        if (trimmed.isEmpty() || trimmed.length > MAX_DEVICE_NAME_LENGTH || DeviceProfile.containsControlCharacter(trimmed)) {
            throw RemoteDeskException.ValidationError("请输入 1 到 40 个字符的设备名称（不能包含控制字符）。")
        }
        return trimmed
    }

    fun getEffectiveLocalDeviceName(configuredLocalName: String?, osHostName: String?): String {
        val configured = configuredLocalName?.trim()
        if (!configured.isNullOrEmpty()) return configured
        val os = osHostName?.trim()
        if (!os.isNullOrEmpty()) return os
        return "本机"
    }

    fun resolveSyncedDeviceDisplayName(
        device: SyncedDeviceInfo,
        aliases: Map<String, String>?,
        localDeviceKey: String,
        configuredLocalName: String?,
    ): String {
        if (localDeviceKey.trim().isNotEmpty() &&
            device.deviceKey.equals(localDeviceKey, ignoreCase = true)
        ) {
            val configured = configuredLocalName?.trim()
            if (!configured.isNullOrEmpty()) return configured
        }

        if (aliases != null) {
            val direct = aliases[device.deviceKey]?.trim()
            if (!direct.isNullOrEmpty()) return direct
            val matched = aliases.entries.firstOrNull {
                it.key.equals(device.deviceKey, ignoreCase = true)
            }?.value?.trim()
            if (!matched.isNullOrEmpty()) return matched
        }

        return device.name
    }

    fun isLocalHostAddress(
        hostAddress: String?,
        localVirtualIpv4: String?,
        localLanIpv4s: List<String>?,
        localLanIpv6s: List<String>?,
        localHostName: String?,
    ): Boolean {
        val raw = hostAddress?.trim()
        if (raw.isNullOrEmpty()) return false
        if (raw.equals("localhost", ignoreCase = true) ||
            raw == "127.0.0.1" || raw == "::1" || raw.startsWith("127.")
        ) {
            return true
        }
        if (!localVirtualIpv4.isNullOrBlank() && raw.equals(localVirtualIpv4.trim(), ignoreCase = true)) {
            return true
        }
        if (!localHostName.isNullOrBlank() && raw.equals(localHostName.trim(), ignoreCase = true)) {
            return true
        }
        if (localLanIpv4s?.any { it.trim().equals(raw, ignoreCase = true) } == true) {
            return true
        }
        if (localLanIpv6s?.any { it.trim().equals(raw, ignoreCase = true) } == true) {
            return true
        }
        return false
    }

    fun isLocalPeer(
        peer: EasyTierPeerInfo,
        localVirtualIpv4: String?,
        assignedVirtualIpv4: String?,
        localHostName: String?,
    ): Boolean {
        if (peer.isSelf) return true
        val peerIp = peer.virtualIpv4.trim()
        if (peerIp.isNotEmpty()) {
            if (!localVirtualIpv4.isNullOrBlank() && peerIp.equals(localVirtualIpv4.trim(), ignoreCase = true)) {
                return true
            }
            if (!assignedVirtualIpv4.isNullOrBlank() && peerIp.equals(assignedVirtualIpv4.trim(), ignoreCase = true)) {
                return true
            }
        }
        if (peer.latencyMs == null &&
            peer.protocolName.trim().isEmpty() &&
            !localHostName.isNullOrBlank() &&
            peer.hostname.trim().equals(EasyTierPeerHelpers.sanitizeHostname(localHostName), ignoreCase = true)
        ) {
            return true
        }
        return false
    }

    fun classifyPeer(
        peer: EasyTierPeerInfo,
        isSelf: Boolean,
        syncedDevices: List<SyncedDeviceInfo>,
        localDevices: List<DeviceProfile>,
    ): PeerClassification {
        if (isSelf) return PeerClassification(PeerAddState.IsSelf)
        if (EasyTierPeerHelpers.isRelayOnlyPeer(peer)) return PeerClassification(PeerAddState.RelayOnly)

        val peerIp = peer.virtualIpv4.trim()
        if (peerIp.isEmpty()) return PeerClassification(PeerAddState.WaitingIp)

        for (synced in syncedDevices) {
            val sv = synced.virtualIpv4.trim()
            val sl = synced.lanIpv4?.trim().orEmpty()
            if ((sv.isNotEmpty() && sv.equals(peerIp, ignoreCase = true)) ||
                (sl.isNotEmpty() && sl.equals(peerIp, ignoreCase = true))
            ) {
                return PeerClassification(
                    state = PeerAddState.AlreadySynced,
                    existingDeviceUniqueKey = "cloud:${synced.id}",
                    existingDeviceName = synced.name,
                )
            }
        }

        for (local in localDevices) {
            if (local.hostAddress.equals(peerIp, ignoreCase = true)) {
                return PeerClassification(
                    state = PeerAddState.AlreadyLocal,
                    existingDeviceUniqueKey = "local:${local.name}:${local.hostAddress}",
                    existingDeviceName = local.name,
                )
            }
        }

        return PeerClassification(PeerAddState.CanAdd)
    }
}
