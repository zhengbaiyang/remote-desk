package com.remotedesk.android.ui.viewmodel

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.remotedesk.android.RemoteDeskApp
import com.remotedesk.android.gamestream.AutoPairOrchestrator
import com.remotedesk.android.gamestream.AutoPairStatus
import com.remotedesk.android.gamestream.GameStreamClient
import com.remotedesk.android.gamestream.GameStreamIdentity
import com.remotedesk.android.models.AccountSettings
import com.remotedesk.android.models.AgentIpcConstants
import com.remotedesk.android.models.AgentPeerInfoDto
import com.remotedesk.android.models.DeviceProfile
import com.remotedesk.android.models.EasyTierConfig
import com.remotedesk.android.models.EasyTierPeerHelpers
import com.remotedesk.android.models.EasyTierPeerInfo
import com.remotedesk.android.models.StreamOptions
import com.remotedesk.android.models.StreamQualityPreset
import com.remotedesk.android.models.SyncApiException
import com.remotedesk.android.models.SyncCheckinRequest
import com.remotedesk.android.models.SyncedDeviceInfo
import com.remotedesk.android.network.AgentPeerClient
import com.remotedesk.android.network.EasyTierFfiBridge
import com.remotedesk.android.network.EasyTierNoTunConfig
import com.remotedesk.android.network.EasyTierNoTunConfigBuilder
import com.remotedesk.android.network.SyncApiClient
import com.remotedesk.android.policies.DeviceIdentityHelper
import com.remotedesk.android.policies.PeerAddState
import com.remotedesk.android.policies.PeerClassification
import com.remotedesk.android.policies.StreamViewportMapper
import com.remotedesk.android.security.CryptoHexHelpers
import com.remotedesk.android.security.SecretProtector
import com.remotedesk.android.storage.AppSettings
import com.remotedesk.android.storage.SettingsStore
import com.remotedesk.android.streaming.StreamSessionManager
import com.remotedesk.android.ui.theme.AppThemeMode
import com.remotedesk.android.ui.theme.RDBadgeTone
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.NetworkInterface
import java.util.UUID

enum class AndroidTouchMode(val rawValue: String, val displayName: String) {
    TRACKPAD("trackpad", "触控板"),
    DIRECT_TOUCH("directTouch", "直触屏");

    companion object {
        fun fromRaw(raw: String?): AndroidTouchMode =
            entries.firstOrNull { it.rawValue == raw } ?: TRACKPAD
    }
}

enum class DeviceLockStatus {
    IDLE,
    BEING_CONTROLLED,
    CONTROLLING;

    companion object {
        fun parse(rawState: String?): DeviceLockStatus = when {
            rawState.equals("controlled", ignoreCase = true) -> BEING_CONTROLLED
            rawState.equals("controlling", ignoreCase = true) -> CONTROLLING
            else -> IDLE
        }

        fun canInitiateConnection(
            targetStatus: DeviceLockStatus,
            isControlledByLocal: Boolean,
        ): Pair<Boolean, String?> {
            if (targetStatus == BEING_CONTROLLED && !isControlledByLocal) {
                return false to "该设备当前正被其他设备远控，暂不可连接。"
            }
            if (targetStatus == CONTROLLING) {
                return false to "该设备当前正在远控其他设备，期间不可被远控。"
            }
            return true to null
        }
    }
}

data class UnifiedDeviceItem(
    val uniqueKey: String,
    val isCloudSynced: Boolean,
    val syncedDevice: SyncedDeviceInfo?,
    val manualProfile: DeviceProfile?,
    val displayName: String,
    val primaryHost: String,
    val targetSubtitle: String,
    val osBadge: String?,
    val isOnline: Boolean,
    val linkBadgeText: String,
    val linkBadgeTone: RDBadgeTone,
    val isBusy: Boolean,
    val busyDetail: String?,
    val streamOptions: StreamOptions,
    val streamAppName: String,
    val securityPinRequired: Boolean,
    val deviceKey: String?,
) {
    fun toDeviceProfile(overrideHost: String? = null): DeviceProfile {
        if (manualProfile != null && overrideHost == null) {
            return manualProfile
        }
        val host = overrideHost ?: primaryHost
        return try {
            DeviceProfile.create(
                name = displayName,
                hostAddress = host.ifEmpty { "127.0.0.1" },
                stream = streamOptions,
                streamAppName = streamAppName,
            )
        } catch (_: Exception) {
            DeviceProfile.create(name = "远程设备", hostAddress = "127.0.0.1")
        }
    }
}

data class EasyTierPeerRow(
    val id: String,
    val peer: EasyTierPeerInfo,
    val isSelf: Boolean,
    val classification: PeerClassification,
    val displayHostname: String,
    val displayVirtualIpv4: String,
    val connectionBadgeText: String,
    val connectionBadgeTone: RDBadgeTone,
    val latencyText: String,
    val protocolText: String,
) {
    val canAddAsDevice: Boolean get() = classification.state == PeerAddState.CanAdd
    val isAlreadyAdded: Boolean
        get() = classification.state == PeerAddState.AlreadySynced ||
            classification.state == PeerAddState.AlreadyLocal
}

data class AgentPeerSessionContext(
    val agentPort: Int,
    val agentAuthKey: String,
)

data class RemoteSessionLockContext(
    val localDeviceKey: String,
    val localDeviceName: String,
    val targetDeviceKey: String?,
    val syncServerUrl: String?,
    val syncSessionToken: String?,
    val syncServerCertThumbprint: String?,
    val onSyncedDevicesUpdated: ((List<SyncedDeviceInfo>) -> Unit)?,
)

data class ActiveMobileSessionLaunch(
    val id: String = UUID.randomUUID().toString(),
    val device: DeviceProfile,
    val targetHost: String,
    val linkHint: String,
    val usingEasyTierTunnel: Boolean,
    val targetVirtualIp: String?,
    val targetSunshinePort: Int,
    val targetAgentPort: Int,
    val peerContext: AgentPeerSessionContext?,
    val lockContext: RemoteSessionLockContext?,
)

data class TlsFingerprintMismatchPrompt(
    val id: String = UUID.randomUUID().toString(),
    val expectedThumbprint: String,
    val actualThumbprint: String,
)

data class LocalNetworkInfo(
    val hostName: String,
    val ipv4Addresses: List<String>,
    val ipv6Addresses: List<String>,
)

data class MobileAppUiState(
    val themeMode: AppThemeMode = AppThemeMode.LIGHT,
    val bannerMessage: String? = null,
    val bannerTone: RDBadgeTone = RDBadgeTone.ACCENT,
    val settings: AppSettings = AppSettings(),
    val streamCoreAvailable: Boolean = false,
    val easyTierAvailable: Boolean = false,
    val supportedCodecMask: Int = StreamViewportMapper.CODEC_MASK_H264,
    val codecCapabilityHint: String = "本机解码支持：检测中…",
    val defaultTouchMode: AndroidTouchMode = AndroidTouchMode.TRACKPAD,
    val hudVisibleByDefault: Boolean = false,
    val preferLandscapeSession: Boolean = true,
    val trackpadSensitivity: Float = 1.25f,
    val syncedDevices: List<SyncedDeviceInfo> = emptyList(),
    val unifiedDevices: List<UnifiedDeviceItem> = emptyList(),
    val selectedDeviceKey: String? = null,
    val deviceSearchText: String = "",
    val activeStreamOptions: StreamOptions = StreamOptions.fromPreset(StreamQualityPreset.High2K),
    val isPresentingDeviceSheet: Boolean = false,
    val editingManualDevice: DeviceProfile? = null,
    val pendingDeleteDevice: UnifiedDeviceItem? = null,
    val renamingDeviceItem: UnifiedDeviceItem? = null,
    val renameDeviceInput: String = "",
    val securityPinPromptDevice: UnifiedDeviceItem? = null,
    val securityPinPromptHint: String = "目标设备已启用独立安全密码，请输入安全密码后继续连接：",
    val connectSecurityPinInput: String = "",
    val manualPairPin: String? = null,
    val manualPairDeviceName: String? = null,
    val isConnectingOrPairing: Boolean = false,
    val connectingStatusMessage: String? = null,
    val activeSessionLaunch: ActiveMobileSessionLaunch? = null,
    val isRegisterMode: Boolean = false,
    val syncServerUrlInput: String = "",
    val syncUsernameInput: String = "",
    val syncPasswordInput: String = "",
    val syncInviteCodeInput: String = "",
    val isAuthBusy: Boolean = false,
    val isSyncingDevices: Boolean = false,
    val syncAccountFeedback: String? = null,
    val syncAccountFeedbackIsError: Boolean = false,
    val showResetTlsTrustButton: Boolean = false,
    val pendingTlsMismatchPrompt: TlsFingerprintMismatchPrompt? = null,
    val easyTierRunning: Boolean = false,
    val easyTierVirtualIpv4: String? = null,
    val easyTierDetailMessage: String = "EasyTier no-tun 隧道待命",
    val easyTierPeerRows: List<EasyTierPeerRow> = emptyList(),
    val manualEasyTierPeerUrl: String = "",
    val manualEasyTierNetworkName: String = "",
    val manualEasyTierSecret: String = "",
    val manualEasyTierVirtualIpv4: String = "",
    val manualEasyTierAutoAssign: Boolean = true,
    val easyTierFeedback: String? = null,
    val localNetworkInfo: LocalNetworkInfo = LocalNetworkInfo(Build.MODEL ?: "Android", emptyList(), emptyList()),
    val localHostRenameInput: String = "",
    val localDeviceKey: String = "",
) {
    val isLoggedIn: Boolean
        get() {
            val acct = settings.account ?: return false
            if (acct.serverUrl.isEmpty() || acct.username.isEmpty()) return false
            val token = SecretProtector.tryUnprotect(acct.protectedSessionToken)
            return !token.isNullOrEmpty()
        }

    val localDisplayName: String
        get() = DeviceIdentityHelper.getEffectiveLocalDeviceName(
            configuredLocalName = settings.localDeviceName,
            osHostName = localNetworkInfo.hostName,
        )

    val effectiveLocalVirtualIpv4: String?
        get() = easyTierVirtualIpv4?.takeIf { it.isNotEmpty() }
            ?: settings.account?.assignedVirtualIpv4?.takeIf { it.isNotEmpty() }

    val remoteSyncedDevices: List<SyncedDeviceInfo>
        get() = syncedDevices
            .filter {
                DeviceIdentityHelper.isControllableDevice(it) &&
                    !it.deviceKey.equals(localDeviceKey, ignoreCase = true)
            }
            .sortedWith(
                compareByDescending<SyncedDeviceInfo> { it.isOnline }
                    .thenBy(String.CASE_INSENSITIVE_ORDER) { it.name },
            )

    val onlineRemoteDeviceCount: Int
        get() = remoteSyncedDevices.count { it.isOnline }

    val filteredDevices: List<UnifiedDeviceItem>
        get() {
            val query = deviceSearchText.trim()
            if (query.isEmpty()) return unifiedDevices
            return unifiedDevices.filter {
                it.displayName.contains(query, ignoreCase = true) ||
                    it.primaryHost.contains(query, ignoreCase = true) ||
                    it.targetSubtitle.contains(query, ignoreCase = true) ||
                    (it.osBadge?.contains(query, ignoreCase = true) == true)
            }
        }
}

