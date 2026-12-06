package com.remotedesk.android.gamestream

import android.content.Context
import com.remotedesk.android.models.RemoteDeskException
import com.remotedesk.android.security.CryptoHexHelpers
import okhttp3.OkHttpClient
import java.io.ByteArrayInputStream
import java.io.File
import java.net.Socket
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.Principal
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Date
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.TrustManager
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509TrustManager

class GameStreamIdentity(
    val uniqueId: String,
    val certificateDer: ByteArray,
    val certificate: X509Certificate,
    val privateKey: PrivateKey,
    rawClientCertPem: String,
) {
    val clientCertPem: String = normalizePemLineEndings(rawClientCertPem)
    val clientCertSignature: ByteArray = Asn1DerBuilder.extractCertificateSignatureBytes(certificateDer)
    val clientCertPemHex: String = CryptoHexHelpers.toLowerHex(clientCertPem.toByteArray(Charsets.UTF_8))

    fun signData(data: ByteArray, useSha256: Boolean): ByteArray {
        val alg = if (useSha256) "SHA256withRSA" else "SHA1withRSA"
        val sig = Signature.getInstance(alg)
        sig.initSign(privateKey)
        sig.update(data)
        return sig.sign()
    }

    fun configureMtlsOkHttpBuilder(builder: OkHttpClient.Builder): OkHttpClient.Builder {
        val keyManager = object : X509ExtendedKeyManager() {
            override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?): Array<String> =
                arrayOf("client")

            override fun chooseClientAlias(
                keyType: Array<out String>?,
                issuers: Array<out Principal>?,
                socket: Socket?,
            ): String = "client"

            override fun chooseEngineClientAlias(
                keyType: Array<out String>?,
                issuers: Array<out Principal>?,
                engine: SSLEngine?,
            ): String = "client"

            override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? = null

            override fun chooseServerAlias(
                keyType: String?,
                issuers: Array<out Principal>?,
                socket: Socket?,
            ): String? = null

            override fun getCertificateChain(alias: String?): Array<X509Certificate>? =
                if (alias == "client") arrayOf(certificate) else null

            override fun getPrivateKey(alias: String?): PrivateKey? =
                if (alias == "client") privateKey else null
        }

        val trustManager = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = Unit
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }

        val sslContext = SSLContext.getInstance("TLS")
        sslContext.init(arrayOf(keyManager), arrayOf<TrustManager>(trustManager), SecureRandom())
        return builder
            .sslSocketFactory(sslContext.socketFactory, trustManager)
            .hostnameVerifier(HostnameVerifier { _, _ -> true })
    }

    companion object {
        fun getDefaultDirectory(context: Context): File =
            File(context.applicationContext.filesDir, "stream-identity")

        fun loadOrCreate(context: Context): GameStreamIdentity =
            loadOrCreate(getDefaultDirectory(context))

        fun loadOrCreate(directory: File): GameStreamIdentity {
            directory.mkdirs()
            val certFile = File(directory, "client.crt")
            val keyFile = File(directory, "client.key")
            val uidFile = File(directory, "uniqueid.txt")

            if (certFile.exists() && keyFile.exists() && uidFile.exists()) {
                try {
                    val uid = uidFile.readText(Charsets.US_ASCII).trim()
                    val certPem = certFile.readText(Charsets.US_ASCII)
                    val keyPem = keyFile.readText(Charsets.US_ASCII)
                    if (isValidHexUid(uid) && certPem.isNotEmpty() && keyPem.isNotEmpty()) {
                        return buildIdentity(uid, certPem, keyPem)
                    }
                } catch (_: Exception) {
                    // Regenerate corrupted identity files cleanly.
                }
            }

            val newUid = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(8))
            val kpg = KeyPairGenerator.getInstance("RSA")
            kpg.initialize(2048, SecureRandom())
            val keyPair = kpg.generateKeyPair()

            val nowMs = System.currentTimeMillis()
            val notBefore = Date(nowMs - 86_400_000L)
            val notAfter = Date(nowMs + 20L * 365L * 86_400_000L)
            val serial = CryptoHexHelpers.randomBytes(8)

            val tbsDer = Asn1DerBuilder.buildTbsCertificateFromSpki(
                serialNumber = serial,
                commonName = "NVIDIA GameStream Client",
                notBefore = notBefore,
                notAfter = notAfter,
                spkiDer = keyPair.public.encoded,
            )

            val sig = Signature.getInstance("SHA256withRSA").run {
                initSign(keyPair.private)
                update(tbsDer)
                sign()
            }

            val certDer = Asn1DerBuilder.buildSignedCertificate(tbsDer, sig)
            val certPem = Asn1DerBuilder.encodePem("CERTIFICATE", certDer)
            val pkcs8Der = keyPair.private.encoded
            val keyPem = Asn1DerBuilder.encodePem("PRIVATE KEY", pkcs8Der)

            uidFile.writeText(newUid, Charsets.UTF_8)
            certFile.writeText(certPem, Charsets.UTF_8)
            keyFile.writeText(keyPem, Charsets.UTF_8)
            keyFile.setReadable(false, false)
            keyFile.setReadable(true, true)

            return buildIdentity(newUid, certPem, keyPem)
        }

        fun verifySignature(
            certificateDer: ByteArray,
            data: ByteArray,
            signature: ByteArray,
            useSha256: Boolean,
        ): Boolean {
            val cert = try {
                CertificateFactory.getInstance("X.509")
                    .generateCertificate(ByteArrayInputStream(certificateDer)) as X509Certificate
            } catch (e: Exception) {
                throw RemoteDeskException.InvalidData("目标主机证书不包含有效的 RSA 公钥。")
            }
            val alg = if (useSha256) "SHA256withRSA" else "SHA1withRSA"
            val verifier = Signature.getInstance(alg)
            verifier.initVerify(cert.publicKey)
            verifier.update(data)
            return verifier.verify(signature)
        }

        fun extractCertificateSignatureBytes(certPem: String): Pair<ByteArray, ByteArray> {
            val (_, der) = Asn1DerBuilder.decodePem(certPem)
            val sig = Asn1DerBuilder.extractCertificateSignatureBytes(der)
            return der to sig
        }

        private fun buildIdentity(uniqueId: String, certPem: String, keyPem: String): GameStreamIdentity {
            val (_, certDer) = Asn1DerBuilder.decodePem(certPem)
            val x509 = try {
                CertificateFactory.getInstance("X.509")
                    .generateCertificate(ByteArrayInputStream(certDer)) as X509Certificate
            } catch (e: Exception) {
                throw RemoteDeskException.InvalidData("无法解析 GameStream X.509 证书。")
            }

            val (keyLabel, rawKeyDer) = Asn1DerBuilder.decodePem(keyPem)
            if (keyLabel == "RSA PRIVATE KEY") {
                throw RemoteDeskException.CryptoError("不支持裸 PKCS#1 私钥文件，请重新生成 PKCS#8 客户端凭据。")
            }
            val privKey = try {
                KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(rawKeyDer))
            } catch (e: Exception) {
                throw RemoteDeskException.CryptoError("无法导入 RSA 私钥：${e.message}", e)
            }

            return GameStreamIdentity(
                uniqueId = uniqueId,
                certificateDer = certDer,
                certificate = x509,
                privateKey = privKey,
                rawClientCertPem = certPem,
            )
        }

        private fun normalizePemLineEndings(pem: String): String =
            pem.replace("\r\n", "\n").trim() + "\n"

        private fun isValidHexUid(uid: String): Boolean {
            if (uid.length != 16) return false
            return uid.all { it in '0'..'9' || it in 'A'..'F' || it in 'a'..'f' }
        }
    }
}
