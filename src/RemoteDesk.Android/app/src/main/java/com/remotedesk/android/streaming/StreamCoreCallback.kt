package com.remotedesk.android.streaming

interface StreamCoreCallback {
    fun onStage(stage: Int, stageName: String)
    fun onConnected()
    fun onDisconnected(errorCode: Int, message: String)
    fun onConnectionStatus(isPoor: Boolean)
    fun onStats(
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
    )
}