class MobileAppViewModel(application: Application) : AndroidViewModel(application) {
    private val app = application as RemoteDeskApp
    private val prefs = application.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val settingsStore: SettingsStore = app.settingsStore
    private val syncApi: SyncApiClient = app.syncApiClient
    private val peerClient: AgentPeerClient = app.agentPeerClient
    private val autoPairOrchestrator = AutoPairOrchestrator(peerClient)
    private val easyTierBridge: EasyTierFfiBridge = app.easyTierBridge
    private val capabilityProbe = StreamSessionManager()

    private var cachedIdentity: GameStreamIdentity? = null
    private var activeTunnelTargetIp: String? = null
    private var activeTunnelSunshinePort: Int = 47989
    private var activeTunnelAgentPort: Int = AgentIpcConstants.DEFAULT_AGENT_PORT
    private var lastRouteFailureReason: String? = null
    private var pollingJob: Job? = null
    private var syncMutationVersion: Long = 0L

    private val _uiState = MutableStateFlow(MobileAppUiState())
    val uiState: StateFlow<MobileAppUiState> = _uiState.asStateFlow()

    init {
        loadInitialState()
    }

    override fun onCleared() {
        pollingJob?.cancel()
        super.onCleared()
    }

    private fun loadInitialState() {
        var loadedSettings = try {
            settingsStore.load()
        } catch (_: Exception) {
            showBanner("读取本地配置失败，已使用默认配置。", RDBadgeTone.WARNING)
            AppSettings()
        }

        val savedBackupKey = prefs.getString(KEY_STABLE_DEVICE_KEY, null)?.trim()?.takeIf { it.isNotEmpty() }
        val resolvedKey = loadedSettings.localDeviceKey?.trim()?.takeIf { it.isNotEmpty() }
            ?: savedBackupKey
            ?: CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(16))
        if (savedBackupKey != resolvedKey) {
            prefs.edit().putString(KEY_STABLE_DEVICE_KEY, resolvedKey).apply()
        }
        if (loadedSettings.localDeviceKey != resolvedKey) {
            loadedSettings = loadedSettings.copy(localDeviceKey = resolvedKey)
            persistSettingsQuietly(loadedSettings)
        }

        val savedTheme = prefs.getString(KEY_THEME_MODE, null)
        val themeMode = if (savedTheme != null) {
            AppThemeMode.fromRaw(savedTheme)
        } else if (loadedSettings.useDarkTheme) {
            AppThemeMode.DARK
        } else {
            AppThemeMode.LIGHT
        }

        val touchMode = AndroidTouchMode.fromRaw(prefs.getString(KEY_TOUCH_MODE, null))
        val hudVisible = prefs.getBoolean(KEY_HUD_VISIBLE, false)
        val preferLandscape = prefs.getBoolean(KEY_PREFER_LANDSCAPE, true)
        val sensitivity = prefs.getFloat(KEY_TRACKPAD_SENSITIVITY, 1.25f).coerceIn(0.4f, 3.0f)

        val streamOpts = StreamOptions.normalize(loadedSettings.defaultStream)
        val netInfo = queryLocalNetworkInfo()
        val displayName = DeviceIdentityHelper.getEffectiveLocalDeviceName(
            configuredLocalName = loadedSettings.localDeviceName,
            osHostName = netInfo.hostName,
        )
        val acct = loadedSettings.account
        val et = loadedSettings.easyTier ?: EasyTierConfig()

        _uiState.update {
            it.copy(
                themeMode = themeMode,
                settings = loadedSettings,
                defaultTouchMode = touchMode,
                hudVisibleByDefault = hudVisible,
                preferLandscapeSession = preferLandscape,
                trackpadSensitivity = sensitivity,
                activeStreamOptions = streamOpts,
                localNetworkInfo = netInfo,
                localHostRenameInput = displayName,
                localDeviceKey = loadedSettings.localDeviceKey.orEmpty(),
                syncServerUrlInput = acct?.serverUrl.orEmpty(),
                syncUsernameInput = acct?.username.orEmpty(),
                showResetTlsTrustButton = !acct?.serverCertThumbprint.isNullOrEmpty(),
                manualEasyTierPeerUrl = et.peerUrl,
                manualEasyTierNetworkName = et.networkName,
                manualEasyTierSecret = et.networkSecret,
                manualEasyTierVirtualIpv4 = et.virtualIpv4.orEmpty(),
                manualEasyTierAutoAssign = et.autoAssignIpv4,
            )
        }

