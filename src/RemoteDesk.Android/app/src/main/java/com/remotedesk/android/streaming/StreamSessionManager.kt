package com.remotedesk.android.streaming

import android.view.Surface
import com.remotedesk.android.gamestream.GameStreamLaunchResult
import com.remotedesk.android.gamestream.GameStreamServerInfo
import com.remotedesk.android.models.RemoteSessionState
import com.remotedesk.android.models.StreamCoreException
import com.remotedesk.android.models.StreamMetrics
import com.remotedesk.android.models.StreamOptions
import com.remotedesk.android.policies.StreamViewportMapper
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

class StreamSessionManager {
    private val stateLock = Any()

    @Volatile
    private var started: Boolean = false

    private val _sessionState = MutableStateFlow<RemoteSessionState>(RemoteSessionState.Idle)
    val sessionState: StateFlow<RemoteSessionState> = _sessionState.asStateFlow()

    private val _metrics = MutableStateFlow(StreamMetrics())
    val metrics: StateFlow<StreamMetrics> = _metrics.asStateFlow()

    var onStageChanged: ((Int, String) -> Unit)? = null
    var onConnected: (() -> Unit)? = null
    var onDisconnected: ((Int, String) -> Unit)? = null
    var onConnectionQualityChanged: ((Boolean) -> Unit)? = null
    var onStatsUpdated: ((StreamMetrics) -> Unit)? = null

    val isStarted: Boolean
        get() = synchronized(stateLock) { started }

    val isAvailable: Boolean
        get() = try {
            StreamCoreNative.nativeQuerySupportedCodecs()
            true
        } catch (_: Throwable) {
            false
        }

    fun querySupportedCodecs(): Int = try {
        StreamCoreNative.nativeQuerySupportedCodecs()
    } catch (_: Throwable) {
        StreamViewportMapper.CODEC_MASK_H264
    }

    fun start(
        surface: Surface,
        viewportWidth: Int,
        viewportHeight: Int,
        host: String,
        serverInfo: GameStreamServerInfo,
        launch: GameStreamLaunchResult,
        options: StreamOptions,
        effectiveCodecNativeId: Int,
        isRemoteNetwork: Boolean,
    ) {
        synchronized(stateLock) {
            if (started) {
                throw StreamCoreException.AlreadyStarted()
            }
            started = true
        }

        _sessionState.value = RemoteSessionState.Connecting("正在初始化串流核心…")

        val callback = object : StreamCoreCallback {
            override fun onStage(stage: Int, stageName: String) {
                _sessionState.value = RemoteSessionState.Connecting(stageName)
                onStageChanged?.invoke(stage, stageName)
            }

            override fun onConnected() {
                _sessionState.value = RemoteSessionState.Connected
                onConnected?.invoke()
            }

            override fun onDisconnected(errorCode: Int, message: String) {
                synchronized(stateLock) {
                    started = false
                }
                _sessionState.value = RemoteSessionState.Disconnected(errorCode, message)
                onDisconnected?.invoke(errorCode, message)
            }

            override fun onConnectionStatus(isPoor: Boolean) {
                if (isStarted) {
                    _sessionState.value = if (isPoor) {
                        RemoteSessionState.PoorConnection
                    } else {
                        RemoteSessionState.Connected
                    }
                }
                onConnectionQualityChanged?.invoke(isPoor)
            }

            override fun onStats(
                receivedFps: Double,
                renderedFps: Double,
                decodeTimeMs: Double,
                rttMs: Int,
                rttVarianceMs: Int,
                bitrateKbps: Int,
                droppedFrames: Int,
                videoWidth: Int,
                videoHeight: Int,
                activeCodec: Int,
                hwAccelerated: Boolean,
                activeBitDepth: Int,
                activeChroma444: Boolean,
                activeFullRange: Boolean,
                activeHdr: Boolean,
            ) {
                val updated = StreamMetrics(
                    receivedFps = receivedFps,
                    renderedFps = renderedFps,
                    decodeTimeMs = decodeTimeMs,
                    rttMs = rttMs,
                    rttVarianceMs = rttVarianceMs,
                    bitrateKbps = bitrateKbps,
                    droppedFrames = droppedFrames,
                    videoWidth = videoWidth,
                    videoHeight = videoHeight,
                    activeCodec = activeCodec,
                    hwAccelerated = hwAccelerated,
                    activeBitDepth = activeBitDepth,
                    activeChroma444 = activeChroma444,
                    activeFullRange = activeFullRange,
                    activeHdr = activeHdr,
                )
                _metrics.value = updated
                onStatsUpdated?.invoke(updated)
            }
        }

        val sharp = options.sharpeningPercent.coerceIn(
            StreamOptions.MIN_SHARPENING_PERCENT,
            StreamOptions.MAX_SHARPENING_PERCENT,
        )

        val rc = try {
            StreamCoreNative.nativeStart(
                surface = surface,
                viewportWidth = viewportWidth.coerceAtLeast(1),
                viewportHeight = viewportHeight.coerceAtLeast(1),
                host = host,
                appVersion = serverInfo.appVersion,
                gfeVersion = serverInfo.gfeVersion,
                rtspSessionUrl = launch.sessionUrl,
                width = options.width,
                height = options.height,
                fps = options.fps,
                bitrateKbps = options.bitrateKbps,
                serverCodecModeSupport = serverInfo.serverCodecModeSupport,
                preferredCodec = effectiveCodecNativeId,
                hardwareDecode = options.hardwareDecoding,
                streamingRemotely = if (isRemoteNetwork) 1 else 0,
                aesKey = launch.remoteInputAesKey,
                aesIv = launch.remoteInputAesIv,
                fullColorRange = options.fullColorRange,
                enable10Bit = options.enable10Bit,
                enableYuv444 = options.enableYuv444,
                sharpeningPercent = sharp,
                callback = callback,
            )
        } catch (t: Throwable) {
            synchronized(stateLock) { started = false }
            _sessionState.value = RemoteSessionState.Failed(t.message ?: "无法加载原生串流核心")
            throw StreamCoreException.LibraryNotFound(t.message ?: "UnsatisfiedLinkError")
        }

        if (rc != 0) {
            synchronized(stateLock) { started = false }
            _sessionState.value = RemoteSessionState.Failed("启动原生串流核心失败（错误码 $rc）")
            throw StreamCoreException.StartFailed(rc)
        }
    }

