package com.remotedesk.android.policies

import com.remotedesk.android.models.StreamOptions
import com.remotedesk.android.models.VideoCodecPreference
import kotlin.math.roundToInt

data class ViewportRect(
    val offsetX: Int,
    val offsetY: Int,
    val drawWidth: Int,
    val drawHeight: Int,
)

data class ResolvedCodecSelection(
    val nativeCodecId: Int,
    val effectiveCodec: VideoCodecPreference,
    val fellBackToH264: Boolean,
)

object StreamViewportMapper {
    const val CODEC_MASK_H264: Int = 0x0001
    const val CODEC_MASK_HEVC: Int = 0x0002
    const val CODEC_MASK_AV1: Int = 0x0004
    const val CODEC_MASK_HEVC_10BIT: Int = 0x0010
    const val CODEC_MASK_AV1_10BIT: Int = 0x0020
    const val CODEC_MASK_H264_444: Int = 0x0040
    const val CODEC_MASK_HEVC_444: Int = 0x0080
    const val CODEC_MASK_AV1_444: Int = 0x0100

    const val NATIVE_PREF_CODEC_AUTO: Int = 0
    const val NATIVE_PREF_CODEC_H264: Int = 1
    const val NATIVE_PREF_CODEC_HEVC: Int = 2
    const val NATIVE_PREF_CODEC_AV1: Int = 3

    fun computeLetterboxRect(
        hostWidth: Int,
        hostHeight: Int,
        streamWidth: Int,
        streamHeight: Int,
    ): ViewportRect {
        if (hostWidth <= 0 || hostHeight <= 0 || streamWidth <= 0 || streamHeight <= 0) {
            return ViewportRect(
                offsetX = 0,
                offsetY = 0,
                drawWidth = hostWidth.coerceAtLeast(1),
                drawHeight = hostHeight.coerceAtLeast(1),
            )
        }

        val hostAspect = hostWidth.toDouble() / hostHeight.toDouble()
        val streamAspect = streamWidth.toDouble() / streamHeight.toDouble()

        var drawW = hostWidth
        var drawH = hostHeight
        var offX = 0
        var offY = 0

        if (hostAspect > streamAspect) {
            drawH = hostHeight
            drawW = (hostHeight.toDouble() * streamAspect).roundToInt().coerceIn(1, hostWidth)
            offX = (hostWidth - drawW) / 2
        } else if (hostAspect < streamAspect) {
            drawW = hostWidth
            drawH = (hostWidth.toDouble() / streamAspect).roundToInt().coerceIn(1, hostHeight)
            offY = (hostHeight - drawH) / 2
        }

        return ViewportRect(offsetX = offX, offsetY = offY, drawWidth = drawW, drawHeight = drawH)
    }

    fun mapClientToStream(
        clientX: Double,
        clientY: Double,
        hostWidth: Int,
        hostHeight: Int,
        streamWidth: Int,
        streamHeight: Int,
    ): Pair<Short, Short> {
        val rect = computeLetterboxRect(hostWidth, hostHeight, streamWidth, streamHeight)
        val relX = (clientX - rect.offsetX.toDouble()).coerceIn(0.0, rect.drawWidth.toDouble())
        val relY = (clientY - rect.offsetY.toDouble()).coerceIn(0.0, rect.drawHeight.toDouble())

        val sx = (relX / rect.drawWidth.toDouble() * streamWidth.toDouble()).roundToInt()
        val sy = (relY / rect.drawHeight.toDouble() * streamHeight.toDouble()).roundToInt()

        val clampedX = sx.coerceIn(0, (streamWidth - 1).coerceAtLeast(1))
        val clampedY = sy.coerceIn(0, (streamHeight - 1).coerceAtLeast(1))
        return clampedX.toShort() to clampedY.toShort()
    }

    fun resolveEffectiveCodec(
        requested: VideoCodecPreference,
        supportedMask: Int,
    ): ResolvedCodecSelection {
        val hasHevc = (supportedMask and CODEC_MASK_HEVC) != 0
        val hasAv1 = (supportedMask and CODEC_MASK_AV1) != 0

        return when (requested) {
            VideoCodecPreference.Av1 -> when {
                hasAv1 -> ResolvedCodecSelection(NATIVE_PREF_CODEC_AV1, VideoCodecPreference.Av1, false)
                hasHevc -> ResolvedCodecSelection(NATIVE_PREF_CODEC_HEVC, VideoCodecPreference.H265, false)
                else -> ResolvedCodecSelection(NATIVE_PREF_CODEC_H264, VideoCodecPreference.H264, true)
            }
            VideoCodecPreference.H265 -> {
                if (hasHevc) ResolvedCodecSelection(NATIVE_PREF_CODEC_HEVC, VideoCodecPreference.H265, false)
                else ResolvedCodecSelection(NATIVE_PREF_CODEC_H264, VideoCodecPreference.H264, true)
            }
            VideoCodecPreference.H264 ->
                ResolvedCodecSelection(NATIVE_PREF_CODEC_H264, VideoCodecPreference.H264, false)
            VideoCodecPreference.Auto -> {
                if (hasHevc) ResolvedCodecSelection(NATIVE_PREF_CODEC_HEVC, VideoCodecPreference.H265, false)
                else ResolvedCodecSelection(NATIVE_PREF_CODEC_H264, VideoCodecPreference.H264, false)
            }
        }
    }

    fun formatCapabilitySummary(supportedMask: Int): String {
        val codecs = mutableListOf("H.264")
        if ((supportedMask and CODEC_MASK_HEVC) != 0) codecs.add("HEVC")
        if ((supportedMask and CODEC_MASK_AV1) != 0) codecs.add("AV1")

        val features = mutableListOf<String>()
        if ((supportedMask and (CODEC_MASK_HEVC_10BIT or CODEC_MASK_AV1_10BIT)) != 0) {
            features.add("10-bit")
        }
        if ((supportedMask and (CODEC_MASK_H264_444 or CODEC_MASK_HEVC_444 or CODEC_MASK_AV1_444)) != 0) {
            features.add("4:4:4")
        }

        val baseText = "本机解码支持：${codecs.joinToString(" / ")}"
        return if (features.isEmpty()) baseText else "$baseText（${features.joinToString(" · ")}）"
    }

    fun normalizeEvenResolution(width: Int, height: Int): Pair<Int, Int> {
        val clampedW = width.coerceIn(StreamOptions.MIN_WIDTH, StreamOptions.MAX_WIDTH)
        val clampedH = height.coerceIn(StreamOptions.MIN_HEIGHT, StreamOptions.MAX_HEIGHT)
        return (clampedW and 1.inv()) to (clampedH and 1.inv())
    }
}
