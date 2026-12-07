package com.remotedesk.android.ui.session

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.view.KeyEvent
import android.view.Surface
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.ContentPasteGo
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.HelpOutline
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.KeyboardCommandKey
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Mouse
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.RestartAlt
import androidx.compose.material.icons.rounded.ScreenRotation
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.TouchApp
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material.icons.rounded.VolumeOff
import androidx.compose.material.icons.rounded.VolumeUp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.remotedesk.android.gamestream.AutoPairOrchestrator
import com.remotedesk.android.gamestream.GameStreamClient
import com.remotedesk.android.gamestream.GameStreamIdentity
import com.remotedesk.android.gamestream.GameStreamLaunchResult
import com.remotedesk.android.models.AgentClipboardSetRequestDto
import com.remotedesk.android.models.StreamMetrics
import com.remotedesk.android.models.StreamOptions
import com.remotedesk.android.models.StreamQualityPreset
import com.remotedesk.android.models.VideoCodecPreference
import com.remotedesk.android.network.AgentPeerClient
import com.remotedesk.android.network.SyncApiClient
import com.remotedesk.android.policies.AndroidKeyMapper
import com.remotedesk.android.policies.AndroidStickyModifiers
import com.remotedesk.android.policies.RtspUrlRewriter
import com.remotedesk.android.policies.StreamViewportMapper
import com.remotedesk.android.security.CryptoHexHelpers
import com.remotedesk.android.streaming.StreamSessionManager
import com.remotedesk.android.ui.theme.RDCapsuleButton
import com.remotedesk.android.ui.theme.RDCapsuleTone
import com.remotedesk.android.ui.viewmodel.ActiveMobileSessionLaunch
import com.remotedesk.android.ui.viewmodel.AndroidTouchMode as VmTouchMode
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.UUID
import kotlin.math.abs
import kotlin.math.roundToInt

enum class SessionSheetKind {
    QUALITY,
    CLIPBOARD,
    HELP,
}

data class PendingPowerAction(
    val action: String,
    val label: String,
)

data class RemoteSessionUiState(
    val currentOptions: StreamOptions,
    val draftOptions: StreamOptions,
    val codecCapabilityHint: String,
    val touchMode: VmTouchMode,
    val trackpadSensitivity: Float,
    val stickyModifiers: AndroidStickyModifiers = AndroidStickyModifiers(),
    val isImeKeyboardActive: Boolean = false,
    val isHotkeyStripVisible: Boolean = false,
    val currentZoomScale: Float = 1.0f,
    val isMuted: Boolean = false,
    val isHudVisible: Boolean,
    val autoMatchResolution: Boolean,
    val clipboardSyncEnabled: Boolean,
    val privacyEnabled: Boolean = false,
    val activeSheet: SessionSheetKind? = null,
    val pendingPowerAction: PendingPowerAction? = null,
    val statusDotColor: Color = Color(0xFFFF9F0A),
    val showStatusCard: Boolean = true,
    val statusCardTitle: String = "正在初始化原生串流引擎…",
    val statusCardDetail: String = "",
    val statusCardShowRetry: Boolean = false,
    val toastMessage: String? = null,
    val latestMetrics: StreamMetrics = StreamMetrics(),
    val activeSession: StreamSessionManager? = null,
) {
    val qualitySummaryLabel: String
        get() {
            val resTag = when (currentOptions.width to currentOptions.height) {
                3840 to 2160 -> "4K"
                2560 to 1440 -> "2K"
                2560 to 1600 -> "2.5K"
                1920 to 1080 -> "1080p"
                1280 to 720 -> "720p"
                else -> "${currentOptions.width}×${currentOptions.height}"
            }
            return "$resTag ${currentOptions.fps}"
        }
}

