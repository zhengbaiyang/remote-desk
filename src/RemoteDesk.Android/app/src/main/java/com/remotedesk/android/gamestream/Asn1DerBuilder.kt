package com.remotedesk.android.gamestream

import com.remotedesk.android.models.RemoteDeskException
import java.io.ByteArrayOutputStream
import java.text.SimpleDateFormat
import java.util.Base64
import java.util.Date
import java.util.Locale
import java.util.TimeZone

object Asn1DerBuilder {
    val OID_RSA_ENCRYPTION = byteArrayOf(0x2A, 0x86.toByte(), 0x48, 0x86.toByte(), 0xF7.toByte(), 0x0D, 0x01, 0x01, 0x01)
    val OID_SHA256_WITH_RSA_ENCRYPTION = byteArrayOf(0x2A, 0x86.toByte(), 0x48, 0x86.toByte(), 0xF7.toByte(), 0x0D, 0x01, 0x01, 0x0B)
    val OID_COMMON_NAME = byteArrayOf(0x55, 0x04, 0x03)

    data class DerElement(
        val tag: Int,
        val content: ByteArray,
        val nextOffset: Int,
    )

    fun encodeTlv(tag: Int, content: ByteArray): ByteArray {
        val lenBytes = encodeLength(content.size)
        val out = ByteArray(1 + lenBytes.size + content.size)
        out[0] = tag.toByte()
        System.arraycopy(lenBytes, 0, out, 1, lenBytes.size)
        System.arraycopy(content, 0, out, 1 + lenBytes.size, content.size)
        return out
    }

    fun encodeLength(length: Int): ByteArray {
        if (length < 0x80) {
            return byteArrayOf(length.toByte())
        }
        val bytes = ArrayList<Byte>(4)
        var value = length
        while (value > 0) {
            bytes.add(0, (value and 0xFF).toByte())
            value = value ushr 8
        }
        val out = ByteArray(1 + bytes.size)
        out[0] = (0x80 or bytes.size).toByte()
        for (i in bytes.indices) {
            out[1 + i] = bytes[i]
        }
        return out
    }

    fun encodeSequence(elements: List<ByteArray>): ByteArray {
        val body = ByteArrayOutputStream()
        for (el in elements) body.write(el)
        return encodeTlv(0x30, body.toByteArray())
    }

    fun encodeSet(elements: List<ByteArray>): ByteArray {
        val body = ByteArrayOutputStream()
        for (el in elements) body.write(el)
        return encodeTlv(0x31, body.toByteArray())
    }

    fun encodeExplicitContext(tagNumber: Int, content: ByteArray): ByteArray =
        encodeTlv(0xA0 or (tagNumber and 0x1F), content)

    fun encodeInteger(smallValue: Int): ByteArray {
        if (smallValue == 0) {
            return encodeTlv(0x02, byteArrayOf(0x00))
        }
        val bytes = ArrayList<Byte>(4)
        var v = smallValue
        while (v > 0) {
            bytes.add(0, (v and 0xFF).toByte())
            v = v ushr 8
        }
        if ((bytes[0].toInt() and 0xFF) >= 0x80) {
            bytes.add(0, 0x00)
        }
        return encodeTlv(0x02, bytes.toByteArray())
    }

    fun encodePositiveInteger(unsignedBytes: ByteArray): ByteArray {
        var start = 0
        while (start < unsignedBytes.size - 1 && unsignedBytes[start].toInt() == 0) {
            start++
        }
        val trimmed = if (start >= unsignedBytes.size) {
            byteArrayOf(0x01)
        } else {
            unsignedBytes.copyOfRange(start, unsignedBytes.size)
        }
        val content = if ((trimmed[0].toInt() and 0xFF) >= 0x80) {
            byteArrayOf(0x00) + trimmed
        } else {
            trimmed
        }
        return encodeTlv(0x02, content)
    }

    fun encodeOid(oidBytes: ByteArray): ByteArray = encodeTlv(0x06, oidBytes)

    fun encodeNull(): ByteArray = byteArrayOf(0x05, 0x00)