        refreshCapabilities()
        rebuildUnifiedDevices()
        startBackgroundLoop()
    }

    fun startBackgroundLoop() {
        pollingJob?.cancel()
        pollingJob = viewModelScope.launch {
            while (isActive) {
                refreshAllRuntimeState(includeCloudSync = true)
                delay(25_000L)
            }
        }
    }

    suspend fun refreshAllRuntimeState(includeCloudSync: Boolean) {
        val netInfo = withContext(Dispatchers.IO) { queryLocalNetworkInfo() }
        _uiState.update { it.copy(localNetworkInfo = netInfo) }
        refreshCapabilities()
        if (includeCloudSync && _uiState.value.isLoggedIn) {
            performCloudCheckin(silent = true)
        }
        ensureEasyTierStartedIfConfigured()
        refreshEasyTierStatus()
        rebuildUnifiedDevices()
    }

    fun refreshCapabilities() {
        val scAvail = capabilityProbe.isAvailable
        val mask = capabilityProbe.querySupportedCodecs()
        val summary = StreamViewportMapper.formatCapabilitySummary(mask)
        val hint = if (scAvail) "$summary · MediaCodec" else "$summary（等待原生库就绪）"
        val etAvail = easyTierBridge.isAvailable
        _uiState.update {
            it.copy(
                streamCoreAvailable = scAvail,
                supportedCodecMask = mask,
                codecCapabilityHint = hint,
                easyTierAvailable = etAvail,
            )
        }
    }

    // MARK: - UI Preferences & Banner

    fun setThemeMode(mode: AppThemeMode) {
        prefs.edit().putString(KEY_THEME_MODE, mode.rawValue).apply()
        val updatedSettings = _uiState.value.settings.copy(useDarkTheme = (mode == AppThemeMode.DARK))
        persistSettingsQuietly(updatedSettings)
        _uiState.update { it.copy(themeMode = mode, settings = updatedSettings) }
    }

    fun setDefaultTouchMode(mode: AndroidTouchMode) {
        prefs.edit().putString(KEY_TOUCH_MODE, mode.rawValue).apply()
        _uiState.update { it.copy(defaultTouchMode = mode) }
    }

    fun setHudVisibleByDefault(visible: Boolean) {
        prefs.edit().putBoolean(KEY_HUD_VISIBLE, visible).apply()
        _uiState.update { it.copy(hudVisibleByDefault = visible) }
    }

    fun setPreferLandscapeSession(preferLandscape: Boolean) {
        prefs.edit().putBoolean(KEY_PREFER_LANDSCAPE, preferLandscape).apply()
        _uiState.update { it.copy(preferLandscapeSession = preferLandscape) }
    }

    fun setTrackpadSensitivity(sensitivity: Float) {
        val clamped = sensitivity.coerceIn(0.5f, 2.5f)
        prefs.edit().putFloat(KEY_TRACKPAD_SENSITIVITY, clamped).apply()
        _uiState.update { it.copy(trackpadSensitivity = clamped) }
    }

    fun showBanner(message: String, tone: RDBadgeTone = RDBadgeTone.ACCENT) {
        _uiState.update { it.copy(bannerMessage = message, bannerTone = tone) }
    }

    fun dismissBanner() {
        _uiState.update { it.copy(bannerMessage = null) }
    }

    fun setDeviceSearchText(text: String) {
        _uiState.update { it.copy(deviceSearchText = text) }
    }

    fun setLocalHostRenameInput(text: String) {
        _uiState.update { it.copy(localHostRenameInput = text) }
    }

    fun setRenameDeviceInput(text: String) {
        _uiState.update { it.copy(renameDeviceInput = text) }
    }

    fun setConnectSecurityPinInput(text: String) {
        _uiState.update { it.copy(connectSecurityPinInput = text) }
    }

    fun dismissSecurityPinPrompt() {
        _uiState.update { it.copy(securityPinPromptDevice = null, connectSecurityPinInput = "") }
    }

    fun dismissRenameDevice() {
        _uiState.update { it.copy(renamingDeviceItem = null) }
    }

    fun requestDeleteDevice(item: UnifiedDeviceItem?) {
        _uiState.update { it.copy(pendingDeleteDevice = item) }
    }

    fun cancelManualPinDisplay() {
        _uiState.update { it.copy(manualPairPin = null, manualPairDeviceName = null) }
    }

    fun dismissDeviceSheet() {
        _uiState.update { it.copy(isPresentingDeviceSheet = false, editingManualDevice = null) }
    }

    fun clearActiveSessionLaunch() {
        _uiState.update { it.copy(activeSessionLaunch = null) }
    }

    // MARK: - Account Input Setters

    fun setRegisterMode(register: Boolean) {
        _uiState.update { it.copy(isRegisterMode = register) }
    }

    fun setSyncServerUrlInput(value: String) {
        _uiState.update { it.copy(syncServerUrlInput = value) }
    }

    fun setSyncUsernameInput(value: String) {
        _uiState.update { it.copy(syncUsernameInput = value) }
    }

    fun setSyncPasswordInput(value: String) {
        _uiState.update { it.copy(syncPasswordInput = value) }
    }

    fun setSyncInviteCodeInput(value: String) {
        _uiState.update { it.copy(syncInviteCodeInput = value) }
    }

    fun dismissTlsMismatchPrompt() {
        _uiState.update { it.copy(pendingTlsMismatchPrompt = null) }
    }

    fun setManualEasyTierPeerUrl(value: String) {
        _uiState.update { it.copy(manualEasyTierPeerUrl = value) }
    }

    fun setManualEasyTierNetworkName(value: String) {
        _uiState.update { it.copy(manualEasyTierNetworkName = value) }
    }

    fun setManualEasyTierSecret(value: String) {
        _uiState.update { it.copy(manualEasyTierSecret = value) }
    }

    fun setManualEasyTierVirtualIpv4(value: String) {
        _uiState.update { it.copy(manualEasyTierVirtualIpv4 = value) }
    }

    fun setManualEasyTierAutoAssign(autoAssign: Boolean) {
        _uiState.update { it.copy(manualEasyTierAutoAssign = autoAssign) }
    }

    // MARK: - Unified Device List & CRUD

    fun rebuildUnifiedDevices() {
        val state = _uiState.value
        val myKey = state.localDeviceKey
        val aliases = state.settings.deviceAliases
        val peers = state.easyTierPeerRows.map { it.peer }
        val list = mutableListOf<UnifiedDeviceItem>()
        val cloudVirtualIps = HashSet<String>()

        val sortedCloud = state.syncedDevices
            .filter {
                DeviceIdentityHelper.isControllableDevice(it) &&
                    !it.deviceKey.equals(myKey, ignoreCase = true)
            }
            .sortedWith(
                compareByDescending<SyncedDeviceInfo> { it.isOnline }
                    .thenBy(String.CASE_INSENSITIVE_ORDER) {
                        DeviceIdentityHelper.resolveSyncedDeviceDisplayName(
                            device = it,
                            aliases = aliases,
                            localDeviceKey = myKey,
                            configuredLocalName = state.settings.localDeviceName,
                        )
                    },
            )

        for (synced in sortedCloud) {
            if (synced.virtualIpv4.isNotEmpty()) {
                cloudVirtualIps.add(synced.virtualIpv4.lowercase())
            }
            val displayName = DeviceIdentityHelper.resolveSyncedDeviceDisplayName(
                device = synced,
                aliases = aliases,
                localDeviceKey = myKey,
                configuredLocalName = state.settings.localDeviceName,
            )
            val osBadge = parseOsBadge(synced.osVersion)
            val primaryHost = synced.virtualIpv4.ifEmpty { synced.lanIpv4 ?: synced.hostname }
            val subtitleParts = mutableListOf<String>()
            if (synced.virtualIpv4.isNotEmpty()) subtitleParts.add(synced.virtualIpv4)
            val lan = synced.lanIpv4
            if (!lan.isNullOrEmpty() && lan != synced.virtualIpv4) {
                subtitleParts.add("LAN $lan")
            }
            val gpu = synced.gpuEncoder
            if (!gpu.isNullOrEmpty()) {
                subtitleParts.add(gpu)
            }
            val subtitle = if (subtitleParts.isEmpty()) synced.hostname else subtitleParts.joinToString(" · ")

            val lockStatus = DeviceLockStatus.parse(synced.remoteControlState)
            val isControlledByMe = synced.controlledByDeviceKey?.equals(myKey, ignoreCase = true) == true
            val badge = resolveCloudDeviceBadge(synced, peers, lockStatus, isControlledByMe)

            list.add(
                UnifiedDeviceItem(
                    uniqueKey = "cloud:${synced.id}",
                    isCloudSynced = true,
                    syncedDevice = synced,
                    manualProfile = null,
                    displayName = displayName,
                    primaryHost = primaryHost,
                    targetSubtitle = subtitle,
                    osBadge = osBadge,
                    isOnline = synced.isOnline,
                    linkBadgeText = badge.text,
                    linkBadgeTone = badge.tone,
                    isBusy = badge.isBusy,
                    busyDetail = badge.busyDetail,
                    streamOptions = StreamOptions.normalize(state.settings.defaultStream),
                    streamAppName = DeviceProfile.DEFAULT_STREAM_APP_NAME,
                    securityPinRequired = synced.securityPinRequired,
                    deviceKey = synced.deviceKey,
                ),
            )
        }

        for (profile in state.settings.devices) {
            if (cloudVirtualIps.contains(profile.hostAddress.lowercase()) &&
                profile.streamAppName.equals(DeviceProfile.DEFAULT_STREAM_APP_NAME, ignoreCase = true)
            ) {
                continue
            }
            val peerMatch = peers.firstOrNull {
                !it.isSelf && it.virtualIpv4.equals(profile.hostAddress, ignoreCase = true)
            }
            val (badgeText, badgeTone) = when {
                peerMatch == null -> "手动" to RDBadgeTone.NEUTRAL
                peerMatch.connectionType == EasyTierPeerHelpers.CONNECTION_TYPE_P2P -> "P2P" to RDBadgeTone.READY
                peerMatch.connectionType == EasyTierPeerHelpers.CONNECTION_TYPE_RELAY -> "中继" to RDBadgeTone.WARNING
                else -> "虚拟网" to RDBadgeTone.ACCENT
            }

            list.add(
                UnifiedDeviceItem(
                    uniqueKey = "local:${profile.name}:${profile.hostAddress}",
                    isCloudSynced = false,
                    syncedDevice = null,
                    manualProfile = profile,
                    displayName = profile.name,
                    primaryHost = profile.hostAddress,
                    targetSubtitle = "${profile.hostAddress} · ${profile.streamAppName}",
                    osBadge = null,
                    isOnline = peerMatch != null || profile.hostAddress.isNotEmpty(),
                    linkBadgeText = badgeText,
                    linkBadgeTone = badgeTone,
                    isBusy = false,
                    busyDetail = null,
                    streamOptions = StreamOptions.normalize(profile.stream),
                    streamAppName = profile.streamAppName,
                    securityPinRequired = false,
                    deviceKey = null,
                ),
            )
        }

        val currentSel = state.selectedDeviceKey
        val existing = currentSel?.let { key -> list.firstOrNull { it.uniqueKey == key } }
        _uiState.update {
            it.copy(
                unifiedDevices = list,
                selectedDeviceKey = existing?.uniqueKey ?: list.firstOrNull()?.uniqueKey,
                activeStreamOptions = existing?.streamOptions ?: it.activeStreamOptions,
            )
        }
    }

    fun presentAddDeviceSheet() {
        _uiState.update { it.copy(editingManualDevice = null, isPresentingDeviceSheet = true) }
    }

    fun presentEditDeviceSheet(item: UnifiedDeviceItem) {
        if (item.isCloudSynced || item.manualProfile == null) {
            showBanner("云同步设备请使用「重命名」，地址由同步服务器自动维护。", RDBadgeTone.NEUTRAL)
            return
        }
        _uiState.update { it.copy(editingManualDevice = item.manualProfile, isPresentingDeviceSheet = true) }
    }

    fun saveManualDevice(name: String, hostAddress: String, streamAppName: String): String? {
        return try {
            val state = _uiState.value
            val profile = DeviceProfile.create(
                name = name,
                hostAddress = hostAddress,
                stream = state.activeStreamOptions,
                streamAppName = streamAppName.trim().ifEmpty { null },
            )
            val devices = state.settings.devices.toMutableList()
            val original = state.editingManualDevice
            val idx = if (original != null) devices.indexOf(original) else -1
            if (idx >= 0) {
                devices[idx] = profile
            } else {
                devices.removeAll {
                    it.hostAddress.equals(profile.hostAddress, ignoreCase = true) && it.name == profile.name
                }
                devices.add(profile)
            }

            val updatedSettings = state.settings.copy(devices = devices)
            settingsStore.save(updatedSettings)
            _uiState.update {
                it.copy(
                    settings = updatedSettings,
                    isPresentingDeviceSheet = false,
                    editingManualDevice = null,
                    selectedDeviceKey = "local:${profile.name}:${profile.hostAddress}",
                )
            }
            rebuildUnifiedDevices()
            showBanner("已保存设备「${profile.name}」。", RDBadgeTone.READY)
            null
        } catch (e: Exception) {
            e.message ?: "保存设备失败。"
        }
    }

    fun confirmDeleteDevice(item: UnifiedDeviceItem) {
        viewModelScope.launch {
            _uiState.update { it.copy(pendingDeleteDevice = null) }
            val state = _uiState.value
            if (item.isCloudSynced && item.syncedDevice != null) {
                val acct = state.settings.account
                val token = acct?.let { SecretProtector.tryUnprotect(it.protectedSessionToken) }
                if (acct == null || token.isNullOrEmpty()) {
                    showBanner("当前未登录同步账号，无法移除云端设备。", RDBadgeTone.WARNING)
                    return@launch
                }
                syncMutationVersion += 1L
                try {
                    val updatedDevices = withContext(Dispatchers.IO) {
                        syncApi.deleteDevice(
                            serverUrl = acct.serverUrl,
                            sessionToken = token,
                            deviceId = item.syncedDevice.id,
                            expectedThumbprint = acct.serverCertThumbprint,
                            allowTrustOnFirstUse = (acct.serverCertThumbprint == null),
                        )
                    }
                    syncMutationVersion += 1L
                    val aliases = state.settings.deviceAliases?.toMutableMap()?.apply {
                        remove(item.syncedDevice.deviceKey)
                    }
                    val updatedSettings = state.settings.copy(deviceAliases = aliases)
                    persistSettingsQuietly(updatedSettings)
                    _uiState.update { s ->
                        s.copy(
                            settings = updatedSettings,
                            syncedDevices = updatedDevices ?: s.syncedDevices.filterNot {
                                it.id == item.syncedDevice.id ||
                                    it.deviceKey.equals(item.syncedDevice.deviceKey, ignoreCase = true)
                            },
                        )
                    }
                    rebuildUnifiedDevices()
                    showBanner("已移除云端设备「${item.displayName}」。", RDBadgeTone.READY)
                } catch (e: SyncApiException.ApiError) {
                    if (e.statusCode == 404) {
                        syncMutationVersion += 1L
                        val aliases = state.settings.deviceAliases?.toMutableMap()?.apply {
                            remove(item.syncedDevice.deviceKey)
                        }
                        val updatedSettings = state.settings.copy(deviceAliases = aliases)
                        persistSettingsQuietly(updatedSettings)
                        _uiState.update { s ->
                            s.copy(
                                settings = updatedSettings,
                                syncedDevices = s.syncedDevices.filterNot {
                                    it.id == item.syncedDevice.id ||
                                        it.deviceKey.equals(item.syncedDevice.deviceKey, ignoreCase = true)
                                },
                            )
                        }
                        rebuildUnifiedDevices()
                        showBanner("「${item.displayName}」已从云端移除。", RDBadgeTone.READY)
                    } else {
                        showBanner("移除云端设备失败：${e.message ?: "未知错误"}", RDBadgeTone.DANGER)
                    }
                } catch (e: Exception) {
                    showBanner("移除云端设备失败：${e.message ?: "未知错误"}", RDBadgeTone.DANGER)
                }
            } else if (item.manualProfile != null) {
                val updatedDevices = state.settings.devices.filterNot { it == item.manualProfile }
                val updatedSettings = state.settings.copy(devices = updatedDevices)
                persistSettingsQuietly(updatedSettings)
                _uiState.update { it.copy(settings = updatedSettings) }
                rebuildUnifiedDevices()
                showBanner("已移除手动主机「${item.displayName}」。", RDBadgeTone.READY)
            }
        }
    }

    fun beginRenameDevice(item: UnifiedDeviceItem) {
        _uiState.update { it.copy(renameDeviceInput = item.displayName, renamingDeviceItem = item) }
    }

    suspend fun confirmRenameDevice(): String? {
        val state = _uiState.value
        val dev = state.renamingDeviceItem ?: return null
        return try {
            val normalized = DeviceIdentityHelper.normalizeDeviceName(state.renameDeviceInput)
            if (dev.isCloudSynced && dev.syncedDevice != null) {
                val synced = dev.syncedDevice
                val acct = state.settings.account
                val token = acct?.let { SecretProtector.tryUnprotect(it.protectedSessionToken) }
                var updatedList = state.syncedDevices
                if (acct != null && !token.isNullOrEmpty()) {
                    val updated = withContext(Dispatchers.IO) {
                        syncApi.renameDevice(
                            serverUrl = acct.serverUrl,
                            sessionToken = token,
                            deviceId = synced.id,
                            newName = normalized,
                            expectedThumbprint = acct.serverCertThumbprint,
                            allowTrustOnFirstUse = (acct.serverCertThumbprint == null),
                        )
                    }
                    updatedList = state.syncedDevices.map { if (it.id == updated.id) updated else it }
                }
                val aliases = (state.settings.deviceAliases ?: emptyMap()).toMutableMap()
                aliases[synced.deviceKey] = normalized
                val updatedSettings = state.settings.copy(deviceAliases = aliases)
                persistSettingsQuietly(updatedSettings)
                _uiState.update {
                    it.copy(
                        settings = updatedSettings,
                        syncedDevices = updatedList,
                        renamingDeviceItem = null,
                    )
                }
                rebuildUnifiedDevices()
                showBanner("设备名称已更新为「$normalized」。", RDBadgeTone.READY)
            } else if (dev.manualProfile != null) {
                val devices = state.settings.devices.toMutableList()
                val idx = devices.indexOf(dev.manualProfile)
                if (idx >= 0) {
                    devices[idx] = DeviceProfile.create(
                        name = normalized,
                        hostAddress = dev.manualProfile.hostAddress,
                        stream = dev.manualProfile.stream,
                        streamAppName = dev.manualProfile.streamAppName,
                    )
                    val updatedSettings = state.settings.copy(devices = devices)
                    settingsStore.save(updatedSettings)
                    _uiState.update { it.copy(settings = updatedSettings, renamingDeviceItem = null) }
                    rebuildUnifiedDevices()
                    showBanner("设备名称已更新为「$normalized」。", RDBadgeTone.READY)
                }
            }
            null
        } catch (e: Exception) {
            e.message ?: "重命名设备失败。"
        }
    }

    fun saveLocalDeviceName() {
        try {
            val normalized = DeviceIdentityHelper.normalizeDeviceName(_uiState.value.localHostRenameInput)
            val updatedSettings = _uiState.value.settings.copy(localDeviceName = normalized)
            persistSettingsQuietly(updatedSettings)
            _uiState.update {
                it.copy(
                    settings = updatedSettings,
                    localHostRenameInput = normalized,
                )
            }
            showBanner("本机显示名称已更新为「$normalized」。", RDBadgeTone.READY)
            if (_uiState.value.isLoggedIn) {
                viewModelScope.launch { performCloudCheckin(silent = true) }
            }
        } catch (e: Exception) {
            showBanner(e.message ?: "设备名称无效。", RDBadgeTone.WARNING)
        }
    }

    // MARK: - Stream Options

    fun applyStreamPreset(preset: StreamQualityPreset) {
        if (preset == StreamQualityPreset.Custom) {
            updateDefaultStreamOptions(_uiState.value.activeStreamOptions.copy(preset = StreamQualityPreset.Custom))
        } else {
            updateDefaultStreamOptions(StreamOptions.fromPreset(preset))
        }
    }

    fun applyPreset1080p60() {
        val current = _uiState.value.activeStreamOptions
        updateDefaultStreamOptions(
            StreamOptions(
                preset = StreamQualityPreset.Custom,
                width = 1920,
                height = 1080,
                fps = 60,
                bitrateMbps = 22,
                codec = current.codec,
                hardwareDecoding = true,
                fullColorRange = current.fullColorRange,
                enable10Bit = current.enable10Bit,
                enableYuv444 = current.enableYuv444,
                sharpeningPercent = current.sharpeningPercent,
            ),
        )
    }

    fun updateDefaultStreamOptions(newOptions: StreamOptions) {
        val normalized = StreamOptions.normalize(newOptions)
        val updatedSettings = _uiState.value.settings.copy(defaultStream = normalized)
        persistSettingsQuietly(updatedSettings)
        _uiState.update {
            it.copy(
                activeStreamOptions = normalized,
                settings = updatedSettings,
            )
        }
        rebuildUnifiedDevices()
    }

    fun updateSessionPreferences(autoMatch: Boolean, autoClipboard: Boolean) {
        val updatedSettings = _uiState.value.settings.copy(
            autoMatchResolution = autoMatch,
            autoSyncClipboard = autoClipboard,
        )
        persistSettingsQuietly(updatedSettings)
        _uiState.update { it.copy(settings = updatedSettings) }
    }

    // MARK: - Smart Route Resolution & Connect / Pair

    private data class ResolvedRoute(
        val targetHost: String,
        val linkHint: String,
        val usingEasyTierTunnel: Boolean,
        val targetVirtualIp: String?,
        val sunshinePort: Int,
        val agentPort: Int,
        val peerInfo: AgentPeerInfoDto?,
    )

    private suspend fun resolveRouteForDevice(dev: UnifiedDeviceItem): ResolvedRoute? {
        val state = _uiState.value
        val synced = dev.syncedDevice
        val acct = state.settings.account
        val mesh = acct?.meshConfig
        if (dev.isCloudSynced && synced != null && mesh != null) {
            val agentPort = if (synced.agentPort > 0) synced.agentPort else AgentIpcConstants.DEFAULT_AGENT_PORT
            val sunshinePort = if (synced.sunshinePort > 0) synced.sunshinePort else 47989

            val lanIp = synced.lanIpv4?.trim().orEmpty()
            if (lanIp.isNotEmpty() && !lanIp.startsWith("127.")) {
                _uiState.update { it.copy(connectingStatusMessage = "正在探测局域网直连 $lanIp…") }
                val res = withContext(Dispatchers.IO) {
                    peerClient.getInfo(
                        targetHost = lanIp,
                        agentPort = agentPort,
                        agentAuthKey = mesh.agentAuthKey,
                        timeoutOverrideSeconds = 2.0,
                    )
                }
                val info = res.info
                if (res.ok && info != null &&
                    (info.deviceKey.isEmpty() || synced.deviceKey.isEmpty() || info.deviceKey.equals(synced.deviceKey, ignoreCase = true))
                ) {
                    return ResolvedRoute(
                        targetHost = lanIp,
                        linkHint = "局域网直连",
                        usingEasyTierTunnel = false,
                        targetVirtualIp = null,
                        sunshinePort = sunshinePort,
                        agentPort = agentPort,
                        peerInfo = info,
                    )
                }
            }

            val virtualIp = EasyTierPeerHelpers.stripCidrSuffix(synced.virtualIpv4).trim()
            if (virtualIp.isNotEmpty()) {
                _uiState.update { it.copy(connectingStatusMessage = "正在建立 EasyTier no-tun 隧道 ($virtualIp)…") }
                val (tunnelReady, failureReason) = configureAndAwaitNoTunTunnel(
                    targetVirtualIp = virtualIp,
                    sunshinePort = sunshinePort,
                    agentPort = agentPort,
                )
                if (tunnelReady) {
                    val res = withContext(Dispatchers.IO) {
                        peerClient.getInfo(
                            targetHost = "127.0.0.1",
                            agentPort = agentPort,
                            agentAuthKey = mesh.agentAuthKey,
                            timeoutOverrideSeconds = 4.0,
                        )
                    }
                    return ResolvedRoute(
                        targetHost = "127.0.0.1",
                        linkHint = if (dev.linkBadgeText.contains("中继")) "EasyTier 中继" else "EasyTier 隧道",
                        usingEasyTierTunnel = true,
                        targetVirtualIp = virtualIp,
                        sunshinePort = sunshinePort,
                        agentPort = agentPort,
                        peerInfo = if (res.ok) res.info else null,
                    )
                }
                lastRouteFailureReason = failureReason
                return null
            }

            return ResolvedRoute(
                targetHost = dev.primaryHost,
                linkHint = dev.linkBadgeText,
                usingEasyTierTunnel = false,
                targetVirtualIp = null,
                sunshinePort = sunshinePort,
                agentPort = agentPort,
                peerInfo = null,
            )
        }

        val host = dev.primaryHost.trim()
        val isMeshPeerIp = state.easyTierPeerRows.any {
            !it.isSelf && EasyTierPeerHelpers.stripCidrSuffix(it.peer.virtualIpv4).equals(host, ignoreCase = true)
        }
        if (isMeshPeerIp || (state.easyTierRunning && isPrivateMeshIp(host))) {
            _uiState.update { it.copy(connectingStatusMessage = "正在通过 EasyTier no-tun 转发至 $host…") }
            val (tunnelReady, failureReason) = configureAndAwaitNoTunTunnel(host, 47989, AgentIpcConstants.DEFAULT_AGENT_PORT)
            if (tunnelReady) {
                return ResolvedRoute(
                    targetHost = "127.0.0.1",
                    linkHint = "EasyTier 隧道",
                    usingEasyTierTunnel = true,
                    targetVirtualIp = host,
                    sunshinePort = 47989,
                    agentPort = AgentIpcConstants.DEFAULT_AGENT_PORT,
                    peerInfo = null,
                )
            }
            if (isMeshPeerIp) {
                lastRouteFailureReason = failureReason
                return null
            }
        }

        return ResolvedRoute(
            targetHost = host,
            linkHint = "局域网直连",
            usingEasyTierTunnel = false,
            targetVirtualIp = null,
            sunshinePort = 47989,
            agentPort = AgentIpcConstants.DEFAULT_AGENT_PORT,
            peerInfo = null,
        )
    }

    fun connectDevice(dev: UnifiedDeviceItem, securityPin: String? = null) {
        if (_uiState.value.isConnectingOrPairing) return
        viewModelScope.launch {
            val state = _uiState.value
            if (dev.isCloudSynced && dev.syncedDevice != null) {
                val lockStatus = DeviceLockStatus.parse(dev.syncedDevice.remoteControlState)
                val isMine = dev.syncedDevice.controlledByDeviceKey?.equals(state.localDeviceKey, ignoreCase = true) == true
                val (allowed, reason) = DeviceLockStatus.canInitiateConnection(lockStatus, isMine)
                if (!allowed) {
                    showBanner(reason ?: "目标设备当前不可连接。", RDBadgeTone.WARNING)
                    return@launch
                }
            }

            _uiState.update {
                it.copy(
                    selectedDeviceKey = dev.uniqueKey,
                    isConnectingOrPairing = true,
                    connectingStatusMessage = "正在解析连接路径…",
                )
            }

            try {
                lastRouteFailureReason = null
                val route = resolveRouteForDevice(dev)
                if (route == null) {
                    showBanner(lastRouteFailureReason ?: "无法解析「${dev.displayName}」的有效网络路径。", RDBadgeTone.DANGER)
                    return@launch
                }

                route.peerInfo?.let { peerInfo ->
                    if (peerInfo.isBeingControlled) {
                        val by = peerInfo.controlledByName ?: "其他设备"
                        showBanner("「${dev.displayName}」正被「$by」远控中，暂不可连接。", RDBadgeTone.WARNING)
                        return@launch
                    }
                    if (peerInfo.isControllingOther) {
                        showBanner("「${dev.displayName}」当前正在远控其他设备，期间不可被远控。", RDBadgeTone.WARNING)
                        return@launch
                    }
                }

                var peerContext: AgentPeerSessionContext? = null
                var lockContext: RemoteSessionLockContext? = null

                val latestState = _uiState.value
                val synced = dev.syncedDevice
                val acct = latestState.settings.account
                val mesh = acct?.meshConfig
                if (dev.isCloudSynced && synced != null && acct != null && mesh != null) {
                    if (mesh.agentAuthKey.isNotEmpty()) {
                        peerContext = AgentPeerSessionContext(route.agentPort, mesh.agentAuthKey)
                    }
                    val sessionToken = SecretProtector.tryUnprotect(acct.protectedSessionToken)
                    lockContext = RemoteSessionLockContext(
                        localDeviceKey = latestState.localDeviceKey,
                        localDeviceName = latestState.localDisplayName,
                        targetDeviceKey = synced.deviceKey,
                        syncServerUrl = acct.serverUrl,
                        syncSessionToken = sessionToken,
                        syncServerCertThumbprint = acct.serverCertThumbprint,
                        onSyncedDevicesUpdated = { devices ->
                            viewModelScope.launch {
                                _uiState.update { it.copy(syncedDevices = devices) }
                                rebuildUnifiedDevices()
                            }
                        },
                    )

                    if (peerContext != null) {
                        _uiState.update { it.copy(connectingStatusMessage = "正在核验设备配对状态…") }
                        val gsClient = makeGameStreamClient()
                        var infoError: Exception? = null
                        val info = withContext(Dispatchers.IO) {
                            try {
                                gsClient.getServerInfo(route.targetHost)
                            } catch (e: Exception) {
                                infoError = e
                                null
                            }
                        }
                        if (info == null) {
                            val routeLabel = if (route.usingEasyTierTunnel) {
                                "${route.targetHost} → ${route.targetVirtualIp ?: dev.primaryHost}"
                            } else {
                                route.targetHost
                            }
                            val agentHint = if (route.peerInfo != null) {
                                "（守护端口 ${route.agentPort} 可达，Sunshine 未响应）"
                            } else {
                                "（守护端口与 Sunshine 均未响应）"
                            }
                            showBanner(
                                "无法连接「${dev.displayName}」的 Sunshine 服务（$routeLabel:47984/47989）$agentHint：${infoError?.message ?: "连接超时"}",
                                RDBadgeTone.DANGER,
                            )
                            return@launch
                        }
                        if (info.pairStatus != 1) {
                            _uiState.update { it.copy(connectingStatusMessage = "正在进行零 PIN 安全配对…") }
                            val pairResult = withContext(Dispatchers.IO) {
                                autoPairOrchestrator.nativeAutoPair(
                                    gsClient = gsClient,
                                    targetHost = route.targetHost,
                                    agentPort = peerContext.agentPort,
                                    agentAuthKey = peerContext.agentAuthKey,
                                    clientName = latestState.localDisplayName,
                                    securityPin = securityPin,
                                )
                            }
                            when (pairResult.status) {
                                AutoPairStatus.NeedSecurityPin,
                                AutoPairStatus.InvalidSecurityPin,
                                -> {
                                    _uiState.update {
                                        it.copy(
                                            securityPinPromptDevice = dev,
                                            securityPinPromptHint = pairResult.message,
                                        )
                                    }
                                    showBanner(pairResult.message, RDBadgeTone.WARNING)
                                    return@launch
                                }
                                AutoPairStatus.Failed -> {
                                    showBanner("自动配对失败：${pairResult.message}", RDBadgeTone.DANGER)
                                    return@launch
                                }
                                AutoPairStatus.Succeeded -> {
                                    _uiState.update {
                                        it.copy(securityPinPromptDevice = null, connectSecurityPinInput = "")
                                    }
                                }
                            }
                        }
                    }
                }

                var profile = dev.toDeviceProfile(overrideHost = route.targetHost)
                if (dev.isCloudSynced) {
                    profile = try {
                        DeviceProfile.create(
                            name = dev.displayName,
                            hostAddress = route.targetHost,
                            stream = _uiState.value.activeStreamOptions,
                            streamAppName = dev.streamAppName,
                        )
                    } catch (_: Exception) {
                        profile
                    }
                }

                _uiState.update {
                    it.copy(
                        securityPinPromptDevice = null,
                        connectSecurityPinInput = "",
                        activeSessionLaunch = ActiveMobileSessionLaunch(
                            device = profile,
                            targetHost = route.targetHost,
                            linkHint = route.linkHint,
                            usingEasyTierTunnel = route.usingEasyTierTunnel,
                            targetVirtualIp = route.targetVirtualIp,
                            targetSunshinePort = route.sunshinePort,
                            targetAgentPort = route.agentPort,
                            peerContext = peerContext,
                            lockContext = lockContext,
                        ),
                    )
                }
            } finally {
                _uiState.update {
                    it.copy(isConnectingOrPairing = false, connectingStatusMessage = null)
                }
            }
        }
    }

    fun pairDevice(dev: UnifiedDeviceItem) {
        if (_uiState.value.isConnectingOrPairing) return
        viewModelScope.launch {
            _uiState.update {
                it.copy(
                    selectedDeviceKey = dev.uniqueKey,
                    isConnectingOrPairing = true,
                    connectingStatusMessage = "正在准备配对…",
                )
            }
            try {
                val gsClient = makeGameStreamClient()
                val route = resolveRouteForDevice(dev)
                val host = route?.targetHost ?: dev.primaryHost
                val state = _uiState.value
                val synced = dev.syncedDevice
                val mesh = state.settings.account?.meshConfig
                if (dev.isCloudSynced && synced != null && mesh != null && mesh.agentAuthKey.isNotEmpty()) {
                    val port = route?.agentPort ?: if (synced.agentPort > 0) synced.agentPort else AgentIpcConstants.DEFAULT_AGENT_PORT
                    val result = withContext(Dispatchers.IO) {
                        autoPairOrchestrator.nativeAutoPair(
                            gsClient = gsClient,
                            targetHost = host,
                            agentPort = port,
                            agentAuthKey = mesh.agentAuthKey,
                            clientName = state.localDisplayName,
                            securityPin = state.connectSecurityPinInput.ifEmpty { null },
                        )
                    }
                    when (result.status) {
                        AutoPairStatus.Succeeded -> {
                            showBanner("「${dev.displayName}」零 PIN 安全配对成功！", RDBadgeTone.READY)
                            return@launch
                        }
                        AutoPairStatus.NeedSecurityPin,
                        AutoPairStatus.InvalidSecurityPin,
                        -> {
                            _uiState.update {
                                it.copy(
                                    securityPinPromptDevice = dev,
                                    securityPinPromptHint = result.message,
                                )
                            }
                            showBanner(result.message, RDBadgeTone.WARNING)
                            return@launch
                        }
                        AutoPairStatus.Failed -> Unit
                    }
                }

                val pin = String.format("%04d", kotlin.random.Random.nextInt(10_000))
                _uiState.update {
                    it.copy(
                        manualPairPin = pin,
                        manualPairDeviceName = dev.displayName,
                        isConnectingOrPairing = false,
                        connectingStatusMessage = null,
                    )
                }
                val outcome = withContext(Dispatchers.IO) {
                    gsClient.pairWithPin(host = host, pin = pin)
                }
                _uiState.update { it.copy(manualPairPin = null, manualPairDeviceName = null) }
                showBanner(outcome.message, if (outcome.success) RDBadgeTone.READY else RDBadgeTone.WARNING)
            } catch (e: Exception) {
                _uiState.update { it.copy(manualPairPin = null, manualPairDeviceName = null) }
                showBanner("配对失败：${e.message ?: "未知错误"}", RDBadgeTone.DANGER)
            } finally {
                _uiState.update { it.copy(isConnectingOrPairing = false, connectingStatusMessage = null) }
            }
        }
    }

    // MARK: - Account Sync & TOFU TLS

    fun submitSyncAuth(trustObservedThumbprint: String? = null) {
        if (_uiState.value.isAuthBusy) return
        viewModelScope.launch {
            val state = _uiState.value
            val serverUrl = state.syncServerUrlInput.trim()
            val username = state.syncUsernameInput.trim()
            val password = state.syncPasswordInput
            val inviteCode = state.syncInviteCodeInput.trim()

            if (serverUrl.isEmpty() || username.isEmpty() || password.isEmpty()) {
                _uiState.update {
                    it.copy(syncAccountFeedback = "请填写同步服务器地址、用户名和密码。", syncAccountFeedbackIsError = true)
                }
                return@launch
            }
            if (state.isRegisterMode && inviteCode.isEmpty()) {
                _uiState.update {
                    it.copy(syncAccountFeedback = "注册账号时请填写管理员提供的邀请码。", syncAccountFeedbackIsError = true)
                }
                return@launch
            }

            _uiState.update {
                it.copy(isAuthBusy = true, syncAccountFeedback = null, syncAccountFeedbackIsError = false)
            }

            try {
                val normalizedUrl = SyncApiClient.normalizeServerUrl(serverUrl)
                val existingThumbprint: String? = when {
                    trustObservedThumbprint != null -> trustObservedThumbprint
                    state.settings.account?.serverUrl?.equals(normalizedUrl, ignoreCase = true) == true ->
                        state.settings.account.serverCertThumbprint
                    else -> null
                }

                val authResult = withContext(Dispatchers.IO) {
                    if (state.isRegisterMode) {
                        syncApi.register(
                            serverUrl = normalizedUrl,
                            username = username,
                            password = password,
                            inviteCode = inviteCode,
                            expectedThumbprint = existingThumbprint,
                            allowTrustOnFirstUse = (existingThumbprint == null),
                        )
                    } else {
                        syncApi.login(
                            serverUrl = normalizedUrl,
                            username = username,
                            password = password,
                            expectedThumbprint = existingThumbprint,
                            allowTrustOnFirstUse = (existingThumbprint == null),
                        )
                    }
                }

                val protectedToken = SecretProtector.protectCurrentUser(authResult.token)
                val thumbprint = authResult.observedCertThumbprint ?: existingThumbprint
                val assignedIp = state.settings.account?.assignedVirtualIpv4
                val updatedAccount = AccountSettings(
                    serverUrl = normalizedUrl,
                    serverCertThumbprint = thumbprint,
                    userId = authResult.user.id,
                    username = authResult.user.username,
                    protectedSessionToken = protectedToken,
                    meshConfig = authResult.meshConfig,
                    assignedVirtualIpv4 = assignedIp,
                    autoSyncEnabled = true,
                )
                val updatedEasyTier = EasyTierConfig(
                    enabled = true,
                    networkName = authResult.meshConfig.networkName,
                    networkSecret = authResult.meshConfig.networkSecret,
                    virtualIpv4 = assignedIp,
                    autoAssignIpv4 = (assignedIp == null),
                    peerUrl = authResult.meshConfig.peerUrl,
                    fallbackPeerUrl = authResult.meshConfig.fallbackWsUrl,
                    enableRelayFallback = true,
                    autoStartWithApp = true,
                )
                val updatedSettings = state.settings.copy(
                    account = updatedAccount,
                    easyTier = updatedEasyTier,
                )
                settingsStore.save(updatedSettings)

                _uiState.update {
                    it.copy(
                        settings = updatedSettings,
                        syncPasswordInput = "",
                        syncInviteCodeInput = "",
                        showResetTlsTrustButton = !thumbprint.isNullOrEmpty(),
                        manualEasyTierPeerUrl = updatedEasyTier.peerUrl,
                        manualEasyTierNetworkName = updatedEasyTier.networkName,
                        manualEasyTierSecret = updatedEasyTier.networkSecret,
                        manualEasyTierVirtualIpv4 = updatedEasyTier.virtualIpv4.orEmpty(),
                        manualEasyTierAutoAssign = updatedEasyTier.autoAssignIpv4,
                    )
                }

                performCloudCheckin(silent = false)
                startEasyTier(silent = true)

                _uiState.update {
                    it.copy(
                        syncAccountFeedback = "已登录账号「${authResult.user.username}」，自动同步与 EasyTier no-tun 组网已就绪。",
                        syncAccountFeedbackIsError = false,
                    )
                }
                showBanner("账号「${authResult.user.username}」登录并同步成功。", RDBadgeTone.READY)
            } catch (err: SyncApiException.CertificateMismatch) {
                _uiState.update {
                    it.copy(
                        showResetTlsTrustButton = true,
                        pendingTlsMismatchPrompt = TlsFingerprintMismatchPrompt(
                            expectedThumbprint = err.expectedThumbprint,
                            actualThumbprint = err.actualThumbprint,
                        ),
                        syncAccountFeedback = err.message,
                        syncAccountFeedbackIsError = true,
                    )
                }
            } catch (err: Exception) {
                _uiState.update {
                    it.copy(
                        syncAccountFeedback = err.message ?: "认证失败。",
                        syncAccountFeedbackIsError = true,
                    )
                }
            } finally {
                _uiState.update { it.copy(isAuthBusy = false) }
            }
        }
    }

    fun trustPendingTlsFingerprintAndRetry() {
        val prompt = _uiState.value.pendingTlsMismatchPrompt ?: return
        val acct = _uiState.value.settings.account
        val updatedSettings = if (acct != null) {
            _uiState.value.settings.copy(account = acct.copy(serverCertThumbprint = prompt.actualThumbprint))
        } else {
            _uiState.value.settings
        }
        persistSettingsQuietly(updatedSettings)
        _uiState.update { it.copy(pendingTlsMismatchPrompt = null, settings = updatedSettings) }
        submitSyncAuth(trustObservedThumbprint = prompt.actualThumbprint)
    }

    fun resetTlsTrust() {
        val acct = _uiState.value.settings.account
        val updatedSettings = if (acct != null) {
            _uiState.value.settings.copy(account = acct.copy(serverCertThumbprint = null))
        } else {
            _uiState.value.settings
        }
        persistSettingsQuietly(updatedSettings)
        _uiState.update {
            it.copy(
                settings = updatedSettings,
                showResetTlsTrustButton = false,
                pendingTlsMismatchPrompt = null,
                syncAccountFeedback = "已清空本地服务器 TLS 指纹信任，下次登录将重新 TOFU 验证。",
                syncAccountFeedbackIsError = false,
            )
        }
    }

    fun syncNow() {
        viewModelScope.launch {
            performCloudCheckin(silent = false)
            refreshEasyTierStatus()
        }
    }

    suspend fun performCloudCheckin(silent: Boolean) {
        val state = _uiState.value
        val acct = state.settings.account ?: return
        val token = SecretProtector.tryUnprotect(acct.protectedSessionToken)
        if (token.isNullOrEmpty() || state.isSyncingDevices) return

        _uiState.update { it.copy(isSyncingDevices = true) }
        val startMutationVersion = syncMutationVersion
        try {
            val abi = Build.SUPPORTED_ABIS.firstOrNull() ?: "arm64-v8a"
            val osStr = "Android ${Build.VERSION.RELEASE} ($abi)"
            val req = SyncCheckinRequest(
                deviceKey = state.localDeviceKey,
                name = state.localDisplayName,
                hostname = state.localNetworkInfo.hostName,
                lanIpv4 = state.localNetworkInfo.ipv4Addresses.firstOrNull(),
                lanIpv6 = state.localNetworkInfo.ipv6Addresses.firstOrNull(),
                sunshineReady = false,
                sunshinePort = 47989,
                agentPort = AgentIpcConstants.DEFAULT_AGENT_PORT,
                securityPinRequired = false,
                gpuEncoder = null,
                osVersion = osStr,
                controllable = false,
                deviceRole = "controller",
            )

            var assignedVirtualIp: String? = null
            var observedThumbprint: String? = null
            val fetchedDevices: List<SyncedDeviceInfo> = try {
                val result = withContext(Dispatchers.IO) {
                    syncApi.checkinController(
                        serverUrl = acct.serverUrl,
                        sessionToken = token,
                        requestBody = req,
                        expectedThumbprint = acct.serverCertThumbprint,
                        allowTrustOnFirstUse = (acct.serverCertThumbprint == null),
                    )
                }
                assignedVirtualIp = result.device.virtualIpv4.takeIf { it.isNotEmpty() }
                observedThumbprint = result.observedCertThumbprint
                result.devices
            } catch (err: SyncApiException.ApiError) {
                if (err.statusCode != 404) throw err
                // Legacy sync servers do not implement /api/v1/controllers/checkin.
                // Read devices only so Android never registers as a controllable host device.
                withContext(Dispatchers.IO) {
                    syncApi.getDevices(
                        serverUrl = acct.serverUrl,
                        sessionToken = token,
                        expectedThumbprint = acct.serverCertThumbprint,
                        allowTrustOnFirstUse = (acct.serverCertThumbprint == null),
                    )
                }.devices
            }

            var nextSettings = _uiState.value.settings
            var nextAccount = nextSettings.account ?: acct
            if (assignedVirtualIp != null) {
                nextAccount = nextAccount.copy(assignedVirtualIpv4 = assignedVirtualIp)
                val nextEt = nextSettings.easyTier?.copy(
                    virtualIpv4 = "$assignedVirtualIp/24",
                    autoAssignIpv4 = false,
                )
                nextSettings = nextSettings.copy(account = nextAccount, easyTier = nextEt)
            } else {
                nextAccount = nextAccount.copy(assignedVirtualIpv4 = null)
                val nextEt = nextSettings.easyTier?.copy(
                    virtualIpv4 = null,
                    autoAssignIpv4 = true,
                )
                nextSettings = nextSettings.copy(account = nextAccount, easyTier = nextEt)
            }
            if (observedThumbprint != null && nextAccount.serverCertThumbprint == null) {
                nextAccount = nextAccount.copy(serverCertThumbprint = observedThumbprint)
                nextSettings = nextSettings.copy(account = nextAccount)
            }
            persistSettingsQuietly(nextSettings)

            val et = nextSettings.easyTier
            _uiState.update {
                it.copy(
                    settings = nextSettings,
                    syncedDevices = if (syncMutationVersion == startMutationVersion) fetchedDevices else it.syncedDevices,
                    manualEasyTierPeerUrl = et?.peerUrl ?: it.manualEasyTierPeerUrl,
                    manualEasyTierNetworkName = et?.networkName ?: it.manualEasyTierNetworkName,
                    manualEasyTierSecret = et?.networkSecret ?: it.manualEasyTierSecret,
                    manualEasyTierVirtualIpv4 = et?.virtualIpv4.orEmpty(),
                    manualEasyTierAutoAssign = et?.autoAssignIpv4 ?: it.manualEasyTierAutoAssign,
                )
            }

            rebuildUnifiedDevices()
            refreshEasyTierStatus()

            if (!silent) {
                val updated = _uiState.value
                val remoteCount = updated.remoteSyncedDevices.size
                val onlineCount = updated.onlineRemoteDeviceCount
                val feedback = if (assignedVirtualIp != null) {
                    "同步成功：控制端虚拟 IP $assignedVirtualIp，共 $remoteCount 台可控设备（$onlineCount 台在线）。"
                } else {
                    "同步成功：共 $remoteCount 台可控设备（$onlineCount 台在线）。"
                }
                _uiState.update {
                    it.copy(
                        syncAccountFeedback = feedback,
                        syncAccountFeedbackIsError = false,
                    )
                }
                showBanner("已同步：$onlineCount 台在线 / 共 $remoteCount 台可控设备。", RDBadgeTone.READY)
            }
        } catch (err: SyncApiException.CertificateMismatch) {
            _uiState.update {
                it.copy(
                    showResetTlsTrustButton = true,
                    pendingTlsMismatchPrompt = TlsFingerprintMismatchPrompt(
                        expectedThumbprint = err.expectedThumbprint,
                        actualThumbprint = err.actualThumbprint,
                    ),
                )
            }
            if (!silent) {
                _uiState.update {
                    it.copy(syncAccountFeedback = "同步失败：${err.message}", syncAccountFeedbackIsError = true)
                }
            }
        } catch (err: SyncApiException.ApiError) {
            if (err.statusCode == 401) {
                val updatedAccount = acct.copy(protectedSessionToken = "")
                val updatedSettings = _uiState.value.settings.copy(account = updatedAccount)
                persistSettingsQuietly(updatedSettings)
                _uiState.update {
                    it.copy(
                        settings = updatedSettings,
                        syncedDevices = emptyList(),
                        syncAccountFeedback = "账号会话已过期，请重新输入密码登录。",
                        syncAccountFeedbackIsError = true,
                    )
                }
                rebuildUnifiedDevices()
                showBanner("账号会话已过期，请前往「网络与账号」重新登录。", RDBadgeTone.WARNING)
                return
            }
            if (!silent) {
                _uiState.update {
                    it.copy(syncAccountFeedback = "同步失败：${err.message}", syncAccountFeedbackIsError = true)
                }
            }
        } catch (err: Exception) {
            if (!silent) {
                _uiState.update {
                    it.copy(syncAccountFeedback = "同步失败：${err.message ?: "网络异常"}", syncAccountFeedbackIsError = true)
                }
            }
        } finally {
            _uiState.update { it.copy(isSyncingDevices = false) }
        }
    }

    fun logoutAccount() {
        viewModelScope.launch {
            val acct = _uiState.value.settings.account
            val token = acct?.let { SecretProtector.tryUnprotect(it.protectedSessionToken) }
            if (acct != null && !token.isNullOrEmpty()) {
                withContext(Dispatchers.IO) {
                    try {
                        syncApi.logout(acct.serverUrl, token, acct.serverCertThumbprint)
                    } catch (_: Exception) {
                    }
                }
            }
            val preservedUrl = acct?.serverUrl.orEmpty()
            val updatedSettings = _uiState.value.settings.copy(account = null)
            persistSettingsQuietly(updatedSettings)
            _uiState.update {
                it.copy(
                    settings = updatedSettings,
                    syncedDevices = emptyList(),
                    syncServerUrlInput = preservedUrl,
                    syncAccountFeedback = "已退出同步账号。",
                    syncAccountFeedbackIsError = false,
                )
            }
            stopEasyTier(silent = true)
            rebuildUnifiedDevices()
            showBanner("已退出同步账号。", RDBadgeTone.NEUTRAL)
        }
    }

    // MARK: - EasyTier No-Tun Control

    private suspend fun ensureEasyTierStartedIfConfigured() {
        if (!easyTierBridge.isAvailable || _uiState.value.easyTierRunning) return
        val et = _uiState.value.settings.easyTier ?: return
        if (!et.enabled || et.networkName.isEmpty() || et.networkSecret.isEmpty()) return
        startEasyTier(silent = true)
    }

    fun startEasyTier(silent: Boolean = false) {
        viewModelScope.launch {
            if (!easyTierBridge.isAvailable) {
                _uiState.update { it.copy(easyTierDetailMessage = "未链接 libeasytier_ffi.so（等待原生库构建）") }
                if (!silent) {
                    showBanner("当前构建未包含 EasyTier FFI 原生库，请使用局域网直连或重新打包。", RDBadgeTone.WARNING)
                }
                return@launch
            }
            val state = _uiState.value
            val config = state.settings.easyTier
            if (config == null || config.networkName.isEmpty() || config.networkSecret.isEmpty()) {
                if (!silent) {
                    showBanner("请先登录同步账号或展开填写手动组网参数。", RDBadgeTone.WARNING)
                }
                return@launch
            }

            try {
                val rawTargetIp = activeTunnelTargetIp
                    ?: state.remoteSyncedDevices.firstOrNull { it.isOnline && it.virtualIpv4.isNotEmpty() }?.virtualIpv4
                val targetIp = rawTargetIp?.let { EasyTierPeerHelpers.stripCidrSuffix(it).trim() }?.ifEmpty { null }
                val noTunCfg = buildNoTunConfig(
                    config = config,
                    targetVirtualIp = targetIp,
                    sunshinePort = activeTunnelSunshinePort,
                    agentPort = activeTunnelAgentPort,
                )
                withContext(Dispatchers.IO) {
                    if (!easyTierBridge.isRunning || easyTierBridge.currentConfig != noTunCfg) {
                        easyTierBridge.start(noTunCfg)
                    }
                }
                activeTunnelTargetIp = targetIp
                _uiState.update {
                    it.copy(
                        easyTierRunning = true,
                        easyTierDetailMessage = "EasyTier no-tun 隧道运行中（无需 VPN 权限）",
                    )
                }
                delay(350L)
                refreshEasyTierStatus()
                if (!silent) {
                    showBanner("EasyTier no-tun 虚拟组网已启动。", RDBadgeTone.READY)
                }
            } catch (e: Exception) {
                val msg = "EasyTier 启动失败：${e.message ?: "未知错误"}"
                _uiState.update { it.copy(easyTierRunning = false, easyTierDetailMessage = msg) }
                if (!silent) showBanner(msg, RDBadgeTone.DANGER)
            }
        }
    }

    fun stopEasyTier(silent: Boolean = false) {
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                try {
                    easyTierBridge.stop()
                } catch (_: Exception) {
                }
            }
            activeTunnelTargetIp = null
            _uiState.update {
                it.copy(
                    easyTierRunning = false,
                    easyTierPeerRows = emptyList(),
                    easyTierDetailMessage = "EasyTier no-tun 隧道已停止",
                )
            }
            if (!silent) {
                showBanner("已停止 EasyTier 虚拟组网。", RDBadgeTone.NEUTRAL)
            }
        }
    }

    fun saveManualEasyTierConfig() {
        val state = _uiState.value
        val draft = EasyTierConfig(
            enabled = true,
            networkName = state.manualEasyTierNetworkName.trim(),
            networkSecret = state.manualEasyTierSecret.trim(),
            virtualIpv4 = if (state.manualEasyTierAutoAssign) null else state.manualEasyTierVirtualIpv4.trim(),
            autoAssignIpv4 = state.manualEasyTierAutoAssign,
            peerUrl = state.manualEasyTierPeerUrl.trim(),
            fallbackPeerUrl = state.settings.easyTier?.fallbackPeerUrl,
            enableRelayFallback = true,
            autoStartWithApp = true,
        )
        try {
            val validated = EasyTierConfig.validate(draft)
            val updatedSettings = state.settings.copy(easyTier = validated)
            settingsStore.save(updatedSettings)
            _uiState.update {
                it.copy(
                    settings = updatedSettings,
                    easyTierFeedback = "组网参数已保存。",
                )
            }
            showBanner("EasyTier no-tun 组网参数已保存。", RDBadgeTone.READY)
        } catch (e: Exception) {
            _uiState.update { it.copy(easyTierFeedback = e.message ?: "组网参数无效。") }
        }
    }

    fun refreshEasyTierStatus() {
        viewModelScope.launch {
            val avail = easyTierBridge.isAvailable
            if (!avail) {
                _uiState.update {
                    it.copy(easyTierAvailable = false, easyTierDetailMessage = "未链接 EasyTier FFI 原生库")
                }
                return@launch
            }
            val infos = withContext(Dispatchers.IO) {
                try {
                    easyTierBridge.collectNetworkInfos()
                } catch (_: Exception) {
                    emptyList()
                }
            }
            val primary = infos.firstOrNull()
            val running = easyTierBridge.isRunning || (primary?.running == true)
            val localIp = infos.mapNotNull { it.localVirtualIpv4 }.firstOrNull { it.isNotEmpty() }
            val allPeers = infos.flatMap { it.peers }
            val detail = when {
                running -> "no-tun 运行中 · 已发现 ${allPeers.size} 个节点"
                !primary?.errorMessage.isNullOrEmpty() -> "EasyTier 异常：${primary?.errorMessage}"
                else -> "EasyTier no-tun 未启动"
            }
            val rows = buildEasyTierPeerRows(allPeers)
            _uiState.update {
                it.copy(
                    easyTierAvailable = true,
                    easyTierRunning = running,
                    easyTierVirtualIpv4 = localIp ?: it.easyTierVirtualIpv4,
                    easyTierDetailMessage = detail,
                    easyTierPeerRows = rows,
                )
            }
            rebuildUnifiedDevices()
        }
    }

    private suspend fun configureAndAwaitNoTunTunnel(
        targetVirtualIp: String,
        sunshinePort: Int,
        agentPort: Int,
    ): Pair<Boolean, String?> {
        val cleanTargetIp = EasyTierPeerHelpers.stripCidrSuffix(targetVirtualIp).trim()
        if (cleanTargetIp.isEmpty()) {
            return false to "目标设备缺少有效的 EasyTier 虚拟 IP。"
        }
        val state = _uiState.value
        val config = state.settings.easyTier
        if (!easyTierBridge.isAvailable) {
            return false to "当前构建未包含 EasyTier FFI 原生库，无法建立 no-tun 隧道。"
        }
        if (config == null || config.networkName.isEmpty() || config.networkSecret.isEmpty()) {
            return false to "尚未配置 EasyTier 组网参数，请先登录同步账号或手动填写组网信息。"
        }

        val needsReconfigure = !state.easyTierRunning ||
            !activeTunnelTargetIp.equals(cleanTargetIp, ignoreCase = true) ||
            activeTunnelSunshinePort != sunshinePort ||
            activeTunnelAgentPort != agentPort

        if (needsReconfigure) {
            try {
                withContext(Dispatchers.IO) {
                    val mesh = state.settings.account?.meshConfig
                    if (mesh != null) {
                        easyTierBridge.reconfigure(
                            targetVirtualIp = cleanTargetIp,
                            sunshinePort = sunshinePort,
                            agentPort = agentPort,
                            meshConfig = mesh,
                            assignedVirtualIp = state.settings.account?.assignedVirtualIpv4,
                            hostname = state.localDisplayName,
                        )
                    } else {
                        val noTunCfg = buildNoTunConfig(
                            config = config,
                            targetVirtualIp = cleanTargetIp,
                            sunshinePort = sunshinePort,
                            agentPort = agentPort,
                        )
                        easyTierBridge.start(noTunCfg)
                    }
                }
                activeTunnelTargetIp = cleanTargetIp
                activeTunnelSunshinePort = sunshinePort
                activeTunnelAgentPort = agentPort
                _uiState.update { it.copy(easyTierRunning = true) }
            } catch (e: Exception) {
                return false to "EasyTier no-tun 端口转发配置失败：${e.message ?: "未知错误"}"
            }
        }

        var lastLocalIp: String? = null
        var lastPeerCount = 0
        repeat(48) { attempt ->
            val infos = withContext(Dispatchers.IO) {
                try {
                    easyTierBridge.collectNetworkInfos()
                } catch (_: Exception) {
                    emptyList()
                }
            }
            val localIpv4 = infos.mapNotNull { it.localVirtualIpv4 }
                .map { EasyTierPeerHelpers.stripCidrSuffix(it).trim() }
                .firstOrNull { it.isNotEmpty() }
            if (localIpv4 != null) {
                lastLocalIp = localIpv4
                _uiState.update { it.copy(easyTierVirtualIpv4 = localIpv4) }
            }
            val peers = infos.flatMap { it.peers }
            lastPeerCount = peers.size
            val hasPeer = peers.any {
                !it.isSelf && EasyTierPeerHelpers.stripCidrSuffix(it.virtualIpv4).equals(cleanTargetIp, ignoreCase = true)
            }
            if (localIpv4 != null && hasPeer) {
                return true to null
            }
            if (attempt >= 2) {
                val msg = if (localIpv4 == null) {
                    "正在等待 EasyTier 分配本机虚拟 IP…"
                } else {
                    "虚拟 IP $localIpv4 已就绪，正在等待发现节点 $cleanTargetIp…"
                }
                _uiState.update { it.copy(connectingStatusMessage = msg) }
            }
            delay(250L)
        }
        val reason = if (lastLocalIp != null) {
            "EasyTier 隧道尚未发现目标节点 $cleanTargetIp 的路由（本机虚拟 IP：$lastLocalIp，已发现 $lastPeerCount 个节点），请确认目标主机在线并重试。"
        } else {
            "EasyTier 尚未分配本机虚拟 IP（DHCP 初始化中，已发现 $lastPeerCount 个节点），请等待数秒后重试连接。"
        }
        return false to reason
    }

    private fun buildNoTunConfig(
        config: EasyTierConfig,
        targetVirtualIp: String?,
        sunshinePort: Int,
        agentPort: Int,
    ): EasyTierNoTunConfig {
        val state = _uiState.value
        val assignedOrStatic = if (config.autoAssignIpv4) {
            state.settings.account?.assignedVirtualIpv4
        } else {
            config.virtualIpv4 ?: state.settings.account?.assignedVirtualIpv4
        }
        return EasyTierNoTunConfigBuilder.build(
            networkName = config.networkName,
            networkSecret = config.networkSecret,
            peerUrls = config.getEffectivePeerUrls(),
            assignedVirtualIp = assignedOrStatic,
            targetVirtualIp = targetVirtualIp,
            sunshinePort = sunshinePort,
            agentPort = agentPort,
            hostname = state.localDisplayName,
        )
    }

    fun addPeerAsDevice(row: EasyTierPeerRow) {
        val host = row.peer.virtualIpv4.trim()
        if (host.isEmpty()) return
        val name = if (row.peer.hostname.isEmpty()) "节点 $host" else row.peer.hostname.take(40)
        try {
            val state = _uiState.value
            val profile = DeviceProfile.create(
                name = name,
                hostAddress = host,
                stream = state.activeStreamOptions,
            )
            val updatedDevices = state.settings.devices + profile
            val updatedSettings = state.settings.copy(devices = updatedDevices)
            settingsStore.save(updatedSettings)
            _uiState.update { it.copy(settings = updatedSettings) }
            rebuildUnifiedDevices()
            val refreshedRows = buildEasyTierPeerRows(_uiState.value.easyTierPeerRows.map { it.peer })
            _uiState.update { it.copy(easyTierPeerRows = refreshedRows) }
            showBanner("已将节点「$name」($host) 添加至我的设备。", RDBadgeTone.READY)
        } catch (e: Exception) {
            showBanner("添加节点失败：${e.message ?: "未知错误"}", RDBadgeTone.DANGER)
        }
    }

    private fun buildEasyTierPeerRows(peers: List<EasyTierPeerInfo>): List<EasyTierPeerRow> {
        val state = _uiState.value
        val localV4 = state.effectiveLocalVirtualIpv4
        val assignedV4 = state.settings.account?.assignedVirtualIpv4
        val localHost = state.localNetworkInfo.hostName

        return peers.mapIndexed { idx, peer ->
            val isSelf = DeviceIdentityHelper.isLocalPeer(
                peer = peer,
                localVirtualIpv4 = localV4,
                assignedVirtualIpv4 = assignedV4,
                localHostName = localHost,
            )
            val cls = DeviceIdentityHelper.classifyPeer(
                peer = peer,
                isSelf = isSelf,
                syncedDevices = state.syncedDevices,
                localDevices = state.settings.devices,
            )
            val (badgeText, tone) = when {
                isSelf -> EasyTierPeerHelpers.CONNECTION_TYPE_SELF to RDBadgeTone.ACCENT
                peer.connectionType == EasyTierPeerHelpers.CONNECTION_TYPE_P2P ->
                    EasyTierPeerHelpers.CONNECTION_TYPE_P2P to RDBadgeTone.READY
                peer.connectionType == EasyTierPeerHelpers.CONNECTION_TYPE_RELAY ->
                    EasyTierPeerHelpers.CONNECTION_TYPE_RELAY to RDBadgeTone.WARNING
                else -> (peer.connectionType.ifEmpty { EasyTierPeerHelpers.CONNECTION_TYPE_UNKNOWN }) to RDBadgeTone.NEUTRAL
            }
            val latText = peer.latencyMs?.let { String.format("%.1f ms", it) } ?: "--"
            val protoText = peer.protocolName.ifEmpty { if (isSelf) "local" else "--" }
            val displayHost = peer.hostname.ifEmpty { if (isSelf) state.localDisplayName else "未命名节点" }
            val displayIp = peer.virtualIpv4.ifEmpty { "等待分配 IP" }

            EasyTierPeerRow(
                id = "$idx-${peer.hostname}-${peer.virtualIpv4}",
                peer = peer,
                isSelf = isSelf,
                classification = cls,
                displayHostname = displayHost,
                displayVirtualIpv4 = displayIp,
                connectionBadgeText = badgeText,
                connectionBadgeTone = tone,
                latencyText = latText,
                protocolText = protoText,
            )
        }
    }

    // MARK: - Helpers

    fun copyToClipboard(text: String) {
        val cm = app.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        cm.setPrimaryClip(ClipData.newPlainText("RemoteDesk", text))
    }

    private fun persistSettingsQuietly(settings: AppSettings) {
        try {
            settingsStore.save(settings)
        } catch (_: Exception) {
        }
    }

    private fun makeGameStreamClient(): GameStreamClient {
        val id = cachedIdentity ?: GameStreamIdentity.loadOrCreate(app).also { cachedIdentity = it }
        return GameStreamClient(identity = id)
    }

    private fun isPrivateMeshIp(host: String): Boolean {
        val parts = host.split('.').mapNotNull { it.toIntOrNull() }
        if (parts.size != 4) return false
        return parts[0] == 10 || (parts[0] == 100 && parts[1] in 64..127)
    }

    private fun queryLocalNetworkInfo(): LocalNetworkInfo {
        val v4 = mutableListOf<String>()
        val v6 = mutableListOf<String>()
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces()
            while (interfaces != null && interfaces.hasMoreElements()) {
                val nif = interfaces.nextElement()
                if (!nif.isUp || nif.isLoopback) continue
                val addrs = nif.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr.isLoopbackAddress || addr.isLinkLocalAddress) continue
                    val hostAddr = addr.hostAddress?.substringBefore('%') ?: continue
                    if (addr is Inet4Address) {
                        if (!hostAddr.startsWith("169.254.") && hostAddr !in v4) {
                            v4.add(hostAddr)
                        }
                    } else if (addr is Inet6Address) {
                        if (!hostAddr.startsWith("fe80", ignoreCase = true) && hostAddr !in v6) {
                            v6.add(hostAddr)
                        }
                    }
                }
            }
        } catch (_: Exception) {
        }
        val modelName = Build.MODEL?.trim().takeIf { !it.isNullOrEmpty() } ?: "Android"
        return LocalNetworkInfo(
            hostName = modelName,
            ipv4Addresses = v4,
            ipv6Addresses = v6,
        )
    }

    private data class BadgeResolution(
        val text: String,
        val tone: RDBadgeTone,
        val isBusy: Boolean,
        val busyDetail: String?,
    )

    companion object {
        private const val PREFS_NAME = "remotedesk_ui_prefs"
        private const val KEY_STABLE_DEVICE_KEY = "stable_local_device_key"
        private const val KEY_THEME_MODE = "theme_mode"
        private const val KEY_TOUCH_MODE = "default_touch_mode"
        private const val KEY_HUD_VISIBLE = "hud_visible_by_default"
        private const val KEY_PREFER_LANDSCAPE = "prefer_landscape_session"
        private const val KEY_TRACKPAD_SENSITIVITY = "trackpad_sensitivity"

        private fun parseOsBadge(osVersion: String?): String? {
            val raw = osVersion?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val lower = raw.lowercase()
            return when {
                lower.contains("windows") || lower.contains("win32") -> "Windows"
                lower.contains("darwin") || lower.contains("macos") || lower.contains("os x") -> "macOS"
                lower.contains("android") -> "Android"
                lower.contains("ios") || lower.contains("ipados") -> "iOS"
                lower.contains("ubuntu") || lower.contains("linux") || lower.contains("debian") -> "Linux"
                else -> raw.take(12)
            }
        }

        private fun resolveCloudDeviceBadge(
            synced: SyncedDeviceInfo,
            peers: List<EasyTierPeerInfo>,
            lockStatus: DeviceLockStatus,
            isControlledByMe: Boolean,
        ): BadgeResolution {
            if (lockStatus == DeviceLockStatus.BEING_CONTROLLED && !isControlledByMe) {
                val byName = synced.controlledByDeviceName ?: "其他设备"
                return BadgeResolution("被远控中", RDBadgeTone.WARNING, true, "正被「$byName」远控")
            }
            if (lockStatus == DeviceLockStatus.CONTROLLING) {
                val target = synced.controllingTargetDeviceName ?: "其他设备"
                return BadgeResolution("正在远控", RDBadgeTone.PURPLE, true, "正在远控「$target」")
            }
            if (!synced.isOnline) {
                return BadgeResolution("离线", RDBadgeTone.NEUTRAL, false, null)
            }
            val peer = peers.firstOrNull {
                !it.isSelf && it.virtualIpv4.equals(synced.virtualIpv4, ignoreCase = true)
            }
            if (peer != null) {
                if (peer.connectionType == EasyTierPeerHelpers.CONNECTION_TYPE_P2P) {
                    return BadgeResolution("直连 P2P", RDBadgeTone.READY, false, null)
                }
                if (peer.connectionType == EasyTierPeerHelpers.CONNECTION_TYPE_RELAY) {
                    return BadgeResolution("中继 Relay", RDBadgeTone.WARNING, false, null)
                }
            }
            return BadgeResolution(
                text = if (synced.sunshineReady) "在线就绪" else "在线",
                tone = if (synced.sunshineReady) RDBadgeTone.READY else RDBadgeTone.ACCENT,
                isBusy = false,
                busyDetail = null,
            )
        }
    }
}
