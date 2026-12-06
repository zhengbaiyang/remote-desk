package com.remotedesk.android.models

import com.remotedesk.android.policies.StreamViewportMapper
import kotlinx.serialization.Serializable

@Serializable
enum class StreamQualityPreset(val wireValue: String) {
    Ultra120("Ultra120"),
    High2K("High2K"),
    Saver("Saver"),
    Custom("Custom"),
}

@Serializable
enum class VideoCodecPreference(val wireValue: String) {
    Auto("Auto"),
    H265("H265"),
    H264("H264"),
    Av1("Av1"),
}

@Serializable
enum class ControlInputMode {
    OfficeFreePointer,
    GameRelativeLock,
}

@Serializable
data class StreamOptions(
    val preset: StreamQualityPreset,
    val width: Int,
    val height: Int,
    val fps: Int,
    val bitrateMbps: Int,
    val codec: VideoCodecPreference,
    val hardwareDecoding: Boolean,
    val fullColorRange: Boolean = true,
    val enable10Bit: Boolean = false,
    val enableYuv444: Boolean = false,
    val sharpeningPercent: Int = DEFAULT_SHARPENING_PERCENT,
) {
    val resolutionArgument: String get() = "${width}x${height}"
    val bitrateKbps: Int get() = bitrateMbps * 1000

    val codecArgument: String
        get() = when (codec) {
            VideoCodecPreference.Auto -> "auto"
            VideoCodecPreference.H264 -> "H.264"
            VideoCodecPreference.H265 -> "HEVC"
            VideoCodecPreference.Av1 -> "AV1"
        }

    val decoderArgument: String
        get() = if (hardwareDecoding) "hardware" else "software"

    fun validate(): StreamOptions {
        if (width < MIN_WIDTH || width > MAX_WIDTH) {
            throw RemoteDeskException.OutOfRange("分辨率宽度必须在 $MIN_WIDTH 到 $MAX_WIDTH 之间。")
        }
        if (height < MIN_HEIGHT || height > MAX_HEIGHT) {
            throw RemoteDeskException.OutOfRange("分辨率高度必须在 $MIN_HEIGHT 到 $MAX_HEIGHT 之间。")
        }
        if (fps < MIN_FPS || fps > MAX_FPS) {
            throw RemoteDeskException.OutOfRange("帧率必须在 $MIN_FPS 到 $MAX_FPS FPS 之间。")
        }
        if (bitrateMbps < MIN_BITRATE_MBPS || bitrateMbps > MAX_BITRATE_MBPS) {
            throw RemoteDeskException.OutOfRange("码率必须在 $MIN_BITRATE_MBPS 到 $MAX_BITRATE_MBPS Mbps 之间。")
        }
        if (sharpeningPercent < MIN_SHARPENING_PERCENT || sharpeningPercent > MAX_SHARPENING_PERCENT) {
            throw RemoteDeskException.OutOfRange("锐化强度必须在 $MIN_SHARPENING_PERCENT 到 $MAX_SHARPENING_PERCENT 之间。")
        }
        return this
    }

    companion object {
        const val MIN_WIDTH = 640
        const val MAX_WIDTH = 7680
        const val MIN_HEIGHT = 480
        const val MAX_HEIGHT = 4320
        const val MIN_FPS = 30
        const val MAX_FPS = 240
        const val MIN_BITRATE_MBPS = 2
        const val MAX_BITRATE_MBPS = 150
        const val MIN_SHARPENING_PERCENT = 0
        const val MAX_SHARPENING_PERCENT = 100
        const val DEFAULT_SHARPENING_PERCENT = 30

        fun fromPreset(preset: StreamQualityPreset): StreamOptions = when (preset) {
            StreamQualityPreset.Ultra120 -> StreamOptions(
                preset = StreamQualityPreset.Ultra120,
                width = 1920,
                height = 1080,
                fps = 120,
                bitrateMbps = 45,
                codec = VideoCodecPreference.H265,
                hardwareDecoding = true,
                fullColorRange = true,
                enable10Bit = false,
                enableYuv444 = false,
                sharpeningPercent = DEFAULT_SHARPENING_PERCENT,
            )
            StreamQualityPreset.High2K -> StreamOptions(
                preset = StreamQualityPreset.High2K,
                width = 2560,
                height = 1440,
                fps = 60,
                bitrateMbps = 35,
                codec = VideoCodecPreference.H265,
                hardwareDecoding = true,
                fullColorRange = true,
                enable10Bit = false,
                enableYuv444 = false,
                sharpeningPercent = DEFAULT_SHARPENING_PERCENT,
            )
            StreamQualityPreset.Saver -> StreamOptions(
                preset = StreamQualityPreset.Saver,
                width = 1920,
                height = 1080,
                fps = 60,
                bitrateMbps = 12,
                codec = VideoCodecPreference.H264,
                hardwareDecoding = true,
                fullColorRange = true,
                enable10Bit = false,
                enableYuv444 = false,
                sharpeningPercent = 20,
            )
            StreamQualityPreset.Custom -> StreamOptions(
                preset = StreamQualityPreset.Custom,
                width = 2560,
                height = 1440,
                fps = 60,
                bitrateMbps = 35,
                codec = VideoCodecPreference.H265,
                hardwareDecoding = true,
                fullColorRange = true,
                enable10Bit = false,
                enableYuv444 = false,
                sharpeningPercent = DEFAULT_SHARPENING_PERCENT,
            )
        }

        fun create(
            preset: StreamQualityPreset,
            width: Int,
            height: Int,
            fps: Int,
            bitrateMbps: Int,
            codec: VideoCodecPreference,
            hardwareDecoding: Boolean,
            fullColorRange: Boolean = true,
            enable10Bit: Boolean = false,
            enableYuv444: Boolean = false,
            sharpeningPercent: Int = DEFAULT_SHARPENING_PERCENT,
        ): StreamOptions = StreamOptions(
            preset = preset,
            width = width,
            height = height,
            fps = fps,
            bitrateMbps = bitrateMbps,
            codec = codec,
            hardwareDecoding = hardwareDecoding,
            fullColorRange = fullColorRange,
            enable10Bit = enable10Bit,
            enableYuv444 = enableYuv444,
            sharpeningPercent = sharpeningPercent,
        ).validate()

        fun normalize(options: StreamOptions?): StreamOptions {
            if (options == null) return fromPreset(StreamQualityPreset.High2K)
            return StreamOptions(
                preset = options.preset,
                width = options.width.coerceIn(MIN_WIDTH, MAX_WIDTH),
                height = options.height.coerceIn(MIN_HEIGHT, MAX_HEIGHT),
                fps = options.fps.coerceIn(MIN_FPS, MAX_FPS),
                bitrateMbps = options.bitrateMbps.coerceIn(MIN_BITRATE_MBPS, MAX_BITRATE_MBPS),
                codec = options.codec,
                hardwareDecoding = options.hardwareDecoding,
                fullColorRange = options.fullColorRange,
                enable10Bit = options.enable10Bit,
                enableYuv444 = options.enableYuv444,
                sharpeningPercent = options.sharpeningPercent.coerceIn(MIN_SHARPENING_PERCENT, MAX_SHARPENING_PERCENT),
            )
        }
    }
}

