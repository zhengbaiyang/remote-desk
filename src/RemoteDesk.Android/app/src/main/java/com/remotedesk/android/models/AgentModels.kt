package com.remotedesk.android.models

import kotlinx.serialization.Serializable

object AgentIpcConstants {
    const val DEFAULT_AGENT_PORT: Int = 47999
    const val ERROR_SUNSHINE_REPROVISIONED_RETRY: String = "SUNSHINE_REPROVISIONED_RETRY"
    const val AGENT_VERSION: String = "2.2.1"
}

@Serializable
data class AgentPeerInfoDto(
    val deviceKey: String,
    val hostname: String,
    val sunshineReady: Boolean,
    val sunshinePort: Int,
    val securityPinRequired: Boolean,
    val agentVersion: String? = null,
    val isBeingControlled: Boolean = false,
    val isControllingOther: Boolean = false,
    val controlledByName: String? = null,
)

@Serializable
data class AgentSessionClaimRequestDto(
    val sessionId: String,
    val controllerDeviceKey: String,
    val controllerName: String,
)

@Serializable
data class AgentSessionClaimResponseDto(
    val ok: Boolean,
    val error: String? = null,
    val message: String? = null,
    val unsupported: Boolean = false,
)

@Serializable
data class AgentSessionReleaseRequestDto(
    val sessionId: String,
)

@Serializable
data class AgentPairRequestDto(
    val pin: String,
    val clientName: String,
    val securityPin: String? = null,
)

@Serializable
data class AgentPairResponseDto(
    val ok: Boolean,
    val error: String? = null,
    val message: String? = null,
)

@Serializable
data class AgentClipboardDto(
    val sequence: Long,
    val kind: String,
    val text: String? = null,
    val imageBase64: String? = null,
    val sha256: String? = null,
)

@Serializable
data class AgentClipboardSetRequestDto(
    val kind: String,
    val text: String? = null,
    val imageBase64: String? = null,
)

@Serializable
data class AgentClipboardSetResponseDto(
    val ok: Boolean,
    val sha256: String? = null,
    val error: String? = null,
    val message: String? = null,
)

@Serializable
data class AgentFileUploadResultDto(
    val ok: Boolean,
    val fileName: String? = null,
    val savedPath: String? = null,
    val sizeBytes: Long = 0L,
    val sha256: String? = null,
    val error: String? = null,
    val message: String? = null,
)

@Serializable
data class DisplayModeInfo(
    val width: Int,
    val height: Int,
    val refreshRate: Int,
)

@Serializable
data class AgentDisplayStateDto(
    val current: DisplayModeInfo,
    val supported: List<DisplayModeInfo>,
    val overrideActive: Boolean,
    val original: DisplayModeInfo? = null,
)

@Serializable
data class AgentDisplayApplyRequestDto(
    val width: Int,
    val height: Int,
    val refreshRate: Int,
    val sessionId: String? = null,
)

@Serializable
data class AgentDisplayApplyResultDto(
    val ok: Boolean,
    val changed: Boolean,
    val applied: DisplayModeInfo? = null,
    val original: DisplayModeInfo? = null,
    val error: String? = null,
    val message: String? = null,
)

@Serializable
data class AgentPrivacyRequestDto(
    val enabled: Boolean,
)

@Serializable
data class AgentPrivacyResultDto(
    val ok: Boolean,
    val enabled: Boolean,
    val error: String? = null,
    val message: String? = null,
)

@Serializable
data class AgentPowerRequestDto(
    val action: String,
)

@Serializable
data class AgentPowerResultDto(
    val ok: Boolean,
    val action: String,
    val error: String? = null,
    val message: String? = null,
)