    fun stop() {
        val wasStarted = synchronized(stateLock) {
            val prev = started
            started = false
            prev
        }
        if (!wasStarted) return
        try {
            StreamCoreNative.nativeStop()
        } catch (_: Throwable) {
        }
        _sessionState.value = RemoteSessionState.Idle
    }

    fun resize(width: Int, height: Int) {
        if (!isStarted || width <= 0 || height <= 0) return
        StreamCoreNative.nativeResize(width, height)
    }

    fun setAudioMuted(muted: Boolean) {
        if (!isStarted) return
        StreamCoreNative.nativeSetAudioMuted(muted)
    }

    fun setSharpening(percent: Int) {
        if (!isStarted) return
        val clamped = percent.coerceIn(StreamOptions.MIN_SHARPENING_PERCENT, StreamOptions.MAX_SHARPENING_PERCENT)
        StreamCoreNative.nativeSetSharpening(clamped)
    }

    fun sendMousePosition(x: Short, y: Short, refWidth: Short, refHeight: Short): Int {
        if (!isStarted) return -1
        return StreamCoreNative.nativeSendMousePosition(x, y, refWidth, refHeight)
    }

    fun sendMouseMove(dx: Short, dy: Short): Int {
        if (!isStarted) return -1
        return StreamCoreNative.nativeSendMouseMove(dx, dy)
    }

    fun sendMouseButton(action: Byte, button: Int): Int {
        if (!isStarted) return -1
        return StreamCoreNative.nativeSendMouseButton(action, button)
    }

    fun sendScrollV(highResDelta: Short): Int {
        if (!isStarted) return -1
        return StreamCoreNative.nativeSendScrollV(highResDelta)
    }

    fun sendScrollH(highResDelta: Short): Int {
        if (!isStarted) return -1
        return StreamCoreNative.nativeSendScrollH(highResDelta)
    }

    fun sendKeyEvent(vkCode: Short, keyAction: Byte, modifiers: Byte): Int {
        if (!isStarted) return -1
        return StreamCoreNative.nativeSendKeyEvent(vkCode, keyAction, modifiers)
    }

    fun sendUtf8Text(text: String): Int {
        if (!isStarted || text.isEmpty()) return 0
        return StreamCoreNative.nativeSendUtf8Text(text)
    }

    fun sendHotkey(hotkeyId: Int): Int {
        if (!isStarted) return -1
        return StreamCoreNative.nativeSendHotkey(hotkeyId)
    }

    companion object {
        const val BTN_ACTION_PRESS: Byte = 0x07
        const val BTN_ACTION_RELEASE: Byte = 0x08
        const val BTN_LEFT: Int = 0x01
        const val BTN_MIDDLE: Int = 0x02
        const val BTN_RIGHT: Int = 0x03
        const val BTN_X1: Int = 0x04
        const val BTN_X2: Int = 0x05

        const val KEY_DOWN: Byte = 0x03
        const val KEY_UP: Byte = 0x04

        const val HOTKEY_CTRL_ALT_DEL: Int = 1
        const val HOTKEY_WIN: Int = 2
        const val HOTKEY_WIN_D: Int = 3
        const val HOTKEY_ALT_TAB: Int = 4
        const val HOTKEY_CTRL_SHIFT_ESC: Int = 5
        const val HOTKEY_WIN_L: Int = 6
    }
}
