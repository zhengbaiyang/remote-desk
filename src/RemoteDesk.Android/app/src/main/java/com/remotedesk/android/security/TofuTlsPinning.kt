package com.remotedesk.android.security

import okhttp3.OkHttpClient
import java.security.KeyStore
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSession
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

class TofuTlsPinning(
    expectedThumbprint: String?,
    private val allowTrustOnFirstUse: Boolean,
    private val systemTrustManager: X509TrustManager? = defaultSystemTrustManager(),
) {
    data class MismatchInfo(
        val expected: String,
        val actual: String,
    )

    private val lock = Any()
    private val normalizedExpected: String? = expectedThumbprint
        ?.trim()
        ?.takeIf { it.isNotEmpty() }
        ?.uppercase()

    @Volatile
    private var _observedThumbprint: String? = null

    @Volatile
    private var _mismatch: MismatchInfo? = null

    @Volatile
    private var _acceptedViaSystemTrust: Boolean = false

    val observedThumbprint: String?
        get() = synchronized(lock) { _observedThumbprint }

    val mismatch: MismatchInfo?
        get() = synchronized(lock) { _mismatch }

    fun evaluate(leafCertificate: X509Certificate?, systemTrusted: Boolean): Boolean {
        if (systemTrusted) {
            synchronized(lock) { _acceptedViaSystemTrust = true }
            return true
        }
        val cert = leafCertificate ?: return false
        val actual = sha256Thumbprint(cert)
        return evaluate(actualThumbprint = actual, systemTrusted = false)
    }

    fun evaluate(actualThumbprint: String, systemTrusted: Boolean): Boolean {
        if (systemTrusted) {
            synchronized(lock) { _acceptedViaSystemTrust = true }
            return true
        }
        val actual = actualThumbprint.trim().uppercase()
        if (actual.isEmpty()) return false

        synchronized(lock) {
            if (normalizedExpected != null) {
                if (actual.equals(normalizedExpected, ignoreCase = true)) {
                    _observedThumbprint = actual
                    return true
                }
                _mismatch = MismatchInfo(expected = normalizedExpected, actual = actual)
                return false
            }

            if (allowTrustOnFirstUse) {
                _observedThumbprint = actual
                return true
            }

            return false
        }
    }

    fun createTrustManager(): X509TrustManager = object : X509TrustManager {
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit

        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            if (chain.isNullOrEmpty()) {
                throw CertificateException("Server presented an empty certificate chain.")
            }
            val sysTrusted = isSystemTrusted(chain, authType ?: "RSA")
            if (sysTrusted) {
                synchronized(lock) { _acceptedViaSystemTrust = true }
                return
            }
            val leaf = chain[0]
            if (!evaluate(leafCertificate = leaf, systemTrusted = false)) {
                val m = mismatch
                if (m != null) {
                    throw CertificateException(
                        "TLS certificate thumbprint mismatch: expected ${m.expected}, actual ${m.actual}",
                    )
                }
                throw CertificateException("TLS certificate not trusted and TOFU is disabled.")
            }
        }

        override fun getAcceptedIssuers(): Array<X509Certificate> =
            systemTrustManager?.acceptedIssuers ?: emptyArray()
    }

    fun createHostnameVerifier(): HostnameVerifier = HostnameVerifier { hostname: String, session: SSLSession ->
        if (synchronized(lock) { !_acceptedViaSystemTrust && _observedThumbprint != null }) {
            // Self-signed TOFU/pinned certificate already matched by SHA-256 thumbprint.
            return@HostnameVerifier true
        }
        HttpsURLConnection.getDefaultHostnameVerifier().verify(hostname, session)
    }

    fun configureOkHttpBuilder(builder: OkHttpClient.Builder): OkHttpClient.Builder {
        val tm = createTrustManager()
        val sslContext = SSLContext.getInstance("TLS")
        sslContext.init(null, arrayOf(tm), null)
        return builder
            .sslSocketFactory(sslContext.socketFactory, tm)
            .hostnameVerifier(createHostnameVerifier())
    }

    private fun isSystemTrusted(chain: Array<out X509Certificate>, authType: String): Boolean {
        val tm = systemTrustManager ?: return false
        return try {
            tm.checkServerTrusted(chain, authType)
            true
        } catch (_: Exception) {
            false
        }
    }

    companion object {
        fun sha256Thumbprint(certificate: X509Certificate): String =
            CryptoHexHelpers.toUpperHex(CryptoHexHelpers.sha256(certificate.encoded))

        fun defaultSystemTrustManager(): X509TrustManager? {
            return try {
                val factory = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm())
                factory.init(null as KeyStore?)
                factory.trustManagers.filterIsInstance<X509TrustManager>().firstOrNull()
            } catch (_: Exception) {
                null
            }
        }
    }
}