class RemoteSessionController(
    private val appContext: Context,
    val launch: ActiveMobileSessionLaunch,
    initialTouchMode: VmTouchMode,
    trackpadSensitivity: Float,
    initialHudVisible: Boolean,
    autoMatchResolution: Boolean,
    autoSyncClipboard: Boolean,
    private val onStreamOptionsChanged: (StreamOptions) -> Unit,
    private val onSessionPrefsChanged: (Boolean, Boolean) -> Unit,
    private val onRequestDismiss: () -> Unit,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val clipboardManager = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    private val sessionId = UUID.randomUUID().toString().replace("-", "").lowercase()

    private val peerClient: AgentPeerClient? = if (launch.peerContext != null) AgentPeerClient() else null
    private val syncApiClient: SyncApiClient? = if (
        launch.lockContext != null &&
        !launch.lockContext.syncServerUrl.isNullOrEmpty() &&
        !launch.lockContext.syncSessionToken.isNullOrEmpty() &&
        !launch.lockContext.targetDeviceKey.isNullOrEmpty()
    ) {
        SyncApiClient()
    } else {
        null
    }

    private var identity: GameStreamIdentity? = null
    private var gsClient: GameStreamClient? = null

    private val initialOptions = StreamOptions.normalize(launch.device.stream)
    private val capabilityProbe = StreamSessionManager()

    private val _uiState = MutableStateFlow(
        RemoteSessionUiState(
            currentOptions = initialOptions,
            draftOptions = initialOptions,
            codecCapabilityHint = StreamViewportMapper.formatCapabilitySummary(capabilityProbe.querySupportedCodecs()),
            touchMode = initialTouchMode,
            trackpadSensitivity = trackpadSensitivity,
            isHudVisible = initialHudVisible,
            autoMatchResolution = autoMatchResolution,
            clipboardSyncEnabled = autoSyncClipboard,
        ),
    )
    val uiState: StateFlow<RemoteSessionUiState> = _uiState.asStateFlow()

    val hasPeerChannel: Boolean get() = launch.peerContext != null
    val linkHint: String get() = launch.linkHint.ifEmpty { "直连" }

    var hostView: RemoteStreamHostView? = null
    private var currentSurface: Surface? = null
    private var surfaceDeferred = CompletableDeferred<Surface>()

    private var connectionGeneration = 0
    private var connectJob: Job? = null
    private var connectWatchdogJob: Job? = null
    private var firstFrameWatchdogJob: Job? = null
    private var heartbeatJob: Job? = null
    private var clipboardJob: Job? = null
    private var toastJob: Job? = null

    private var isClosing = false
    private var displayOverrideApplied = false
    private var displayApplyAttempted = false
    private var launchedRemoteStream = false
    private var firstFrameReceived = false
    private var syncLockAcquired = false
    private var peerChannelReachable = true
    private var currentConnectStage = "初始化原生串流引擎"
    private var peerLockAcquired = false
    private var lastClipboardSha256: String? = null
    private var lastLocalClipboardText: String? = null

    fun onSurfaceReady(surface: Surface) {
        currentSurface = surface
        if (!surfaceDeferred.isCompleted) {
            surfaceDeferred.complete(surface)
        }
    }

    fun onSurfaceSizeChanged(width: Int, height: Int) {
        _uiState.value.activeSession?.resize(width, height)
    }

    fun onSurfaceDestroyed() {
        currentSurface = null
        surfaceDeferred = CompletableDeferred()
    }

    fun start() {
        lastLocalClipboardText = readLocalClipboardText()
        if (hasPeerChannel && _uiState.value.clipboardSyncEnabled) {
            startClipboardPolling()
        }
        startOrReconnect(cancelExisting = false)
    }

    fun startOrReconnect(cancelExisting: Boolean) {
        connectionGeneration += 1
        val gen = connectionGeneration
        connectJob?.cancel()
        cancelWatchdogs()
        firstFrameReceived = false
        launchedRemoteStream = false

        val old = _uiState.value.activeSession
        if (old != null) {
            _uiState.update { it.copy(activeSession = null) }
            hostView?.session = null
            scope.launch(Dispatchers.IO) { old.stop() }
        }

        connectJob = scope.launch {
            runConnectFlow(generation = gen, cancelExisting = cancelExisting)
        }
    }

    fun cancelAndDisconnect() {
        cancelWatchdogs()
        connectJob?.cancel()
        cleanupAndClose()
        onRequestDismiss()
    }

    fun cleanupAndClose() {
        if (isClosing) return
        isClosing = true
        connectJob?.cancel()
        cancelWatchdogs()
        clipboardJob?.cancel()
        heartbeatJob?.cancel()
        toastJob?.cancel()

        val sess = _uiState.value.activeSession
        _uiState.update { it.copy(activeSession = null) }
        hostView?.session = null

        val pCtx = launch.peerContext
        val pClient = peerClient
        val lCtx = launch.lockContext
        val sClient = syncApiClient
        val gClient = gsClient
        val host = launch.targetHost
        val sid = sessionId
        val restoreNeeded = pCtx != null && (displayOverrideApplied || displayApplyAttempted || _uiState.value.autoMatchResolution)
        val privacyWasOn = _uiState.value.privacyEnabled
        val hadSync = syncLockAcquired
        val hadPeer = peerLockAcquired
        val cancelRemote = launchedRemoteStream

        syncLockAcquired = false
        peerLockAcquired = false
        displayOverrideApplied = false
        displayApplyAttempted = false
        launchedRemoteStream = false

        CoroutineScope(Dispatchers.IO).launch {
            sess?.stop()
            if (cancelRemote && gClient != null) {
                gClient.cancelSession(host)
            }
            if (privacyWasOn && pClient != null && pCtx != null) {
                pClient.setPrivacyScreen(host, pCtx.agentPort, pCtx.agentAuthKey, false)
            }
            if (restoreNeeded && pClient != null && pCtx != null) {
                pClient.restoreDisplayMode(host, pCtx.agentPort, pCtx.agentAuthKey)
            }
            if (hadPeer && pClient != null && pCtx != null) {
                pClient.releaseSession(host, pCtx.agentPort, pCtx.agentAuthKey, sid)
            }
            if (hadSync && sClient != null && lCtx != null && lCtx.syncServerUrl != null && lCtx.syncSessionToken != null) {
                try {
                    sClient.releaseRemoteSession(
                        serverUrl = lCtx.syncServerUrl,
                        sessionToken = lCtx.syncSessionToken,
                        sessionId = sid,
                        controllerDeviceKey = lCtx.localDeviceKey,
                        expectedThumbprint = lCtx.syncServerCertThumbprint,
                    )
                } catch (_: Exception) {
                }
            }
        }
        scope.cancel()
    }

    private suspend fun runConnectFlow(generation: Int, cancelExisting: Boolean) {
        peerChannelReachable = true
        val opts = _uiState.value.currentOptions
        setConnecting(
            "正在初始化原生串流引擎…",
            "目标主机 ${diagnosticRouteSummary()} · ${opts.width}×${opts.height} @ ${opts.fps}fps",
        )
        armConnectWatchdog(generation, timeoutSeconds = 25, phaseLabel = "控制通道握手")

        try {
            val id = identity ?: withContext(Dispatchers.IO) {
                GameStreamIdentity.loadOrCreate(appContext)
            }.also { identity = it }
            val client = gsClient ?: GameStreamClient(identity = id).also { gsClient = it }

            if (!cancelExisting || (!syncLockAcquired && !peerLockAcquired)) {
                setConnecting("正在锁定远控独占会话…", "核验 ${launch.device.name} 当前未被其他设备远控")
                val syncCheck = acquireSyncLock()
                if (!syncCheck.first) {
                    cleanupAfterConnectFailure(cancelRemoteStream = false)
                    setError("该设备当前不可被远控", syncCheck.second ?: "目标设备正处于远控会话中。")
                    return
                }
                val peerCheck = acquirePeerLock()
                if (!peerCheck.first) {
                    cleanupAfterConnectFailure(cancelRemoteStream = false)
                    setError("该设备当前不可被远控", peerCheck.second ?: "目标设备正处于远控会话中。")
                    return
                }
                startSessionHeartbeat()
            }

            if (isStale(generation)) return
            if (cancelExisting) {
                withContext(Dispatchers.IO) { client.cancelSession(launch.targetHost) }
            }
            if (isStale(generation)) return

            val pCtx = launch.peerContext
            val pClient = peerClient
            if (pCtx != null && pClient != null && _uiState.value.autoMatchResolution && peerChannelReachable) {
                displayApplyAttempted = true
                setConnecting("正在匹配远程显示器分辨率…", "${opts.width}×${opts.height} @ ${opts.fps}Hz")
                val disp = withContext(Dispatchers.IO) {
                    pClient.applyDisplayMode(
                        targetHost = launch.targetHost,
                        agentPort = pCtx.agentPort,
                        agentAuthKey = pCtx.agentAuthKey,
                        width = opts.width,
                        height = opts.height,
                        refreshRate = opts.fps,
                        sessionId = sessionId,
                    )
                }
                if (disp.ok && (disp.changed || disp.original != null)) {
                    displayOverrideApplied = true
                }
                if (disp.ok && disp.changed) {
                    disp.message?.takeIf { it.isNotEmpty() }?.let { showToast(it) }
                    delay(350L)
                }
            }

            if (isStale(generation)) return

            setConnecting("正在探测 ${launch.device.name}…", "查询主机信息 (${launch.targetHost}:47984/47989)")
            var serverInfo = withContext(Dispatchers.IO) { client.getServerInfo(launch.targetHost) }
            if (isStale(generation)) return

            if (pCtx == null && !syncLockAcquired && !cancelExisting && serverInfo.currentGameId != 0) {
                cleanupAfterConnectFailure(cancelRemoteStream = false)
                setError("目标设备正被远控", "目标主机当前已存在活跃远控会话。")
                return
            }

            if (serverInfo.currentGameId != 0 && !cancelExisting && (pCtx != null || syncLockAcquired)) {
                setConnecting("正在清理残留串流会话…", "重置 ${launch.device.name} 上次未正常结束的 Sunshine 会话")
                withContext(Dispatchers.IO) { client.cancelSession(launch.targetHost) }
                serverInfo = withContext(Dispatchers.IO) { client.getServerInfo(launch.targetHost) }
            }

            if (isStale(generation)) return

            if (serverInfo.pairStatus != 1) {
                if (pCtx != null && pClient != null) {
                    setConnecting("正在自动完成 ${launch.device.name} 安全配对…", "同账号零 PIN 静默授权中")
                    val orchestrator = AutoPairOrchestrator(pClient)
                    val clientName = launch.lockContext?.localDeviceName ?: "Android"
                    val pairRes = withContext(Dispatchers.IO) {
                        orchestrator.nativeAutoPair(
                            gsClient = client,
                            targetHost = launch.targetHost,
                            agentPort = pCtx.agentPort,
                            agentAuthKey = pCtx.agentAuthKey,
                            clientName = clientName,
                            securityPin = null,
                        )
                    }
                    if (isStale(generation)) return
                    if (!pairRes.isSuccess) {
                        cleanupAfterConnectFailure(cancelRemoteStream = false)
                        setError("自动配对失败", pairRes.message)
                        return
                    }
                    serverInfo = withContext(Dispatchers.IO) { client.getServerInfo(launch.targetHost) }
                } else {
                    cleanupAfterConnectFailure(cancelRemoteStream = false)
                    setError("目标主机尚未配对", "请返回设备列表点击「配对」完成首次 PIN 配对。")
                    return
                }
            }

            if (isStale(generation)) return

            setConnecting("正在获取远程桌面会话…", "读取 Sunshine 应用列表")
            val apps = withContext(Dispatchers.IO) { client.getAppList(launch.targetHost) }
            val targetApp = apps.firstOrNull { it.title.equals(launch.device.streamAppName, ignoreCase = true) }
                ?: apps.firstOrNull { it.title.equals("Desktop", ignoreCase = true) }
                ?: apps.firstOrNull()

            if (targetApp == null) {
                cleanupAfterConnectFailure(cancelRemoteStream = false)
                setError("未找到可串流的应用", "请检查目标电脑 Sunshine 配置，确保包含「Desktop」应用。")
                return
            }

            val shouldResume = (serverInfo.currentGameId == targetApp.id)
            setConnecting(
                if (shouldResume) "正在恢复 ${targetApp.title}" else "正在启动 ${targetApp.title}",
                "${opts.width}×${opts.height} @ ${opts.fps}fps · ${opts.bitrateMbps} Mbps",
            )

            val rawLaunch: GameStreamLaunchResult = withContext(Dispatchers.IO) {
                if (shouldResume) {
                    try {
                        client.launchOrResume(launch.targetHost, targetApp.id, opts.width, opts.height, opts.fps, true)
                    } catch (_: Exception) {
                        client.cancelSession(launch.targetHost)
                        client.launchOrResume(launch.targetHost, targetApp.id, opts.width, opts.height, opts.fps, false)
                    }
                } else {
                    client.launchOrResume(launch.targetHost, targetApp.id, opts.width, opts.height, opts.fps, false)
                }
            }
            launchedRemoteStream = true
            if (isStale(generation)) return

            val effectiveLaunch = if (launch.usingEasyTierTunnel) {
                RtspUrlRewriter.rewriteLaunchResult(rawLaunch, "127.0.0.1")
            } else {
                rawLaunch
            }

            val session = StreamSessionManager()
            val mask = withContext(Dispatchers.IO) { session.querySupportedCodecs() }
            val codecSelection = StreamViewportMapper.resolveEffectiveCodec(opts.codec, mask)
            if (codecSelection.fellBackToH264) {
                showToast("本机不支持所选编码，已自动回退至 H.264")
            }

            attachCallbacks(session, generation)
            _uiState.update { it.copy(activeSession = session) }

            val surface = currentSurface ?: surfaceDeferred.await()
            if (isStale(generation)) return

            val (viewW, viewH) = hostView?.currentSurfaceSize() ?: (1920 to 1080)
            val isRemoteNet = launch.usingEasyTierTunnel || !linkHint.contains("局域网")

            armConnectWatchdog(generation, timeoutSeconds = 25, phaseLabel = "加密媒体通道建立")
            setConnecting("正在建立加密音视频通道…", "握手 RTSP / ENet 媒体传输流 (${diagnosticRouteSummary()})")
            withContext(Dispatchers.IO) {
                session.start(
                    surface = surface,
                    viewportWidth = viewW,
                    viewportHeight = viewH,
                    host = launch.targetHost,
                    serverInfo = serverInfo,
                    launch = effectiveLaunch,
                    options = opts,
                    effectiveCodecNativeId = codecSelection.nativeCodecId,
                    isRemoteNetwork = isRemoteNet,
                )
            }

            if (isStale(generation)) {
                withContext(Dispatchers.IO) { session.stop() }
                return
            }

            session.setAudioMuted(_uiState.value.isMuted)
            session.setSharpening(opts.sharpeningPercent)
            hostView?.session = session
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (!isStale(generation)) {
                cleanupAfterConnectFailure(cancelRemoteStream = launchedRemoteStream)
                setError("远控连接失败", e.message ?: "未知错误")
            }
        }
    }

    private fun attachCallbacks(session: StreamSessionManager, generation: Int) {
        session.onStageChanged = { stage, name ->
            scope.launch {
                if (!isStale(generation)) {
                    setConnecting("正在连接 ${launch.device.name}", "握手阶段 $stage：$name")
                }
            }
        }
        session.onConnected = {
            scope.launch {
                if (!isStale(generation)) {
                    connectWatchdogJob?.cancel()
                    connectWatchdogJob = null
                    armFirstFrameWatchdog(generation)
                    _uiState.update {
                        it.copy(statusDotColor = Color(0xFF30D158), showStatusCard = false)
                    }
                    hostView?.requestFocus()
                    showToast("已连接 · ${_uiState.value.touchMode.displayName}模式 · 拖动悬浮胶囊可切换控制")
                }
            }
        }
        session.onDisconnected = { code, message ->
            scope.launch {
                if (!isStale(generation)) {
                    cleanupAfterConnectFailure(cancelRemoteStream = false)
                    _uiState.update { it.copy(statusDotColor = Color(0xFFFF453A)) }
                    val title = if (code == 0) "远控会话已结束" else "远控连接已断开 ($code)"
                    setError(title, message)
                }
            }
        }
        session.onConnectionQualityChanged = { isPoor ->
            scope.launch {
                if (!isStale(generation)) {
                    _uiState.update {
                        it.copy(statusDotColor = if (isPoor) Color(0xFFFF9F0A) else Color(0xFF30D158))
                    }
                    if (isPoor) {
                        showToast("网络波动较大，建议在「画质」中降低码率")
                    }
                }
            }
        }
        session.onStatsUpdated = { metrics ->
            scope.launch {
                if (!isStale(generation)) {
                    if (!firstFrameReceived && (metrics.renderedFps > 0 || metrics.receivedFps > 0)) {
                        firstFrameReceived = true
                        cancelWatchdogs()
                    }
                    val poor = metrics.rttMs > 120 || metrics.droppedFrames > 20
                    _uiState.update {
                        it.copy(
                            latestMetrics = metrics,
                            statusDotColor = if (poor) Color(0xFFFF9F0A) else Color(0xFF30D158),
                        )
                    }
                }
            }
        }
    }

    private fun diagnosticRouteSummary(): String {
        val vip = launch.targetVirtualIp?.trim().orEmpty()
        return if (launch.usingEasyTierTunnel && vip.isNotEmpty()) {
            "${launch.targetHost} → $vip ($linkHint)"
        } else {
            "${launch.targetHost} ($linkHint)"
        }
    }

    private fun armConnectWatchdog(generation: Int, timeoutSeconds: Int = 25, phaseLabel: String = "加密媒体通道建立") {
        connectWatchdogJob?.cancel()
        connectWatchdogJob = scope.launch {
            delay(timeoutSeconds * 1000L)
            handleWatchdogTimeout(
                generation = generation,
                title = "远控连接超时",
                detail = "$timeoutSeconds 秒内未能完成$phaseLabel（卡在：$currentConnectStage，路径：${diagnosticRouteSummary()}），已自动释放远控锁并清理会话，请重试连接。",
            )
        }
    }

    private fun armFirstFrameWatchdog(generation: Int) {
        firstFrameWatchdogJob?.cancel()
        firstFrameWatchdogJob = scope.launch {
            delay(12_000L)
            handleWatchdogTimeout(
                generation = generation,
                title = "等待首帧画面超时",
                detail = "已握手但 12 秒内未收到视频帧（路径：${diagnosticRouteSummary()}），已自动释放远控锁，请检查 UDP 47998-48010 端口后重试。",
            )
        }
    }

    private fun cancelWatchdogs() {
        connectWatchdogJob?.cancel()
        connectWatchdogJob = null
        firstFrameWatchdogJob?.cancel()
        firstFrameWatchdogJob = null
    }

    private suspend fun handleWatchdogTimeout(generation: Int, title: String, detail: String) {
        if (isStale(generation) || firstFrameReceived) return
        connectionGeneration += 1
        connectJob?.cancel()
        cancelWatchdogs()
        val old = _uiState.value.activeSession
        _uiState.update { it.copy(activeSession = null) }
        hostView?.session = null
        if (old != null) {
            withContext(Dispatchers.IO) { old.stop() }
        }
        cleanupAfterConnectFailure(cancelRemoteStream = launchedRemoteStream)
        setError(title, detail)
    }

    private suspend fun cleanupAfterConnectFailure(cancelRemoteStream: Boolean) {
        cancelWatchdogs()
        heartbeatJob?.cancel()
        val old = _uiState.value.activeSession
        _uiState.update { it.copy(activeSession = null) }
        hostView?.session = null
        if (old != null) {
            withContext(Dispatchers.IO) { old.stop() }
        }
        if (cancelRemoteStream && gsClient != null) {
            launchedRemoteStream = false
            withContext(Dispatchers.IO) { gsClient?.cancelSession(launch.targetHost) }
        }
        val pCtx = launch.peerContext
        val pClient = peerClient
        if (pCtx != null && pClient != null) {
            if (_uiState.value.privacyEnabled) {
                _uiState.update { it.copy(privacyEnabled = false) }
                withContext(Dispatchers.IO) {
                    pClient.setPrivacyScreen(launch.targetHost, pCtx.agentPort, pCtx.agentAuthKey, false)
                }
            }
            if (displayOverrideApplied || displayApplyAttempted) {
                displayOverrideApplied = false
                displayApplyAttempted = false
                withContext(Dispatchers.IO) {
                    pClient.restoreDisplayMode(launch.targetHost, pCtx.agentPort, pCtx.agentAuthKey)
                }
            }
        }
        releasePeerLock()
        releaseSyncLock()
    }

    private fun isStale(generation: Int): Boolean =
        isClosing || generation != connectionGeneration

    // MARK: - Quick Controls Actions

    fun toggleTouchMode() {
        val next = if (_uiState.value.touchMode == VmTouchMode.TRACKPAD) VmTouchMode.DIRECT_TOUCH else VmTouchMode.TRACKPAD
        _uiState.update { it.copy(touchMode = next) }
        showToast("已切换至「${next.displayName}」模式")
    }

    fun toggleImeKeyboard() {
        val next = !_uiState.value.isImeKeyboardActive
        _uiState.update { it.copy(isImeKeyboardActive = next) }
        hostView?.setImeKeyboardVisible(next)
    }

    fun setImeActiveFromHost(active: Boolean) {
        _uiState.update { it.copy(isImeKeyboardActive = active) }
    }

    fun toggleHotkeyStrip() {
        _uiState.update { it.copy(isHotkeyStripVisible = !it.isHotkeyStripVisible) }
    }

    fun toggleStickyCtrl() = _uiState.update {
        it.copy(stickyModifiers = it.stickyModifiers.copy(ctrl = !it.stickyModifiers.ctrl))
    }

    fun toggleStickyAlt() = _uiState.update {
        it.copy(stickyModifiers = it.stickyModifiers.copy(alt = !it.stickyModifiers.alt))
    }

    fun toggleStickyShift() = _uiState.update {
        it.copy(stickyModifiers = it.stickyModifiers.copy(shift = !it.stickyModifiers.shift))
    }

    fun toggleStickyWin() = _uiState.update {
        it.copy(stickyModifiers = it.stickyModifiers.copy(win = !it.stickyModifiers.win))
    }

    fun updateStickyModifiers(updated: AndroidStickyModifiers) {
        _uiState.update { it.copy(stickyModifiers = updated) }
    }

    fun sendVirtualKey(vkCode: Short, isExtended: Boolean = false) {
        val sticky = _uiState.value.stickyModifiers.copy()
        AndroidKeyMapper.sendVirtualKeyWithStickyModifiers(
            session = _uiState.value.activeSession,
            vkCode = vkCode,
            isExtended = isExtended,
            sticky = sticky,
        )
        _uiState.update { it.copy(stickyModifiers = sticky) }
    }

    fun sendHotkey(id: Int, label: String) {
        _uiState.value.activeSession?.sendHotkey(id)
        showToast("已发送组合键：$label")
    }

    fun toggleMute() {
        val next = !_uiState.value.isMuted
        _uiState.update { it.copy(isMuted = next) }
        _uiState.value.activeSession?.setAudioMuted(next)
        showToast(if (next) "已静音" else "已恢复声音")
    }

    fun toggleHud() {
        _uiState.update { it.copy(isHudVisible = !it.isHudVisible) }
    }

    fun setZoomScale(scale: Float) {
        _uiState.update { it.copy(currentZoomScale = scale) }
    }

    fun openSheet(kind: SessionSheetKind) {
        if (kind == SessionSheetKind.QUALITY) {
            _uiState.update { it.copy(draftOptions = it.currentOptions, activeSheet = kind) }
        } else {
            _uiState.update { it.copy(activeSheet = kind) }
        }
    }

    fun closeSheet() {
        _uiState.update { it.copy(activeSheet = null) }
    }

    fun updateDraftOptions(updated: StreamOptions) {
        _uiState.update { it.copy(draftOptions = updated) }
    }

    fun applyLiveSharpening(percent: Int) {
        val clamped = percent.coerceIn(0, 100)
        _uiState.update {
            it.copy(
                draftOptions = it.draftOptions.copy(sharpeningPercent = clamped),
                currentOptions = it.currentOptions.copy(sharpeningPercent = clamped),
            )
        }
        _uiState.value.activeSession?.setSharpening(clamped)
        onStreamOptionsChanged(_uiState.value.currentOptions)
    }

    fun applyDraftQualityAndReconnect() {
        val normalized = StreamOptions.normalize(_uiState.value.draftOptions)
        _uiState.update {
            it.copy(
                currentOptions = normalized,
                draftOptions = normalized,
                activeSheet = null,
            )
        }
        onStreamOptionsChanged(normalized)
        showToast("正在应用画质 ${normalized.width}×${normalized.height} @ ${normalized.fps}fps…")
        startOrReconnect(cancelExisting = true)
    }

    fun restoreRemoteResolution() {
        val pCtx = launch.peerContext ?: return
        val pClient = peerClient ?: return
        scope.launch {
            val res = withContext(Dispatchers.IO) {
                pClient.restoreDisplayMode(launch.targetHost, pCtx.agentPort, pCtx.agentAuthKey)
            }
            if (res.ok) {
                displayOverrideApplied = false
                showToast(res.message ?: "已恢复远程显示器原分辨率")
            } else {
                showToast(res.message ?: "恢复远程分辨率失败")
            }
        }
    }

    fun setAutoMatchResolution(enabled: Boolean) {
        _uiState.update { it.copy(autoMatchResolution = enabled) }
        onSessionPrefsChanged(enabled, _uiState.value.clipboardSyncEnabled)
    }

    fun togglePrivacyScreen() {
        val pCtx = launch.peerContext ?: return
        val pClient = peerClient ?: return
        val target = !_uiState.value.privacyEnabled
        scope.launch {
            val res = withContext(Dispatchers.IO) {
                pClient.setPrivacyScreen(launch.targetHost, pCtx.agentPort, pCtx.agentAuthKey, target)
            }
            if (res.ok) {
                _uiState.update { it.copy(privacyEnabled = res.enabled) }
                showToast(if (res.enabled) "已开启远程防窥黑屏" else "已关闭远程防窥黑屏")
            } else {
                showToast(res.message ?: "切换防窥黑屏失败")
            }
        }
    }

    fun requestPowerAction(action: String, label: String) {
        if (action == "lock") {
            executeConfirmedPowerAction(action, label)
        } else {
            _uiState.update { it.copy(pendingPowerAction = PendingPowerAction(action, label)) }
        }
    }

    fun dismissPowerAction() {
        _uiState.update { it.copy(pendingPowerAction = null) }
    }

    fun executeConfirmedPowerAction(action: String, label: String) {
        val pCtx = launch.peerContext ?: return
        val pClient = peerClient ?: return
        _uiState.update { it.copy(pendingPowerAction = null) }
        scope.launch {
            val res = withContext(Dispatchers.IO) {
                pClient.executePowerAction(launch.targetHost, pCtx.agentPort, pCtx.agentAuthKey, action)
            }
            showToast(res.message ?: if (res.ok) "已发送电源指令：$label" else "执行电源指令失败")
        }
    }

    // MARK: - Two-Way Text Clipboard Sync (ClipboardManager + SHA-256 Echo Suppression)

    fun toggleClipboardAutoSync() {
        val next = !_uiState.value.clipboardSyncEnabled
        _uiState.update { it.copy(clipboardSyncEnabled = next) }
        onSessionPrefsChanged(_uiState.value.autoMatchResolution, next)
        if (next && hasPeerChannel) {
            startClipboardPolling()
            showToast("自动双向剪贴板同步已开启")
        } else {
            clipboardJob?.cancel()
            showToast("自动剪贴板同步已暂停")
        }
    }

    fun pushClipboardToRemote() {
        val pCtx = launch.peerContext
        val pClient = peerClient
        if (pCtx == null || pClient == null) {
            showToast("当前会话未启用守护通道，无法推送剪贴板")
            return
        }
        val text = readLocalClipboardText()
        if (text.isNullOrEmpty() || text.length > MAX_CLIPBOARD_LENGTH) {
            showToast("本机剪贴板暂无文本内容")
            return
        }
        val sha = CryptoHexHelpers.sha256Hex(text.toByteArray(Charsets.UTF_8))
        scope.launch {
            val res = withContext(Dispatchers.IO) {
                pClient.setClipboard(
                    targetHost = launch.targetHost,
                    agentPort = pCtx.agentPort,
                    agentAuthKey = pCtx.agentAuthKey,
                    payload = AgentClipboardSetRequestDto(kind = "text", text = text),
                )
            }
            if (res.ok) {
                lastClipboardSha256 = res.sha256 ?: sha
                lastLocalClipboardText = text
                showToast("已推送本机剪贴板文本至远程主机")
            } else {
                showToast(res.message ?: "推送剪贴板失败")
            }
        }
    }

    fun pullClipboardFromRemote() {
        val pCtx = launch.peerContext
        val pClient = peerClient
        if (pCtx == null || pClient == null) {
            showToast("当前会话未启用守护通道，无法拉取剪贴板")
            return
        }
        scope.launch {
            val res = withContext(Dispatchers.IO) {
                pClient.getClipboard(launch.targetHost, pCtx.agentPort, pCtx.agentAuthKey)
            }
            val clip = res.clipboard
            if (!res.ok || clip == null) {
                showToast(res.error ?: "读取远程剪贴板失败")
                return@launch
            }
            val text = clip.text
            if (clip.kind != "text" || text.isNullOrEmpty() || text.length > MAX_CLIPBOARD_LENGTH) {
                showToast("远程主机剪贴板暂无文本内容")
                return@launch
            }
            val sha = clip.sha256 ?: CryptoHexHelpers.sha256Hex(text.toByteArray(Charsets.UTF_8))
            lastClipboardSha256 = sha
            lastLocalClipboardText = text
            writeLocalClipboardText(text)
            showToast("已拉取远程文本至本机剪贴板")
        }
    }

    private fun startClipboardPolling() {
        clipboardJob?.cancel()
        lastLocalClipboardText = readLocalClipboardText()
        clipboardJob = scope.launch {
            while (isActive) {
                delay(1500L)
                clipboardSyncTick()
            }
        }
    }

    private suspend fun clipboardSyncTick() {
        if (!_uiState.value.clipboardSyncEnabled || isClosing) return
        val pCtx = launch.peerContext ?: return
        val pClient = peerClient ?: return

        val localText = readLocalClipboardText()
        if (localText != null && localText != lastLocalClipboardText) {
            lastLocalClipboardText = localText
            if (localText.isNotEmpty() && localText.length <= MAX_CLIPBOARD_LENGTH) {
                val sha = CryptoHexHelpers.sha256Hex(localText.toByteArray(Charsets.UTF_8))
                if (sha != lastClipboardSha256) {
                    val res = withContext(Dispatchers.IO) {
                        pClient.setClipboard(
                            targetHost = launch.targetHost,
                            agentPort = pCtx.agentPort,
                            agentAuthKey = pCtx.agentAuthKey,
                            payload = AgentClipboardSetRequestDto(kind = "text", text = localText),
                        )
                    }
                    if (res.ok) {
                        lastClipboardSha256 = res.sha256 ?: sha
                    }
                }
            }
            return
        }

        val remoteRes = withContext(Dispatchers.IO) {
            pClient.getClipboard(launch.targetHost, pCtx.agentPort, pCtx.agentAuthKey)
        }
        val clip = remoteRes.clipboard ?: return
        if (!remoteRes.ok || clip.kind != "text") return
        val remoteText = clip.text ?: return
        if (remoteText.isEmpty() || remoteText.length > MAX_CLIPBOARD_LENGTH) return
        val sha = clip.sha256 ?: CryptoHexHelpers.sha256Hex(remoteText.toByteArray(Charsets.UTF_8))
        if (sha == lastClipboardSha256) return
        lastClipboardSha256 = sha
        lastLocalClipboardText = remoteText
        writeLocalClipboardText(remoteText)
    }

    private fun readLocalClipboardText(): String? {
        val cm = clipboardManager ?: return null
        if (!cm.hasPrimaryClip()) return null
        val clip = cm.primaryClip ?: return null
        if (clip.itemCount <= 0) return null
        return clip.getItemAt(0).coerceToText(appContext)?.toString()
    }

    private fun writeLocalClipboardText(text: String) {
        clipboardManager?.setPrimaryClip(ClipData.newPlainText("RemoteDesk", text))
    }

    // MARK: - Exclusive Session Lease Heartbeats

    private suspend fun acquireSyncLock(): Pair<Boolean, String?> {
        val sClient = syncApiClient ?: return true to null
        val lCtx = launch.lockContext ?: return true to null
        val url = lCtx.syncServerUrl ?: return true to null
        val tok = lCtx.syncSessionToken ?: return true to null
        val targetKey = lCtx.targetDeviceKey ?: return true to null
        return try {
            val res = withContext(Dispatchers.IO) {
                sClient.acquireRemoteSession(
                    serverUrl = url,
                    sessionToken = tok,
                    sessionId = sessionId,
                    controllerDeviceKey = lCtx.localDeviceKey,
                    targetDeviceKey = targetKey,
                    expectedThumbprint = lCtx.syncServerCertThumbprint,
                )
            }
            res.devices?.let { lCtx.onSyncedDevicesUpdated?.invoke(it) }
            if (res.ok) {
                syncLockAcquired = !res.unsupportedByServer
                true to null
            } else {
                false to res.message
            }
        } catch (_: Exception) {
            true to null
        }
    }

    private suspend fun releaseSyncLock() {
        if (!syncLockAcquired) return
        syncLockAcquired = false
        val sClient = syncApiClient ?: return
        val lCtx = launch.lockContext ?: return
        val url = lCtx.syncServerUrl ?: return
        val tok = lCtx.syncSessionToken ?: return
        withContext(Dispatchers.IO) {
            try {
                sClient.releaseRemoteSession(
                    serverUrl = url,
                    sessionToken = tok,
                    sessionId = sessionId,
                    controllerDeviceKey = lCtx.localDeviceKey,
                    expectedThumbprint = lCtx.syncServerCertThumbprint,
                )
            } catch (_: Exception) {
            }
        }
    }

    private suspend fun acquirePeerLock(): Pair<Boolean, String?> {
        val pClient = peerClient ?: return true to null
        val pCtx = launch.peerContext ?: return true to null
        val res = withContext(Dispatchers.IO) {
            pClient.claimSession(
                targetHost = launch.targetHost,
                agentPort = pCtx.agentPort,
                agentAuthKey = pCtx.agentAuthKey,
                sessionId = sessionId,
                controllerDeviceKey = launch.lockContext?.localDeviceKey.orEmpty(),
                controllerName = launch.lockContext?.localDeviceName ?: "Android",
            )
        }
        if (res.ok) {
            peerLockAcquired = !res.unsupported
            return true to null
        }
        if (res.error == "NETWORK_ERROR") {
            peerChannelReachable = false
            return true to null
        }
        return false to res.message
    }

    private suspend fun releasePeerLock() {
        if (!peerLockAcquired) return
        peerLockAcquired = false
        val pClient = peerClient ?: return
        val pCtx = launch.peerContext ?: return
        withContext(Dispatchers.IO) {
            pClient.releaseSession(launch.targetHost, pCtx.agentPort, pCtx.agentAuthKey, sessionId)
        }
    }

    private fun startSessionHeartbeat() {
        heartbeatJob?.cancel()
        heartbeatJob = scope.launch {
            while (isActive) {
                delay(15_000L)
                if (isClosing) break
                val sClient = syncApiClient
                val lCtx = launch.lockContext
                if (syncLockAcquired && sClient != null && lCtx?.syncServerUrl != null &&
                    lCtx.syncSessionToken != null && lCtx.targetDeviceKey != null
                ) {
                    val res = withContext(Dispatchers.IO) {
                        try {
                            sClient.heartbeatRemoteSession(
                                serverUrl = lCtx.syncServerUrl,
                                sessionToken = lCtx.syncSessionToken,
                                sessionId = sessionId,
                                controllerDeviceKey = lCtx.localDeviceKey,
                                targetDeviceKey = lCtx.targetDeviceKey,
                                expectedThumbprint = lCtx.syncServerCertThumbprint,
                            )
                        } catch (_: Exception) {
                            null
                        }
                    }
                    res?.devices?.let { lCtx.onSyncedDevicesUpdated?.invoke(it) }
                }
                val pClient = peerClient
                val pCtx = launch.peerContext
                if (peerLockAcquired && pClient != null && pCtx != null) {
                    withContext(Dispatchers.IO) {
                        pClient.claimSession(
                            targetHost = launch.targetHost,
                            agentPort = pCtx.agentPort,
                            agentAuthKey = pCtx.agentAuthKey,
                            sessionId = sessionId,
                            controllerDeviceKey = launch.lockContext?.localDeviceKey.orEmpty(),
                            controllerName = launch.lockContext?.localDeviceName ?: "Android",
                        )
                    }
                }
            }
        }
    }

    // MARK: - Status & Toast

    private fun setConnecting(title: String, detail: String) {
        currentConnectStage = if (detail.isEmpty()) title else "$title · $detail"
        _uiState.update {
            it.copy(
                statusDotColor = Color(0xFFFF9F0A),
                statusCardTitle = title,
                statusCardDetail = detail,
                statusCardShowRetry = false,
                showStatusCard = true,
            )
        }
    }

    private fun setError(title: String, detail: String) {
        _uiState.update {
            it.copy(
                statusDotColor = Color(0xFFFF453A),
                statusCardTitle = title,
                statusCardDetail = detail,
                statusCardShowRetry = true,
                showStatusCard = true,
            )
        }
    }

    fun showToast(message: String, durationMs: Long = 3000L) {
        if (message.isEmpty()) return
        _uiState.update { it.copy(toastMessage = message) }
        toastJob?.cancel()
        toastJob = scope.launch {
            delay(durationMs.coerceIn(1000L, 8000L))
            _uiState.update { it.copy(toastMessage = null) }
        }
    }

    fun handleHardwareKeyEvent(event: KeyEvent): Boolean {
        return hostView?.handleHardwareKeyEvent(event) ?: false
    }

    companion object {
        private const val MAX_CLIPBOARD_LENGTH = 1_000_000
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemoteSessionScreen(
    launch: ActiveMobileSessionLaunch,
    initialTouchMode: VmTouchMode,
    trackpadSensitivity: Float,
    initialHudVisible: Boolean,
    isPortraitSessionMode: Boolean,
    autoMatchResolution: Boolean,
    autoSyncClipboard: Boolean,
    onTogglePortraitMode: () -> Unit,
    onStreamOptionsChanged: (StreamOptions) -> Unit,
    onSessionPrefsChanged: (Boolean, Boolean) -> Unit,
    onRegisterKeyForwarder: (((KeyEvent) -> Boolean)?) -> Unit,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current.applicationContext
    val controller = remember(launch.id) {
        RemoteSessionController(
            appContext = context,
            launch = launch,
            initialTouchMode = initialTouchMode,
            trackpadSensitivity = trackpadSensitivity,
            initialHudVisible = initialHudVisible,
            autoMatchResolution = autoMatchResolution,
            autoSyncClipboard = autoSyncClipboard,
            onStreamOptionsChanged = onStreamOptionsChanged,
            onSessionPrefsChanged = onSessionPrefsChanged,
            onRequestDismiss = onDismiss,
        )
    }

    val state by controller.uiState.collectAsState()

    BackHandler {
        controller.cancelAndDisconnect()
    }

    DisposableEffect(controller) {
        controller.start()
        onRegisterKeyForwarder { event -> controller.handleHardwareKeyEvent(event) }
        onDispose {
            onRegisterKeyForwarder(null)
            controller.cleanupAndClose()
        }
    }

    var isCapsuleExpanded by remember { mutableStateOf(false) }
    var isCapsuleDimmed by remember { mutableStateOf(false) }
    var capsuleNormalizedX by remember { mutableFloatStateOf(0.5f) }
    var capsuleNormalizedY by remember { mutableFloatStateOf(0.06f) }

    LaunchedEffect(isCapsuleExpanded, isCapsuleDimmed) {
        if (!isCapsuleExpanded && !isCapsuleDimmed) {
            delay(3500L)
            if (!isCapsuleExpanded) {
                isCapsuleDimmed = true
            }
        }
    }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black),
    ) {
        val density = LocalDensity.current
        val containerW = with(density) { maxWidth.toPx() }
        val containerH = with(density) { maxHeight.toPx() }

        StreamSurfaceView(
            session = state.activeSession,
            streamWidth = state.currentOptions.width,
            streamHeight = state.currentOptions.height,
            touchMode = state.touchMode,
            trackpadSensitivity = state.trackpadSensitivity,
            stickyModifiers = state.stickyModifiers,
            onHostViewCreated = { hv ->
                controller.hostView = hv
                hv.onSurfaceReady = { surface, _, _ -> controller.onSurfaceReady(surface) }
                hv.onSurfaceSizeChanged = { w, h -> controller.onSurfaceSizeChanged(w, h) }
                hv.onSurfaceDestroyed = { controller.onSurfaceDestroyed() }
                hv.onZoomChanged = { scale -> controller.setZoomScale(scale) }
                hv.onImeActiveChanged = { active -> controller.setImeActiveFromHost(active) }
                hv.onStickyModifiersConsumed = { updated -> controller.updateStickyModifiers(updated) }
            },
            modifier = Modifier.fillMaxSize(),
        )

        if (state.isHudVisible) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .safeDrawingPadding()
                    .padding(16.dp),
                contentAlignment = Alignment.TopEnd,
            ) {
                TelemetryHudCard(
                    linkHint = controller.linkHint,
                    options = state.currentOptions,
                    metrics = state.latestMetrics,
                )
            }
        }

        AnimatedVisibility(
            visible = state.isHotkeyStripVisible,
            enter = slideInVertically { it } + fadeIn(),
            exit = slideOutVertically { it } + fadeOut(),
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .safeDrawingPadding()
                .padding(horizontal = 12.dp, vertical = 12.dp),
        ) {
            VirtualHotkeyStrip(
                sticky = state.stickyModifiers,
                onToggleCtrl = { controller.toggleStickyCtrl() },
                onToggleAlt = { controller.toggleStickyAlt() },
                onToggleShift = { controller.toggleStickyShift() },
                onToggleWin = { controller.toggleStickyWin() },
                onSendVirtualKey = { vk, ext -> controller.sendVirtualKey(vk, ext) },
                onSendHotkey = { id, lbl -> controller.sendHotkey(id, lbl) },
            )
        }

        FloatingDynamicCapsule(
            containerWidthPx = containerW,
            containerHeightPx = containerH,
            normalizedX = capsuleNormalizedX,
            normalizedY = capsuleNormalizedY,
            isExpanded = isCapsuleExpanded,
            isDimmed = isCapsuleDimmed,
            state = state,
            controller = controller,
            isPortraitSessionMode = isPortraitSessionMode,
            onTogglePortraitMode = onTogglePortraitMode,
            onExpandChanged = { exp ->
                isCapsuleDimmed = false
                isCapsuleExpanded = exp
            },
            onPositionCommitted = { nx, ny ->
                capsuleNormalizedX = nx
                capsuleNormalizedY = ny
                isCapsuleDimmed = false
            },
        )

        if (state.showStatusCard) {
            Box(
                modifier = Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) {
                CenterStatusCard(
                    title = state.statusCardTitle,
                    detail = state.statusCardDetail,
                    showRetry = state.statusCardShowRetry,
                    onRetry = { controller.startOrReconnect(cancelExisting = false) },
                    onExit = { controller.cancelAndDisconnect() },
                )
            }
        }

        AnimatedVisibility(
            visible = state.toastMessage != null,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .safeDrawingPadding()
                .padding(bottom = if (state.isHotkeyStripVisible) 68.dp else 24.dp, start = 16.dp, end = 16.dp),
        ) {
            Surface(
                shape = CircleShape,
                color = Color(0xFF1C1C1E).copy(alpha = 0.92f),
                border = BorderStroke(1.dp, Color.White.copy(alpha = 0.18f)),
            ) {
                Text(
                    text = state.toastMessage.orEmpty(),
                    color = Color(0xFFF5F5F7),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                )
            }
        }
    }

    when (state.activeSheet) {
        SessionSheetKind.QUALITY -> {
            ModalBottomSheet(
                onDismissRequest = { controller.closeSheet() },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                containerColor = Color(0xFF1C1C1E),
                contentColor = Color(0xFFF5F5F7),
            ) {
                QualitySheetContent(
                    state = state,
                    hasPeerChannel = controller.hasPeerChannel,
                    onUpdateDraft = { controller.updateDraftOptions(it) },
                    onSharpeningChanged = { controller.applyLiveSharpening(it) },
                    onAutoMatchChanged = { controller.setAutoMatchResolution(it) },
                    onRestoreResolution = { controller.restoreRemoteResolution() },
                    onApplyReconnect = { controller.applyDraftQualityAndReconnect() },
                    onClose = { controller.closeSheet() },
                )
            }
        }
        SessionSheetKind.CLIPBOARD -> {
            ModalBottomSheet(
                onDismissRequest = { controller.closeSheet() },
                containerColor = Color(0xFF1C1C1E),
                contentColor = Color(0xFFF5F5F7),
            ) {
                ClipboardSheetContent(
                    clipboardSyncEnabled = state.clipboardSyncEnabled,
                    onToggleAutoSync = { controller.toggleClipboardAutoSync() },
                    onPush = {
                        controller.pushClipboardToRemote()
                        controller.closeSheet()
                    },
                    onPull = {
                        controller.pullClipboardFromRemote()
                        controller.closeSheet()
                    },
                )
            }
        }
        SessionSheetKind.HELP -> {
            ModalBottomSheet(
                onDismissRequest = { controller.closeSheet() },
                containerColor = Color(0xFF1C1C1E),
                contentColor = Color(0xFFF5F5F7),
            ) {
                HelpSheetContent(onClose = { controller.closeSheet() })
            }
        }
        null -> Unit
    }

    state.pendingPowerAction?.let { pending ->
        AlertDialog(
            onDismissRequest = { controller.dismissPowerAction() },
            containerColor = Color(0xFF242426),
            titleContentColor = Color(0xFFF5F5F7),
            textContentColor = Color(0xFFD1D1D6),
            title = { Text("确认执行远程电源指令", fontWeight = FontWeight.Bold) },
            text = { Text("确定要对远程主机「${launch.device.name}」执行「${pending.label}」吗？") },
            confirmButton = {
                TextButton(
                    onClick = { controller.executeConfirmedPowerAction(pending.action, pending.label) },
                ) {
                    Text("确认${pending.label}", color = Color(0xFFFF453A), fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { controller.dismissPowerAction() }) {
                    Text("取消", color = Color(0xFF98989D))
                }
            },
        )
    }
}

