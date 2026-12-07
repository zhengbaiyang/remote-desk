package com.remotedesk.android.models

import kotlinx.serialization.Serializable

@Serializable
data class AccountMeshConfig(
    val peerUrl: String,
    val fallbackWsUrl: String,
    val networkName: String,
    val networkSecret: String,
    val agentAuthKey: String,
    val subnetCidr: String,
)

@Serializable
data class AccountUserInfo(
    val id: String,
    val username: String,
    val createdAtUtc: Long,
)

@Serializable
data class AccountSettings(
    val serverUrl: String = "",
    val serverCertThumbprint: String? = null,
    val userId: String = "",
    val username: String = "",
    val protectedSessionToken: String = "",
    val meshConfig: AccountMeshConfig? = null,
    val assignedVirtualIpv4: String? = null,
    val autoSyncEnabled: Boolean = true,
)

@Serializable
data class SyncedDeviceInfo(
    val id: String,
    val deviceKey: String,
    val name: String,
    val hostname: String = name,
    val virtualIpv4: String = "",
    val lanIpv4: String? = null,
    val lanIpv6: String? = null,
    val sunshineReady: Boolean = false,
    val sunshinePort: Int = 47989,
    val agentPort: Int = 47999,
    val securityPinRequired: Boolean = false,
    val gpuEncoder: String? = null,
    val osVersion: String? = null,
    val controllable: Boolean? = null,
    val deviceRole: String? = null,
    val lastSeenAtUtc: Long = 0L,
    val isOnline: Boolean = false,
    val remoteControlState: String? = null,
    val controlledByDeviceKey: String? = null,
    val controlledByDeviceName: String? = null,
    val controllingTargetDeviceKey: String? = null,
    val controllingTargetDeviceName: String? = null,
)

@Serializable
data class SyncHealthResponse(
    val ok: Boolean,
    val version: String,
    val registrationMode: String,
    val supportsControllerNodes: Boolean? = null,
)

data class SyncAuthResult(
    val token: String,
    val user: AccountUserInfo,
    val meshConfig: AccountMeshConfig,
    val observedCertThumbprint: String? = null,
)

data class SyncProfileResult(
    val user: AccountUserInfo,
    val meshConfig: AccountMeshConfig,
    val observedCertThumbprint: String? = null,
)

@Serializable
data class SyncCheckinRequest(
    val deviceKey: String,
    val name: String,
    val hostname: String,
    val lanIpv4: String? = null,
    val lanIpv6: String? = null,
    val sunshineReady: Boolean,
    val sunshinePort: Int = 47989,
    val agentPort: Int = 47999,
    val securityPinRequired: Boolean = false,
    val gpuEncoder: String? = null,
    val osVersion: String? = null,
    val controllable: Boolean? = null,
    val deviceRole: String? = null,
)

data class SyncCheckinResult(
    val device: SyncedDeviceInfo,
    val devices: List<SyncedDeviceInfo>,
    val serverTimeUtc: Long,
    val observedCertThumbprint: String? = null,
)

@Serializable
data class SyncDevicesResult(
    val devices: List<SyncedDeviceInfo>,
    val serverTimeUtc: Long,
)

data class SyncSessionLeaseResult(
    val ok: Boolean,
    val unsupportedByServer: Boolean = false,
    val errorCode: String? = null,
    val message: String? = null,
    val devices: List<SyncedDeviceInfo>? = null,
    val serverTimeUtc: Long = 0L,
)