    fun encodeBitString(payload: ByteArray): ByteArray {
        val content = ByteArray(1 + payload.size)
        content[0] = 0x00
        System.arraycopy(payload, 0, content, 1, payload.size)
        return encodeTlv(0x03, content)
    }

    fun encodeOctetString(payload: ByteArray): ByteArray = encodeTlv(0x04, payload)

    fun encodeUtf8String(text: String): ByteArray = encodeTlv(0x0C, text.toByteArray(Charsets.UTF_8))

    fun encodeAsn1Time(date: Date): ByteArray {
        val utc = TimeZone.getTimeZone("UTC")
        val yearFmt = SimpleDateFormat("yyyy", Locale.US).apply { timeZone = utc }
        val year = yearFmt.format(date).toIntOrNull() ?: 2026
        return if (year in 1950..2049) {
            val fmt = SimpleDateFormat("yyMMddHHmmss'Z'", Locale.US).apply { timeZone = utc }
            encodeTlv(0x17, fmt.format(date).toByteArray(Charsets.US_ASCII))
        } else {
            val fmt = SimpleDateFormat("yyyyMMddHHmmss'Z'", Locale.US).apply { timeZone = utc }
            encodeTlv(0x18, fmt.format(date).toByteArray(Charsets.US_ASCII))
        }
    }

    fun encodeCommonNameRdn(commonName: String): ByteArray {
        val attrTypeAndValue = encodeSequence(
            listOf(
                encodeOid(OID_COMMON_NAME),
                encodeUtf8String(commonName),
            ),
        )
        val rdn = encodeSet(listOf(attrTypeAndValue))
        return encodeSequence(listOf(rdn))
    }

    fun encodeAlgorithmIdentifier(oid: ByteArray): ByteArray =
        encodeSequence(listOf(encodeOid(oid), encodeNull()))

    fun wrapRsaPublicKeyAsSpki(pkcs1PublicKeyDer: ByteArray): ByteArray =
        encodeSequence(
            listOf(
                encodeAlgorithmIdentifier(OID_RSA_ENCRYPTION),
                encodeBitString(pkcs1PublicKeyDer),
            ),
        )

    fun wrapRsaPrivateKeyAsPkcs8(pkcs1PrivateKeyDer: ByteArray): ByteArray =
        encodeSequence(
            listOf(
                encodeInteger(0),
                encodeAlgorithmIdentifier(OID_RSA_ENCRYPTION),
                encodeOctetString(pkcs1PrivateKeyDer),
            ),
        )

    fun buildTbsCertificate(
        serialNumber: ByteArray,
        commonName: String,
        notBefore: Date,
        notAfter: Date,
        pkcs1PublicKeyDer: ByteArray,
    ): ByteArray = buildTbsCertificateFromSpki(
        serialNumber = serialNumber,
        commonName = commonName,
        notBefore = notBefore,
        notAfter = notAfter,
        spkiDer = wrapRsaPublicKeyAsSpki(pkcs1PublicKeyDer),
    )

    fun buildTbsCertificateFromSpki(
        serialNumber: ByteArray,
        commonName: String,
        notBefore: Date,
        notAfter: Date,
        spkiDer: ByteArray,
    ): ByteArray {
        val version = encodeExplicitContext(0, encodeInteger(2))
        val serial = encodePositiveInteger(serialNumber)
        val sigAlg = encodeAlgorithmIdentifier(OID_SHA256_WITH_RSA_ENCRYPTION)
        val name = encodeCommonNameRdn(commonName)
        val validity = encodeSequence(listOf(encodeAsn1Time(notBefore), encodeAsn1Time(notAfter)))

        return encodeSequence(
            listOf(
                version,
                serial,
                sigAlg,
                name,
                validity,
                name,
                spkiDer,
            ),
        )
    }

    fun buildSignedCertificate(tbsDer: ByteArray, signatureBytes: ByteArray): ByteArray =
        encodeSequence(
            listOf(
                tbsDer,
                encodeAlgorithmIdentifier(OID_SHA256_WITH_RSA_ENCRYPTION),
                encodeBitString(signatureBytes),
            ),
        )