@Composable
private fun FloatingDynamicCapsule(
    containerWidthPx: Float,
    containerHeightPx: Float,
    normalizedX: Float,
    normalizedY: Float,
    isExpanded: Boolean,
    isDimmed: Boolean,
    state: RemoteSessionUiState,
    controller: RemoteSessionController,
    isPortraitSessionMode: Boolean,
    onTogglePortraitMode: () -> Unit,
    onExpandChanged: (Boolean) -> Unit,
    onPositionCommitted: (Float, Float) -> Unit,
) {
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val safeTopPx = with(density) { 20.dp.toPx() }
    val safeBottomPx = (containerHeightPx - with(density) { 64.dp.toPx() }).coerceAtLeast(safeTopPx + 40f)
    val marginXPx = with(density) { if (isExpanded) 180.dp.toPx() else 72.dp.toPx() }.coerceAtMost(containerWidthPx * 0.44f)

    val targetX = (normalizedX * containerWidthPx).coerceIn(marginXPx, (containerWidthPx - marginXPx).coerceAtLeast(marginXPx))
    val targetY = (normalizedY * containerHeightPx).coerceIn(safeTopPx, safeBottomPx)

    val offsetX = remember { Animatable(targetX) }
    val offsetY = remember { Animatable(targetY) }

    LaunchedEffect(targetX, targetY) {
        if (!offsetX.isRunning && !offsetY.isRunning) {
            offsetX.snapTo(targetX)
            offsetY.snapTo(targetY)
        }
    }

    val capsuleAlpha by animateFloatAsState(
        targetValue = if (isExpanded) 1.0f else if (isDimmed) 0.45f else 0.96f,
        label = "capsuleAlpha",
    )

    val pillHalfW = with(density) { if (isExpanded) 215.dp.toPx() else 90.dp.toPx() }
        .coerceAtMost(containerWidthPx * 0.48f)

    Box(
        modifier = Modifier
            .offset {
                IntOffset(
                    x = (offsetX.value - pillHalfW).roundToInt().coerceIn(8, (containerWidthPx - pillHalfW * 2f).roundToInt().coerceAtLeast(8)),
                    y = offsetY.value.roundToInt(),
                )
            }
            .alpha(capsuleAlpha)
            .pointerInput(isExpanded, containerWidthPx, containerHeightPx) {
                detectDragGestures(
                    onDragStart = {
                        onExpandChanged(isExpanded)
                    },
                    onDrag = { change, dragAmount ->
                        change.consume()
                        scope.launch {
                            offsetX.snapTo((offsetX.value + dragAmount.x).coerceIn(marginXPx, (containerWidthPx - marginXPx).coerceAtLeast(marginXPx)))
                            offsetY.snapTo((offsetY.value + dragAmount.y).coerceIn(safeTopPx, safeBottomPx))
                        }
                    },
                    onDragEnd = {
                        val cx = offsetX.value.coerceIn(marginXPx, (containerWidthPx - marginXPx).coerceAtLeast(marginXPx))
                        val cy = offsetY.value.coerceIn(safeTopPx, safeBottomPx)
                        val distTop = abs(cy - safeTopPx)
                        val distBottom = abs(safeBottomPx - cy)
                        val distLeft = abs(cx - marginXPx)
                        val distRight = abs((containerWidthPx - marginXPx) - cx)
                        val minDist = minOf(distTop, distBottom, distLeft, distRight)
                        val (snappedX, snappedY) = when (minDist) {
                            distTop -> cx to safeTopPx
                            distBottom -> cx to safeBottomPx
                            distLeft -> marginXPx to cy
                            else -> (containerWidthPx - marginXPx).coerceAtLeast(marginXPx) to cy
                        }
                        scope.launch {
                            offsetX.animateTo(snappedX, spring(stiffness = Spring.StiffnessMediumLow))
                        }
                        scope.launch {
                            offsetY.animateTo(snappedY, spring(stiffness = Spring.StiffnessMediumLow))
                        }
                        onPositionCommitted(
                            snappedX / containerWidthPx.coerceAtLeast(1f),
                            snappedY / containerHeightPx.coerceAtLeast(1f),
                        )
                    },
                )
            },
    ) {
        if (!isExpanded) {
            Surface(
                onClick = { onExpandChanged(true) },
                shape = CircleShape,
                color = Color(0xFF1C1C1E).copy(alpha = 0.84f),
                border = BorderStroke(1.dp, Color.White.copy(alpha = 0.20f)),
                shadowElevation = 8.dp,
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 13.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .size(8.dp)
                            .clip(CircleShape)
                            .background(state.statusDotColor),
                    )
                    Text(
                        text = controller.launch.device.name,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = Color(0xFFF5F5F7),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.widthIn(max = 110.dp),
                    )
                    if (state.latestMetrics.rttMs > 0) {
                        Text(
                            text = "${state.latestMetrics.rttMs}ms",
                            fontSize = 11.sp,
                            fontFamily = FontFamily.Monospace,
                            color = Color(0xFF98989D),
                        )
                    }
                    Icon(
                        imageVector = Icons.Rounded.ExpandMore,
                        contentDescription = "展开控制胶囊",
                        tint = Color.White.copy(alpha = 0.78f),
                        modifier = Modifier.size(16.dp),
                    )
                }
            }
        } else {
            ExpandedCapsulePanel(
                state = state,
                controller = controller,
                isPortraitSessionMode = isPortraitSessionMode,
                onTogglePortraitMode = onTogglePortraitMode,
                onCollapse = { onExpandChanged(false) },
            )
        }
    }
}

