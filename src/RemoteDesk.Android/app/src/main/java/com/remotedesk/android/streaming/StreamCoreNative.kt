package com.remotedesk.android.streaming

import android.view.Surface

object StreamCoreNative {
    init {
        System.loadLibrary("RemoteDesk.StreamCore")
    }

    external fun nativeQuerySupportedCodecs(): Int

    external fun nativeStart(
        surface: Surface,
        viewportWidth: Int,
        viewportHeight: Int,
        host: String,
        appVersion: String,
        gfeVersion: String,
        rtspSessionUrl: String,
        width: Int,
        height: Int,
        fps: Int,
        bitrateKbps: Int,
        serverCodecModeSupport: Int,
        preferredCodec: Int,
        hardwareDecode: Boolean,
        streamingRemotely: Int,
        aesKey: ByteArray,
        aesIv: ByteArray,
        fullColorRange: Boolean,
        enable10Bit: Boolean,
        enableYuv444: Boolean,
        sharpeningPercent: Int,
        callback: StreamCoreCallback,
    ): Int

    external fun nativeStop()
    external fun nativeResize(width: Int, height: Int)
    external fun nativeSetAudioMuted(muted: Boolean)
    external fun nativeSetSharpening(percent: Int)
    external fun nativeSendMousePosition(x: Short, y: Short, refWidth: Short, refHeight: Short): Int
    external fun nativeSendMouseMove(dx: Short, dy: Short): Int
    external fun nativeSendMouseButton(action: Byte, button: Int): Int
    external fun nativeSendScrollV(highResDelta: Short): Int
    external fun nativeSendScrollH(highResDelta: Short): Int
    external fun nativeSendKeyEvent(vkCode: Short, keyAction: Byte, modifiers: Byte): Int
    external fun nativeSendUtf8Text(text: String): Int
    external fun nativeSendHotkey(hotkeyId: Int): Int
}