    fun readElement(data: ByteArray, offset: Int): DerElement {
        if (offset >= data.size) {
            throw RemoteDeskException.InvalidData("ASN.1 DER 越界。")
        }
        val tag = data[offset].toInt() and 0xFF
        var idx = offset + 1
        if (idx >= data.size) {
            throw RemoteDeskException.InvalidData("ASN.1 DER 缺少长度字节。")
        }

        val firstLen = data[idx].toInt() and 0xFF
        idx++
        val length: Int
        if (firstLen < 0x80) {
            length = firstLen
        } else {
            val count = firstLen and 0x7F
            if (count <= 0 || count > 4 || idx + count > data.size) {
                throw RemoteDeskException.InvalidData("ASN.1 DER 长度字段无效。")
            }
            var acc = 0
            for (i in 0 until count) {
                acc = (acc shl 8) or (data[idx].toInt() and 0xFF)
                idx++
            }
            length = acc
        }

        if (length < 0 || idx + length > data.size) {
            throw RemoteDeskException.InvalidData("ASN.1 DER 内容截断。")
        }
        return DerElement(
            tag = tag,
            content = data.copyOfRange(idx, idx + length),
            nextOffset = idx + length,
        )
    }

    fun extractCertificateSignatureBytes(certificateDer: ByteArray): ByteArray {
        val outer = readElement(certificateDer, 0)
        if (outer.tag != 0x30) {
            throw RemoteDeskException.InvalidData("X.509 证书根节点不是 SEQUENCE。")
        }
        val tbs = readElement(outer.content, 0)
        val sigAlg = readElement(outer.content, tbs.nextOffset)
        val sigBitString = readElement(outer.content, sigAlg.nextOffset)
        if (sigBitString.tag != 0x03 || sigBitString.content.size < 2) {
            throw RemoteDeskException.InvalidData("X.509 证书签名字段不是有效的 BIT STRING。")
        }
        return sigBitString.content.copyOfRange(1, sigBitString.content.size)
    }

    fun unwrapPkcs8ToPkcs1PrivateKey(pkcs8Der: ByteArray): ByteArray {
        val outer = readElement(pkcs8Der, 0)
        if (outer.tag != 0x30) {
            throw RemoteDeskException.InvalidData("PKCS#8 私钥不是 SEQUENCE。")
        }
        val version = readElement(outer.content, 0)
        val algId = readElement(outer.content, version.nextOffset)
        val keyOctet = readElement(outer.content, algId.nextOffset)
        if (keyOctet.tag != 0x04) {
            throw RemoteDeskException.InvalidData("PKCS#8 私钥缺少 OCTET STRING。")
        }
        return keyOctet.content
    }

    fun encodePem(label: String, der: ByteArray): String {
        val rawB64 = Base64.getEncoder().encodeToString(der)
        val wrapped = rawB64.chunked(64).joinToString("\n")
        return "-----BEGIN $label-----\n$wrapped\n-----END $label-----\n"
    }

    fun decodePem(pem: String): Pair<String, ByteArray> {
        val normalized = pem.replace("\r\n", "\n").replace("\r", "\n")
        var label = ""
        val b64 = StringBuilder()
        var inside = false
        for (rawLine in normalized.split('\n')) {
            val line = rawLine.trim()
            if (line.startsWith("-----BEGIN ") && line.endsWith("-----")) {
                label = line.removePrefix("-----BEGIN ").removeSuffix("-----")
                inside = true
                continue
            }
            if (line.startsWith("-----END ") && line.endsWith("-----")) {
                break
            }
            if (inside && line.isNotEmpty()) {
                b64.append(line)
            }
        }
        if (b64.isEmpty()) {
            throw RemoteDeskException.InvalidData("无效的 PEM 数据。")
        }
        val der = try {
            Base64.getDecoder().decode(b64.toString())
        } catch (e: Exception) {
            throw RemoteDeskException.InvalidData("无效的 PEM Base64 数据。")
        }
        return label to der
    }
}
