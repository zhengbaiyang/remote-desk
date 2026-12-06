package com.remotedesk.android.gamestream

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.security.KeyPairGenerator
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.Date

class Asn1DerBuilderTest {
    @Rule
    @JvmField
    val tempFolder = TemporaryFolder()

    @Test
    fun buildsValidSelfSignedX509CertificateAndExtractsSignature() {
        val kpg = KeyPairGenerator.getInstance("RSA")
        kpg.initialize(2048)
        val kp = kpg.generateKeyPair()

        val now = System.currentTimeMillis()
        val tbs = Asn1DerBuilder.buildTbsCertificateFromSpki(
            serialNumber = byteArrayOf(0x01, 0x23, 0x45, 0x67, 0x89.toByte()),
            commonName = "NVIDIA GameStream Client",
            notBefore = Date(now - 60_000L),
            notAfter = Date(now + 86_400_000L),
            spkiDer = kp.public.encoded,
        )

        val sigBytes = Signature.getInstance("SHA256withRSA").run {
            initSign(kp.private)
            update(tbs)
            sign()
        }
        val certDer = Asn1DerBuilder.buildSignedCertificate(tbs, sigBytes)

        val parsedCert = CertificateFactory.getInstance("X.509")
            .generateCertificate(ByteArrayInputStream(certDer)) as X509Certificate
        parsedCert.verify(kp.public)
        assertTrue(parsedCert.subjectX500Principal.name.contains("NVIDIA GameStream Client"))

        val extractedSig = Asn1DerBuilder.extractCertificateSignatureBytes(certDer)
        assertArrayEquals(sigBytes, extractedSig)

        val pem = Asn1DerBuilder.encodePem("CERTIFICATE", certDer)
        val (label, decodedDer) = Asn1DerBuilder.decodePem(pem)
        assertEquals("CERTIFICATE", label)
        assertArrayEquals(certDer, decodedDer)
    }

    @Test
    fun unwrapsPkcs8ToPkcs1PrivateKey() {
        val fakePkcs1 = byteArrayOf(0x30, 0x06, 0x02, 0x01, 0x00, 0x02, 0x01, 0x03)
        val pkcs8 = Asn1DerBuilder.wrapRsaPrivateKeyAsPkcs8(fakePkcs1)
        val unwrapped = Asn1DerBuilder.unwrapPkcs8ToPkcs1PrivateKey(pkcs8)
        assertArrayEquals(fakePkcs1, unwrapped)
    }

    @Test
    fun gameStreamIdentityLoadOrCreatePersistsAndReloads() {
        val dir = tempFolder.newFolder("identity")
        val first = GameStreamIdentity.loadOrCreate(dir)
        val second = GameStreamIdentity.loadOrCreate(dir)

        assertEquals(first.uniqueId, second.uniqueId)
        assertEquals(first.clientCertPem, second.clientCertPem)
        assertArrayEquals(first.clientCertSignature, second.clientCertSignature)

        val payload = "hello-sunshine".toByteArray()
        val sig = first.signData(payload, useSha256 = true)
        assertTrue(GameStreamIdentity.verifySignature(first.certificateDer, payload, sig, useSha256 = true))
    }
}
