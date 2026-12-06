package com.remotedesk.android.security

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentHmacAuthTest {
    @Test
    fun computeAndVerifyValidSignature() {
        val auth = AgentHmacAuth()
        val key = "test-agent-auth-key-0123456789"
        val now = 1_700_000_000L
        val nonce = "0123456789abcdef01234567"
        val body = """{"pin":"1234","clientName":"Pixel"}""".toByteArray(Charsets.UTF_8)

        val sig = AgentHmacAuth.computeSignature(
            authKey = key,
            method = "post",
            path = "/agent/v1/pair",
            timestamp = now,
            nonce = nonce,
            body = body,
        )
        assertEquals(64, sig.length)
        assertTrue(CryptoHexHelpers.isLowerHex(sig, 64))

        assertTrue(
            auth.verifySignature(
                authKey = key,
                method = "POST",
                path = "/agent/v1/pair",
                timestamp = now,
                nonce = nonce,
                body = body,
                providedSignatureHex = sig,
                nowUnixSeconds = now + 30L,
            ),
        )

        // Replay with same nonce must fail.
        assertFalse(
            auth.verifySignature(
                authKey = key,
                method = "POST",
                path = "/agent/v1/pair",
                timestamp = now,
                nonce = nonce,
                body = body,
                providedSignatureHex = sig,
                nowUnixSeconds = now + 31L,
            ),
        )
    }

    @Test
    fun rejectsClockSkewWrongKeyAndTamperedBody() {
        val auth = AgentHmacAuth()
        val key = "secret-key"
        val now = 1_700_000_000L
        val body = """{"enabled":true}""".toByteArray(Charsets.UTF_8)

        val sig1 = AgentHmacAuth.computeSignature(key, "GET", "/agent/v1/info", now, "nonce-value-1", ByteArray(0))
        assertFalse(
            auth.verifySignature(key, "GET", "/agent/v1/info", now, "nonce-value-1", ByteArray(0), sig1, now + 61L),
        )
        assertTrue(
            auth.verifySignature(key, "GET", "/agent/v1/info", now, "nonce-value-1", ByteArray(0), sig1, now - 60L),
        )

        val sig2 = AgentHmacAuth.computeSignature(key, "POST", "/agent/v1/privacy", now, "nonce-value-2", body)
        assertFalse(
            auth.verifySignature("wrong-key", "POST", "/agent/v1/privacy", now, "nonce-value-2", body, sig2, now),
        )
        assertFalse(
            auth.verifySignature(key, "POST", "/agent/v1/privacy", now, "nonce-value-2", "tampered".toByteArray(), sig2, now),
        )
        assertFalse(
            auth.verifySignature(key, "POST", "/agent/v1/privacy", now, "short", body, sig2, now),
        )
    }
}
