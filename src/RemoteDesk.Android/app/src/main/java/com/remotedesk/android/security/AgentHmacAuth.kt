package com.remotedesk.android.security

import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlin.math.abs

class AgentHmacAuth {
    private val lock = Any()
    private val seenNonces = HashMap<String, Long>()

    fun verifySignature(
        authKey: String?,
        method: String,
        path: String,
        timestamp: Long,
        nonce: String?,
        body: ByteArray,
        providedSignatureHex: String?,
        nowUnixSeconds: Long? = null,
    ): Boolean {
        val bodyHash = CryptoHexHelpers.sha256Hex(body)
        return verifySignatureFromBodyHash(
            authKey = authKey,
            method = method,
            path = path,
            timestamp = timestamp,
            nonce = nonce,
            bodySha256Hex = bodyHash,
            providedSignatureHex = providedSignatureHex,
            nowUnixSeconds = nowUnixSeconds,
        )
    }

    fun verifySignatureFromBodyHash(
        authKey: String?,
        method: String,
        path: String,
        timestamp: Long,
        nonce: String?,
        bodySha256Hex: String?,
        providedSignatureHex: String?,
        nowUnixSeconds: Long? = null,
    ): Boolean {
        if (authKey.isNullOrEmpty() || nonce.isNullOrEmpty() || bodySha256Hex.isNullOrEmpty() || providedSignatureHex.isNullOrEmpty()) {
            return false
        }
        if (nonce.length !in 8..64) {
            return false
        }

        val normalizedHash = bodySha256Hex.trim().lowercase()
        if (!CryptoHexHelpers.isLowerHex(normalizedHash, 64)) {
            return false
        }

        val now = nowUnixSeconds ?: (System.currentTimeMillis() / 1000L)
        if (abs(now - timestamp) > MAX_CLOCK_SKEW_SECONDS) {
            return false
        }

        val expectedHex = computeSignatureFromBodyHash(
            authKey = authKey,
            method = method,
            path = path,
            timestamp = timestamp,
            nonce = nonce,
            bodySha256Hex = normalizedHash,
        )

        val expectedBytes = CryptoHexHelpers.fromHex(expectedHex) ?: return false
        val providedBytes = CryptoHexHelpers.fromHex(providedSignatureHex.trim()) ?: return false
        if (!CryptoHexHelpers.constantTimeEqual(expectedBytes, providedBytes)) {
            return false
        }

        synchronized(lock) {
            pruneExpiredNoncesLocked(now)
            if (seenNonces.containsKey(nonce)) {
                return false
            }
            seenNonces[nonce] = now
            return true
        }
    }

    private fun pruneExpiredNoncesLocked(now: Long) {
        if (seenNonces.size < 256) return
        val cutoff = now - MAX_CLOCK_SKEW_SECONDS * 2L
        val it = seenNonces.entries.iterator()
        while (it.hasNext()) {
            if (it.next().value < cutoff) {
                it.remove()
            }
        }
    }

    companion object {
        const val HEADER_TIMESTAMP = "X-RD-Timestamp"
        const val HEADER_NONCE = "X-RD-Nonce"
        const val HEADER_SIGNATURE = "X-RD-Signature"
        const val HEADER_FILE_SHA256 = "X-RD-File-Sha256"
        const val HEADER_FILE_NAME = "X-RD-File-Name"
        const val MAX_CLOCK_SKEW_SECONDS: Long = 60L

        fun computeSignature(
            authKey: String,
            method: String,
            path: String,
            timestamp: Long,
            nonce: String,
            body: ByteArray,
        ): String {
            val bodyHash = CryptoHexHelpers.sha256Hex(body)
            return computeSignatureFromBodyHash(
                authKey = authKey,
                method = method,
                path = path,
                timestamp = timestamp,
                nonce = nonce,
                bodySha256Hex = bodyHash,
            )
        }

        fun computeSignatureFromBodyHash(
            authKey: String,
            method: String,
            path: String,
            timestamp: Long,
            nonce: String,
            bodySha256Hex: String,
        ): String {
            val normalizedHash = bodySha256Hex.trim().lowercase()
            val canonical = "${method.uppercase()}\n$path\n$timestamp\n$nonce\n$normalizedHash"
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(authKey.toByteArray(Charsets.UTF_8), "HmacSHA256"))
            val digest = mac.doFinal(canonical.toByteArray(Charsets.UTF_8))
            return CryptoHexHelpers.toLowerHex(digest)
        }
    }
}