@Serializable
data class StreamMetrics(
    val receivedFps: Double = 0.0,
    val renderedFps: Double = 0.0,
    val decodeTimeMs: Double = 0.0,
    val rttMs: Int = 0,
    val rttVarianceMs: Int = 0,
    val bitrateKbps: Int = 0,
    val droppedFrames: Int = 0,
    val videoWidth: Int = 0,
    val videoHeight: Int = 0,
    val activeCodec: Int = StreamViewportMapper.NATIVE_PREF_CODEC_H264,
    val hwAccelerated: Boolean = false,
    val activeBitDepth: Int = 8,
    val activeChroma444: Boolean = false,
    val activeFullRange: Boolean = false,
    val activeHdr: Boolean = false,
) {
    val codecDisplayName: String
        get() = when (activeCodec) {
            StreamViewportMapper.NATIVE_PREF_CODEC_AV1 -> "AV1"
            StreamViewportMapper.NATIVE_PREF_CODEC_HEVC -> "HEVC"
            else -> "H.264"
        }

    val qualitySummaryTag: String
        get() {
            val depth = if (activeBitDepth == 10) "10bit" else "8bit"
            val chroma = if (activeChroma444) "4:4:4" else "4:2:0"
            val range = if (activeFullRange) "Full" else "Limited"
            val hdr = if (activeHdr) " · HDR" else ""
            val render = if (hwAccelerated) "HW" else "SW"
            return "$depth $chroma $range$hdr · $render"
        }
}

sealed class RemoteSessionState {
    data object Idle : RemoteSessionState()
    data class Connecting(val stage: String) : RemoteSessionState()
    data object Connected : RemoteSessionState()
    data object PoorConnection : RemoteSessionState()
    data class Reconnecting(val reason: String) : RemoteSessionState()
    data class Disconnected(val errorCode: Int, val message: String) : RemoteSessionState()
    data class Failed(val message: String) : RemoteSessionState()
}
