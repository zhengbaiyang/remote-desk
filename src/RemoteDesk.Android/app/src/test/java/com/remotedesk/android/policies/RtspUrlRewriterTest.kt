package com.remotedesk.android.policies

import com.remotedesk.android.gamestream.GameStreamLaunchResult
import org.junit.Assert.assertEquals
import org.junit.Test

class RtspUrlRewriterTest {
    @Test
    fun rewritesIpv4AndPreservesPortAndQuery() {
        val raw = "rtsp://10.126.126.10:48010/stream?session=abc123&mode=1"
        val rewritten = RtspUrlRewriter.rewriteHost(raw)
        assertEquals("rtsp://127.0.0.1:48010/stream?session=abc123&mode=1", rewritten)
    }

    @Test
    fun rewritesIpv6AndHandlesBracketedTarget() {
        val raw = "rtsp://user@[fe80::1]:48010/video"
        assertEquals("rtsp://user@127.0.0.1:48010/video", RtspUrlRewriter.rewriteHost(raw))

        val toIpv6 = RtspUrlRewriter.rewriteHost("rtsp://192.168.1.50:48010/video", "::1")
        assertEquals("rtsp://[::1]:48010/video", toIpv6)
    }

    @Test
    fun rewritesLaunchResultPreservingAesKeyAndIv() {
        val key = ByteArray(16) { it.toByte() }
        val iv = ByteArray(16) { (it + 16).toByte() }
        val launch = GameStreamLaunchResult(
            sessionUrl = "rtsp://10.126.126.8:48010",
            remoteInputAesKey = key,
            remoteInputAesIv = iv,
        )
        val rewritten = RtspUrlRewriter.rewriteLaunchResult(launch)
        assertEquals("rtsp://127.0.0.1:48010", rewritten.sessionUrl)
        assertEquals(key.toList(), rewritten.remoteInputAesKey.toList())
        assertEquals(iv.toList(), rewritten.remoteInputAesIv.toList())
    }
}
