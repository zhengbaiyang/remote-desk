package com.remotedesk.android.network

import com.remotedesk.android.models.AccountMeshConfig
import com.remotedesk.android.models.EasyTierFfiException
import com.remotedesk.android.models.EasyTierPeerHelpers
import com.remotedesk.android.models.EasyTierPeerInfo

data class EasyTierNetworkInstanceInfo(
    val instanceName: String,
    val running: Boolean,
    val errorMessage: String? = null,
    val localVirtualIpv4: String? = null,
    val peers: List<EasyTierPeerInfo> = emptyList(),
    val rawJson: String,
)

class EasyTierFfiBridge {
    private val lock = Any()
    private var _activeConfig: EasyTierNoTunConfig? = null
    private var _running: Boolean = false

    val isAvailable: Boolean
        get() = try {
            EasyTierNative.nativeIsAvailable()
        } catch (_: Throwable) {
            false
        }

    val isRunning: Boolean
        get() = synchronized(lock) { _running }

    val currentConfig: EasyTierNoTunConfig?
        get() = synchronized(lock) { _activeConfig }

    fun parseConfig(toml: String) {
        ensureAvailable()
        synchronized(lock) {
            val rc = EasyTierNative.nativeParseConfig(toml)
            if (rc != 0) {
                throw EasyTierFfiException.FfiCallFailed(
                    operation = "parse_config",
                    code = rc,
                    detail = readLastErrorSafe(),
                )
            }
        }
    }

    fun start(config: EasyTierNoTunConfig) {
        val validated = config.validated()
        val toml = validated.toToml()
        ensureAvailable()

        synchronized(lock) {
            val parseRc = EasyTierNative.nativeParseConfig(toml)
            if (parseRc != 0) {
                throw EasyTierFfiException.FfiCallFailed(
                    operation = "parse_config",
                    code = parseRc,
                    detail = readLastErrorSafe(),
                )
            }

            // Stop any existing instance before launching so port_forward bindings are cleanly replaced.
            EasyTierNative.nativeRetainNetworkInstances(emptyArray())

            val runRc = EasyTierNative.nativeRunNetworkInstance(toml)
            if (runRc != 0) {
                _running = false
                throw EasyTierFfiException.FfiCallFailed(
                    operation = "run_network_instance",
                    code = runRc,
                    detail = readLastErrorSafe(),
                )
            }

            _activeConfig = validated
            _running = true
        }
    }

    fun stop() {
        if (!isAvailable) {
            synchronized(lock) {
                _activeConfig = null
                _running = false
            }
            return
        }

        synchronized(lock) {
            val rc = EasyTierNative.nativeRetainNetworkInstances(emptyArray())
            _activeConfig = null
            _running = false
            if (rc != 0) {
                throw EasyTierFfiException.FfiCallFailed(
                    operation = "retain_network_instance",
                    code = rc,
                    detail = readLastErrorSafe(),
                )
            }
        }
    }

    fun reconfigure(
        targetVirtualIp: String?,
        sunshinePort: Int = EasyTierNoTunConfigBuilder.DEFAULT_SUNSHINE_PORT,
        agentPort: Int = EasyTierNoTunConfigBuilder.DEFAULT_AGENT_PORT,
        meshConfig: AccountMeshConfig? = null,
        assignedVirtualIp: String? = null,
        hostname: String? = null,
    ) {
        val existing = synchronized(lock) { _activeConfig }
        val nextConfig: EasyTierNoTunConfig = when {
            meshConfig != null -> EasyTierNoTunConfigBuilder.build(
                meshConfig = meshConfig,
                assignedVirtualIp = assignedVirtualIp ?: existing?.virtualIpv4,
                targetVirtualIp = targetVirtualIp,
                sunshinePort = sunshinePort,
                agentPort = agentPort,
                hostname = hostname ?: existing?.hostname,
                instanceName = existing?.instanceName ?: EasyTierNoTunConfigBuilder.DEFAULT_INSTANCE_NAME,
            )
            existing != null -> {
                val updatedIp = if (assignedVirtualIp != null) {
                    assignedVirtualIp.trim().ifEmpty { null }
                } else {
                    existing.virtualIpv4
                }
                val updatedHost = if (hostname != null) {
                    EasyTierPeerHelpers.sanitizeHostname(hostname)
                } else {
                    existing.hostname
                }
                val rawTarget = targetVirtualIp?.trim().orEmpty()
                val updatedForwards = if (rawTarget.isNotEmpty()) {
                    EasyTierNoTunConfigBuilder.defaultPortForwards(
                        targetVirtualIp = rawTarget,
                        sunshinePort = sunshinePort,
                        agentPort = agentPort,
                    )
                } else {
                    emptyList()
                }
                existing.copy(
                    virtualIpv4 = updatedIp,
                    hostname = updatedHost,
                    portForwards = updatedForwards,
                ).validated()
            }
            else -> throw EasyTierFfiException.InvalidConfig("尚未启动 EasyTier 实例且未提供账户组网配置。")
        }

        synchronized(lock) {
            if (_running && _activeConfig == nextConfig) {
                return
            }
        }

        start(nextConfig)
    }

    fun collectNetworkInfos(maxInstances: Int = 16): List<EasyTierNetworkInstanceInfo> {
        ensureAvailable()
        synchronized(lock) {
            val capacity = maxInstances.coerceAtLeast(1)
            val flatPairs = EasyTierNative.nativeCollectNetworkInfos(capacity)
            val results = mutableListOf<EasyTierNetworkInstanceInfo>()
            var i = 0
            while (i + 1 < flatPairs.size) {
                val instanceName = flatPairs[i]
                val rawJson = flatPairs[i + 1].ifEmpty { "{}" }
                val parsed = EasyTierPeerHelpers.parseRunningInfoJson(rawJson)
                results.add(
                    EasyTierNetworkInstanceInfo(
                        instanceName = instanceName,
                        running = parsed.running,
                        errorMessage = parsed.errorMessage,
                        localVirtualIpv4 = parsed.localVirtualIpv4,
                        peers = parsed.peers,
                        rawJson = rawJson,
                    ),
                )
                i += 2
            }
            return results
        }
    }

    private fun ensureAvailable() {
        if (!isAvailable) {
            throw EasyTierFfiException.LibraryUnavailable()
        }
    }

    private fun readLastErrorSafe(): String = try {
        EasyTierNative.nativeGetLastError().trim()
    } catch (_: Throwable) {
        ""
    }

    companion object {
        val shared: EasyTierFfiBridge = EasyTierFfiBridge()
    }
}