@Composable
private fun ExpandedCapsulePanel(
    state: RemoteSessionUiState,
    controller: RemoteSessionController,
    isPortraitSessionMode: Boolean,
    onTogglePortraitMode: () -> Unit,
    onCollapse: () -> Unit,
) {
    var powerMenuExpanded by remember { mutableStateOf(false) }

    Surface(
        modifier = Modifier.widthIn(max = 430.dp),
        shape = RoundedCornerShape(18.dp),
        color = Color(0xFF1C1C1E).copy(alpha = 0.92f),
        border = BorderStroke(1.dp, Color.White.copy(alpha = 0.20f)),
        shadowElevation = 12.dp,
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(8.dp)
                        .clip(CircleShape)
                        .background(state.statusDotColor),
                )
                Text(
                    text = controller.launch.device.name,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color(0xFFF5F5F7),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(6.dp))
                        .background(Color.White.copy(alpha = 0.12f))
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                ) {
                    Text(
                        text = controller.linkHint,
                        fontSize = 10.5.sp,
                        fontWeight = FontWeight.Medium,
                        color = Color(0xFFD1D1D6),
                    )
                }
                Spacer(Modifier.weight(1f))
                Icon(
                    imageVector = Icons.Rounded.ExpandLess,
                    contentDescription = "收起控制胶囊",
                    tint = Color.White.copy(alpha = 0.78f),
                    modifier = Modifier
                        .size(22.dp)
                        .clickable { onCollapse() },
                )
            }

            // Row 1: Input, Orientation, Keyboard, Hotkeys, Quality, Zoom Reset
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                RDCapsuleButton(
                    onClick = { controller.toggleTouchMode() },
                    tone = RDCapsuleTone.ACTIVE,
                ) {
                    Icon(
                        imageVector = if (state.touchMode == VmTouchMode.TRACKPAD) Icons.Rounded.Mouse else Icons.Rounded.TouchApp,
                        contentDescription = null,
                        modifier = Modifier.size(14.dp),
                    )
                    Text(state.touchMode.displayName, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }

                RDCapsuleButton(onClick = onTogglePortraitMode) {
                    Icon(Icons.Rounded.ScreenRotation, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text(if (isPortraitSessionMode) "切横屏" else "切竖屏", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }

                RDCapsuleButton(
                    onClick = { controller.toggleImeKeyboard() },
                    tone = if (state.isImeKeyboardActive) RDCapsuleTone.ACTIVE else RDCapsuleTone.NORMAL,
                ) {
                    Icon(Icons.Rounded.Keyboard, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text("键盘", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }

                RDCapsuleButton(
                    onClick = { controller.toggleHotkeyStrip() },
                    tone = if (state.isHotkeyStripVisible) RDCapsuleTone.ACTIVE else RDCapsuleTone.NORMAL,
                ) {
                    Icon(Icons.Rounded.KeyboardCommandKey, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text("快捷键", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }

                RDCapsuleButton(onClick = { controller.openSheet(SessionSheetKind.QUALITY) }) {
                    Icon(Icons.Rounded.Tune, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text(state.qualitySummaryLabel, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }

                if (state.currentZoomScale > 1.03f) {
                    RDCapsuleButton(
                        onClick = { controller.hostView?.resetZoom() },
                        tone = RDCapsuleTone.WARNING,
                    ) {
                        Text(String.format("重置 %.1fx", state.currentZoomScale), fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }

            // Row 2: Sound, HUD, Clipboard, Privacy, Power, Help, Disconnect
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                RDCapsuleButton(
                    onClick = { controller.toggleMute() },
                    tone = if (state.isMuted) RDCapsuleTone.WARNING else RDCapsuleTone.NORMAL,
                ) {
                    Icon(
                        imageVector = if (state.isMuted) Icons.Rounded.VolumeOff else Icons.Rounded.VolumeUp,
                        contentDescription = null,
                        modifier = Modifier.size(14.dp),
                    )
                    Text(if (state.isMuted) "静音" else "声音", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }

                RDCapsuleButton(
                    onClick = { controller.toggleHud() },
                    tone = if (state.isHudVisible) RDCapsuleTone.ACTIVE else RDCapsuleTone.NORMAL,
                ) {
                    Icon(Icons.Rounded.Speed, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text("HUD", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }

                RDCapsuleButton(
                    onClick = { controller.openSheet(SessionSheetKind.CLIPBOARD) },
                    enabled = controller.hasPeerChannel,
                    tone = if (state.clipboardSyncEnabled && controller.hasPeerChannel) RDCapsuleTone.ACTIVE else RDCapsuleTone.NORMAL,
                ) {
                    Icon(Icons.Rounded.ContentPaste, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text("剪贴板", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }

                RDCapsuleButton(
                    onClick = { controller.togglePrivacyScreen() },
                    enabled = controller.hasPeerChannel,
                    tone = if (state.privacyEnabled) RDCapsuleTone.WARNING else RDCapsuleTone.NORMAL,
                ) {
                    Icon(
                        imageVector = if (state.privacyEnabled) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                        contentDescription = null,
                        modifier = Modifier.size(14.dp),
                    )
                    Text("防窥", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }

                Box {
                    RDCapsuleButton(
                        onClick = { powerMenuExpanded = true },
                        enabled = controller.hasPeerChannel,
                    ) {
                        Icon(Icons.Rounded.PowerSettingsNew, contentDescription = null, modifier = Modifier.size(14.dp))
                        Text("电源", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                    }
                    DropdownMenu(
                        expanded = powerMenuExpanded,
                        onDismissRequest = { powerMenuExpanded = false },
                        modifier = Modifier.background(Color(0xFF242426)),
                    ) {
                        DropdownMenuItem(
                            text = { Text("锁定远程屏幕", color = Color(0xFFF5F5F7)) },
                            leadingIcon = { Icon(Icons.Rounded.Lock, contentDescription = null, tint = Color(0xFFF5F5F7)) },
                            onClick = {
                                powerMenuExpanded = false
                                controller.requestPowerAction("lock", "锁定远程屏幕")
                            },
                        )
                        DropdownMenuItem(
                            text = { Text("重启远程电脑", color = Color(0xFFFF453A)) },
                            leadingIcon = { Icon(Icons.Rounded.RestartAlt, contentDescription = null, tint = Color(0xFFFF453A)) },
                            onClick = {
                                powerMenuExpanded = false
                                controller.requestPowerAction("restart", "重启远程电脑")
                            },
                        )
                        DropdownMenuItem(
                            text = { Text("关闭远程电脑", color = Color(0xFFFF453A)) },
                            leadingIcon = { Icon(Icons.Rounded.PowerSettingsNew, contentDescription = null, tint = Color(0xFFFF453A)) },
                            onClick = {
                                powerMenuExpanded = false
                                controller.requestPowerAction("shutdown", "关闭远程电脑")
                            },
                        )
                    }
                }

                RDCapsuleButton(onClick = { controller.openSheet(SessionSheetKind.HELP) }) {
                    Icon(Icons.Rounded.HelpOutline, contentDescription = "手势指南", modifier = Modifier.size(14.dp))
                }

                RDCapsuleButton(
                    onClick = { controller.cancelAndDisconnect() },
                    tone = RDCapsuleTone.DANGER,
                ) {
                    Icon(Icons.Rounded.Close, contentDescription = null, modifier = Modifier.size(14.dp))
                    Text("断开", fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@Composable
private fun VirtualHotkeyStrip(
    sticky: AndroidStickyModifiers,
    onToggleCtrl: () -> Unit,
    onToggleAlt: () -> Unit,
    onToggleShift: () -> Unit,
    onToggleWin: () -> Unit,
    onSendVirtualKey: (Short, Boolean) -> Unit,
    onSendHotkey: (Int, String) -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = Color(0xFF1C1C1E).copy(alpha = 0.88f),
        border = BorderStroke(1.dp, Color.White.copy(alpha = 0.18f)),
    ) {
        Row(
            modifier = Modifier
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 10.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            HotkeyBtn("Esc") { onSendVirtualKey(0x1B.toShort(), false) }
            HotkeyBtn("Tab") { onSendVirtualKey(0x09.toShort(), false) }
            HotkeyStickyBtn("Ctrl", sticky.ctrl, onToggleCtrl)
            HotkeyStickyBtn("Alt", sticky.alt, onToggleAlt)
            HotkeyStickyBtn("Shift", sticky.shift, onToggleShift)
            HotkeyStickyBtn("Win", sticky.win, onToggleWin)
            HotkeyBtn("Del") { onSendVirtualKey(0x2E.toShort(), true) }

            Box(
                modifier = Modifier
                    .width(1.dp)
                    .height(18.dp)
                    .background(Color.White.copy(alpha = 0.25f)),
            )

            HotkeyBtn("Ctrl+Alt+Del") { onSendHotkey(StreamSessionManager.HOTKEY_CTRL_ALT_DEL, "Ctrl+Alt+Del") }
            HotkeyBtn("Alt+Tab") { onSendHotkey(StreamSessionManager.HOTKEY_ALT_TAB, "Alt+Tab") }
            HotkeyBtn("Win+D") { onSendHotkey(StreamSessionManager.HOTKEY_WIN_D, "Win+D") }
            HotkeyBtn("任务管理器") { onSendHotkey(StreamSessionManager.HOTKEY_CTRL_SHIFT_ESC, "Ctrl+Shift+Esc") }
            HotkeyBtn("Win+L") { onSendHotkey(StreamSessionManager.HOTKEY_WIN_L, "Win+L") }

            Box(
                modifier = Modifier
                    .width(1.dp)
                    .height(18.dp)
                    .background(Color.White.copy(alpha = 0.25f)),
            )

            for (fn in 1..12) {
                HotkeyBtn("F$fn") { onSendVirtualKey((0x70 + fn - 1).toShort(), false) }
            }
        }
    }
}

@Composable
private fun HotkeyBtn(title: String, onClick: () -> Unit) {
    RDCapsuleButton(
        onClick = onClick,
        contentPadding = PaddingValues(horizontal = 9.dp, vertical = 6.dp),
    ) {
        Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun HotkeyStickyBtn(title: String, active: Boolean, onClick: () -> Unit) {
    RDCapsuleButton(
        onClick = onClick,
        tone = if (active) RDCapsuleTone.ACTIVE else RDCapsuleTone.NORMAL,
        contentPadding = PaddingValues(horizontal = 9.dp, vertical = 6.dp),
    ) {
        Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun TelemetryHudCard(
    linkHint: String,
    options: StreamOptions,
    metrics: StreamMetrics,
) {
    val mbps = if (metrics.bitrateKbps > 0) metrics.bitrateKbps / 1000.0 else options.bitrateMbps.toDouble()
    val resText = if (metrics.videoWidth > 0 && metrics.videoHeight > 0) {
        "${metrics.videoWidth}×${metrics.videoHeight}"
    } else {
        "${options.width}×${options.height}"
    }
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = Color(0xFF1C1C1E).copy(alpha = 0.84f),
        border = BorderStroke(1.dp, Color.White.copy(alpha = 0.16f)),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(3.dp),
        ) {
            Text(
                text = "$linkHint · $resText",
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                color = Color(0xFFF5F5F7),
            )
            Text(
                text = String.format("FPS: %.1f (收 %.1f) · 丢帧 %d", metrics.renderedFps, metrics.receivedFps, metrics.droppedFrames),
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                fontFamily = FontFamily.Monospace,
                color = Color(0xFF30D158),
            )
            Text(
                text = String.format("Decode: %.1f ms · RTT: %s", metrics.decodeTimeMs, if (metrics.rttMs > 0) "${metrics.rttMs}ms" else "--"),
                fontSize = 10.5.sp,
                fontFamily = FontFamily.Monospace,
                color = Color(0xFFD1D1D6),
            )
            Text(
                text = String.format("%s · %.1f Mbps", metrics.codecDisplayName, mbps),
                fontSize = 10.5.sp,
                fontFamily = FontFamily.Monospace,
                color = Color(0xFF98989D),
            )
        }
    }
}

@Composable
private fun CenterStatusCard(
    title: String,
    detail: String,
    showRetry: Boolean,
    onRetry: () -> Unit,
    onExit: () -> Unit,
) {
    Surface(
        modifier = Modifier
            .padding(24.dp)
            .widthIn(max = 380.dp),
        shape = RoundedCornerShape(18.dp),
        color = Color(0xFF1C1C1E).copy(alpha = 0.92f),
        border = BorderStroke(1.dp, Color.White.copy(alpha = 0.18f)),
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 24.dp, vertical = 20.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            if (!showRetry) {
                CircularProgressIndicator(color = Color(0xFF0A84FF))
            }
            Text(
                text = title,
                fontSize = 17.sp,
                fontWeight = FontWeight.Bold,
                color = Color(0xFFF5F5F7),
                textAlign = TextAlign.Center,
            )
            if (detail.isNotEmpty()) {
                Text(
                    text = detail,
                    fontSize = 13.sp,
                    color = Color(0xFF98989D),
                    textAlign = TextAlign.Center,
                )
            }
            Row(
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.padding(top = 4.dp),
            ) {
                if (showRetry) {
                    RDCapsuleButton(
                        onClick = onRetry,
                        tone = RDCapsuleTone.ACTIVE,
                        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                    ) {
                        Text("重试连接", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
                RDCapsuleButton(
                    onClick = onExit,
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                ) {
                    Text(if (showRetry) "退出" else "取消连接", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@Composable
private fun QualitySheetContent(
    state: RemoteSessionUiState,
    hasPeerChannel: Boolean,
    onUpdateDraft: (StreamOptions) -> Unit,
    onSharpeningChanged: (Int) -> Unit,
    onAutoMatchChanged: (Boolean) -> Unit,
    onRestoreResolution: () -> Unit,
    onApplyReconnect: () -> Unit,
    onClose: () -> Unit,
) {
    val draft = state.draftOptions
    val resChoices = listOf(
        Triple("1280 × 720", 1280, 720),
        Triple("1920 × 1080", 1920, 1080),
        Triple("2560 × 1440", 2560, 1440),
        Triple("2560 × 1600", 2560, 1600),
        Triple("3840 × 2160", 3840, 2160),
    )
    val fpsList = listOf(30, 60, 90, 120)

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(onClick = onClose) { Text("关闭", color = Color(0xFF98989D)) }
            Text("实时画质与编码", fontSize = 16.sp, fontWeight = FontWeight.Bold, color = Color(0xFFF5F5F7))
            TextButton(onClick = onApplyReconnect) { Text("应用并重连", color = Color(0xFF0A84FF), fontWeight = FontWeight.SemiBold) }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            RDCapsuleButton(onClick = {
                onUpdateDraft(draft.copy(preset = StreamQualityPreset.Custom, width = 1920, height = 1080, fps = 60, bitrateMbps = 22))
            }) { Text("1080p60", fontSize = 12.5.sp) }
            RDCapsuleButton(onClick = { onUpdateDraft(StreamOptions.fromPreset(StreamQualityPreset.Ultra120)) }) {
                Text("1080p120", fontSize = 12.5.sp)
            }
            RDCapsuleButton(onClick = { onUpdateDraft(StreamOptions.fromPreset(StreamQualityPreset.High2K)) }) {
                Text("2K60", fontSize = 12.5.sp)
            }
            RDCapsuleButton(onClick = { onUpdateDraft(StreamOptions.fromPreset(StreamQualityPreset.Saver)) }) {
                Text("省流", fontSize = 12.5.sp)
            }
        }

        Text(state.codecCapabilityHint, fontSize = 12.sp, color = Color(0xFF98989D))

        Text("分辨率", fontSize = 13.sp, color = Color(0xFF98989D))
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            for ((label, w, h) in resChoices) {
                val sel = draft.width == w && draft.height == h
                RDCapsuleButton(
                    onClick = { onUpdateDraft(draft.copy(preset = StreamQualityPreset.Custom, width = w, height = h)) },
                    tone = if (sel) RDCapsuleTone.ACTIVE else RDCapsuleTone.NORMAL,
                ) { Text(label, fontSize = 12.sp) }
            }
        }

        Text("帧率", fontSize = 13.sp, color = Color(0xFF98989D))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            for (fps in fpsList) {
                RDCapsuleButton(
                    onClick = { onUpdateDraft(draft.copy(preset = StreamQualityPreset.Custom, fps = fps)) },
                    tone = if (draft.fps == fps) RDCapsuleTone.ACTIVE else RDCapsuleTone.NORMAL,
                ) { Text("$fps FPS", fontSize = 12.sp) }
            }
        }

        Text("视频编码", fontSize = 13.sp, color = Color(0xFF98989D))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            val codecs = listOf(
                VideoCodecPreference.Auto to "自动",
                VideoCodecPreference.H264 to "H.264",
                VideoCodecPreference.H265 to "HEVC",
                VideoCodecPreference.Av1 to "AV1",
            )
            for ((codec, label) in codecs) {
                RDCapsuleButton(
                    onClick = { onUpdateDraft(draft.copy(preset = StreamQualityPreset.Custom, codec = codec)) },
                    tone = if (draft.codec == codec) RDCapsuleTone.ACTIVE else RDCapsuleTone.NORMAL,
                ) { Text(label, fontSize = 12.sp) }
            }
        }

        Column {
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text("码率", fontSize = 13.5.sp, color = Color(0xFFF5F5F7))
                Text("${draft.bitrateMbps} Mbps", fontFamily = FontFamily.Monospace, color = Color(0xFF0A84FF))
            }
            Slider(
                value = draft.bitrateMbps.toFloat(),
                onValueChange = { onUpdateDraft(draft.copy(preset = StreamQualityPreset.Custom, bitrateMbps = it.roundToInt())) },
                valueRange = 2f..150f,
                colors = SliderDefaults.colors(thumbColor = Color(0xFF0A84FF), activeTrackColor = Color(0xFF0A84FF)),
            )
        }

        Column {
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text("实时锐化强度（立即生效）", fontSize = 13.5.sp, color = Color(0xFFF5F5F7))
                Text("${draft.sharpeningPercent}%", fontFamily = FontFamily.Monospace, color = Color(0xFF0A84FF))
            }
            Slider(
                value = draft.sharpeningPercent.toFloat(),
                onValueChange = { onSharpeningChanged(it.roundToInt()) },
                valueRange = 0f..100f,
                colors = SliderDefaults.colors(thumbColor = Color(0xFF0A84FF), activeTrackColor = Color(0xFF0A84FF)),
            )
        }

        SheetToggleRow("硬件解码 (MediaCodec)", draft.hardwareDecoding) {
            onUpdateDraft(draft.copy(hardwareDecoding = it))
        }
        SheetToggleRow("Full Range (0-255)", draft.fullColorRange) {
            onUpdateDraft(draft.copy(fullColorRange = it))
        }
        SheetToggleRow("10-bit 色彩", draft.enable10Bit) {
            onUpdateDraft(draft.copy(enable10Bit = it))
        }
        SheetToggleRow("YUV 4:4:4", draft.enableYuv444) {
            onUpdateDraft(draft.copy(enableYuv444 = it))
        }
        if (hasPeerChannel) {
            SheetToggleRow("自动匹配远程分辨率", state.autoMatchResolution, onAutoMatchChanged)
            RDCapsuleButton(onClick = onRestoreResolution) {
                Text("恢复远程主机原分辨率", fontSize = 13.sp)
            }
        }

        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun SheetToggleRow(title: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(title, fontSize = 13.5.sp, color = Color(0xFFF5F5F7))
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(checkedTrackColor = Color(0xFF0A84FF)),
        )
    }
}

@Composable
private fun ClipboardSheetContent(
    clipboardSyncEnabled: Boolean,
    onToggleAutoSync: () -> Unit,
    onPush: () -> Unit,
    onPull: () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("剪贴板同步", fontSize = 17.sp, fontWeight = FontWeight.Bold, color = Color(0xFFF5F5F7))
        SheetToggleRow("自动双向同步（SHA-256 防回声去重）", clipboardSyncEnabled) { onToggleAutoSync() }
        HorizontalDivider(color = Color.White.copy(alpha = 0.12f))
        RDCapsuleButton(
            onClick = onPush,
            modifier = Modifier.fillMaxWidth(),
            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp),
        ) {
            Icon(Icons.Rounded.ContentPasteGo, contentDescription = null, modifier = Modifier.size(16.dp))
            Text("推送本机剪贴板到远程主机", fontSize = 14.sp, fontWeight = FontWeight.Medium)
        }
        RDCapsuleButton(
            onClick = onPull,
            modifier = Modifier.fillMaxWidth(),
            contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp),
        ) {
            Icon(Icons.Rounded.ContentPaste, contentDescription = null, modifier = Modifier.size(16.dp))
            Text("拉取远程剪贴板到本机", fontSize = 14.sp, fontWeight = FontWeight.Medium)
        }
        Spacer(Modifier.height(16.dp))
    }
}

@Composable
private fun HelpSheetContent(onClose: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("操作手势指南", fontSize = 17.sp, fontWeight = FontWeight.Bold, color = Color(0xFFF5F5F7))
            TextButton(onClick = onClose) { Text("完成", color = Color(0xFF0A84FF)) }
        }
        Text("• 单指轻触：鼠标左键点击", fontSize = 13.5.sp, color = Color(0xFFD1D1D6))
        Text("• 双指轻触 / 单指长按：鼠标右键", fontSize = 13.5.sp, color = Color(0xFFD1D1D6))
        Text("• 双击后按住拖动：左键拖拽 / 框选", fontSize = 13.5.sp, color = Color(0xFFD1D1D6))
        Text("• 单指滑动：移动指针（触控板/直触屏）", fontSize = 13.5.sp, color = Color(0xFFD1D1D6))
        Text("• 双指上下/左右滑动：滚轮滚动", fontSize = 13.5.sp, color = Color(0xFFD1D1D6))
        Text("• 双指捏合：局部放大与平移画面", fontSize = 13.5.sp, color = Color(0xFFD1D1D6))
        HorizontalDivider(color = Color.White.copy(alpha = 0.12f), modifier = Modifier.padding(vertical = 4.dp))
        Text("• 拖动悬浮胶囊可吸附停靠到屏幕边缘", fontSize = 13.5.sp, color = Color(0xFFD1D1D6))
        Text("• 支持蓝牙/外接键盘硬件按键直通", fontSize = 13.5.sp, color = Color(0xFFD1D1D6))
        Text("• 点击「键盘」可调出系统输入法发送中文/英文", fontSize = 13.5.sp, color = Color(0xFFD1D1D6))
        Spacer(Modifier.height(16.dp))
    }
}
