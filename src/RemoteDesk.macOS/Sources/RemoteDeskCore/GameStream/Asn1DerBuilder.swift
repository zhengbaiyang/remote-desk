import Foundation

/// Minimal RFC 5280 / PKCS#8 ASN.1 DER encoder and parser with zero external dependencies.
public enum Asn1DerBuilder {
    // Common OIDs (DER encoded value bytes)
    public static let oidRsaEncryption: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01] // 1.2.840.113549.1.1.1
    public static let oidSha256WithRsaEncryption: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B] // 1.2.840.113549.1.1.11
    public static let oidCommonName: [UInt8] = [0x55, 0x04, 0x03] // 2.5.4.3

    public static func encodeTLV(tag: UInt8, content: Data) -> Data {
        var out = Data()
        out.append(tag)
        out.append(encodeLength(content.count))
        out.append(content)
        return out
    }

    public static func encodeLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var bytes: [UInt8] = []
        var value = length
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        var out = Data([UInt8(0x80 | bytes.count)])
        out.append(contentsOf: bytes)
        return out
    }

    public static func encodeSequence(_ elements: [Data]) -> Data {
        var body = Data()
        for el in elements { body.append(el) }
        return encodeTLV(tag: 0x30, content: body)
    }

    public static func encodeSet(_ elements: [Data]) -> Data {
        var body = Data()
        for el in elements { body.append(el) }
        return encodeTLV(tag: 0x31, content: body)
    }

    public static func encodeExplicitContext(tagNumber: UInt8, content: Data) -> Data {
        encodeTLV(tag: 0xA0 | (tagNumber & 0x1F), content: content)
    }

    public static func encodeInteger(smallValue: Int) -> Data {
        if smallValue == 0 {
            return encodeTLV(tag: 0x02, content: Data([0x00]))
        }
        var bytes: [UInt8] = []
        var v = smallValue
        while v > 0 {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        }
        if let first = bytes.first, first >= 0x80 {
            bytes.insert(0x00, at: 0)
        }
        return encodeTLV(tag: 0x02, content: Data(bytes))
    }

    public static func encodePositiveInteger(unsignedBytes: Data) -> Data {
        var trimmed = [UInt8](unsignedBytes)
        while trimmed.count > 1 && trimmed[0] == 0x00 {
            trimmed.removeFirst()
        }
        if trimmed.isEmpty {
            trimmed = [0x01]
        }
        if trimmed[0] >= 0x80 {
            trimmed.insert(0x00, at: 0)
        }
        return encodeTLV(tag: 0x02, content: Data(trimmed))
    }

    public static func encodeOID(_ oidBytes: [UInt8]) -> Data {
        encodeTLV(tag: 0x06, content: Data(oidBytes))
    }

    public static func encodeNull() -> Data {
        Data([0x05, 0x00])
    }

    public static func encodeBitString(_ payload: Data) -> Data {
        var content = Data([0x00]) // 0 unused bits
        content.append(payload)
        return encodeTLV(tag: 0x03, content: content)
    }

    public static func encodeOctetString(_ payload: Data) -> Data {
        encodeTLV(tag: 0x04, content: payload)
    }

    public static func encodeUTF8String(_ text: String) -> Data {
        encodeTLV(tag: 0x0C, content: Data(text.utf8))
    }

    public static func encodeAsn1Time(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0

        if year >= 1950 && year <= 2049 {
            let yy = year % 100
            let s = String(format: "%02d%02d%02d%02d%02d%02dZ", yy, month, day, hour, minute, second)
            return encodeTLV(tag: 0x17, content: Data(s.utf8)) // UTCTime
        } else {
            let s = String(format: "%04d%02d%02d%02d%02d%02dZ", year, month, day, hour, minute, second)
            return encodeTLV(tag: 0x18, content: Data(s.utf8)) // GeneralizedTime
        }
    }

    public static func encodeCommonNameRDN(_ commonName: String) -> Data {
        let attrTypeAndValue = encodeSequence([
            encodeOID(oidCommonName),
            encodeUTF8String(commonName),
        ])
        let rdn = encodeSet([attrTypeAndValue])
        return encodeSequence([rdn])
    }

    public static func encodeAlgorithmIdentifier(oid: [UInt8]) -> Data {
        encodeSequence([encodeOID(oid), encodeNull()])
    }

    public static func wrapRsaPublicKeyAsSpki(pkcs1PublicKeyDer: Data) -> Data {
        encodeSequence([
            encodeAlgorithmIdentifier(oid: oidRsaEncryption),
            encodeBitString(pkcs1PublicKeyDer),
        ])
    }

    public static func wrapRsaPrivateKeyAsPkcs8(pkcs1PrivateKeyDer: Data) -> Data {
        encodeSequence([
            encodeInteger(smallValue: 0),
            encodeAlgorithmIdentifier(oid: oidRsaEncryption),
            encodeOctetString(pkcs1PrivateKeyDer),
        ])
    }

    public static func buildTbsCertificate(
        serialNumber: Data,
        commonName: String,
        notBefore: Date,
        notAfter: Date,
        pkcs1PublicKeyDer: Data
    ) -> Data {
        let version = encodeExplicitContext(tagNumber: 0, content: encodeInteger(smallValue: 2)) // v3
        let serial = encodePositiveInteger(unsignedBytes: serialNumber)
        let sigAlg = encodeAlgorithmIdentifier(oid: oidSha256WithRsaEncryption)
        let name = encodeCommonNameRDN(commonName)
        let validity = encodeSequence([encodeAsn1Time(notBefore), encodeAsn1Time(notAfter)])
        let spki = wrapRsaPublicKeyAsSpki(pkcs1PublicKeyDer: pkcs1PublicKeyDer)

        return encodeSequence([
            version,
            serial,
            sigAlg,
            name,
            validity,
            name,
            spki,
        ])
    }

    public static func buildSignedCertificate(tbsDer: Data, signatureBytes: Data) -> Data {
        encodeSequence([
            tbsDer,
            encodeAlgorithmIdentifier(oid: oidSha256WithRsaEncryption),
            encodeBitString(signatureBytes),
        ])
    }

    // MARK: - Minimal DER Parser

    public struct DerElement {
        public let tag: UInt8
        public let content: Data
        public let nextOffset: Int
    }

    public static func readElement(in data: Data, at offset: Int) throws -> DerElement {
        guard offset < data.count else {
            throw RemoteDeskError.invalidData("ASN.1 DER 越界。")
        }
        let bytes = [UInt8](data)
        let tag = bytes[offset]
        var idx = offset + 1
        guard idx < bytes.count else {
            throw RemoteDeskError.invalidData("ASN.1 DER 缺少长度字节。")
        }

        let firstLen = bytes[idx]
        idx += 1

        let length: Int
        if firstLen < 0x80 {
            length = Int(firstLen)
        } else {
            let count = Int(firstLen & 0x7F)
            guard count > 0 && count <= 4 && idx + count <= bytes.count else {
                throw RemoteDeskError.invalidData("ASN.1 DER 长度字段无效。")
            }
            var acc = 0
            for _ in 0..<count {
                acc = (acc << 8) | Int(bytes[idx])
                idx += 1
            }
            length = acc
        }

        guard idx + length <= bytes.count else {
            throw RemoteDeskError.invalidData("ASN.1 DER 内容截断。")
        }
        let content = Data(bytes[idx..<(idx + length)])
        return DerElement(tag: tag, content: content, nextOffset: idx + length)
    }

    /// Extracts the raw signature bytes from an X.509 DER certificate (stripping the BIT STRING unused-bits byte).
    public static func extractCertificateSignatureBytes(certificateDer: Data) throws -> Data {
        let outer = try readElement(in: certificateDer, at: 0)
        guard outer.tag == 0x30 else {
            throw RemoteDeskError.invalidData("X.509 证书根节点不是 SEQUENCE。")
        }
        let tbs = try readElement(in: outer.content, at: 0)
        let sigAlg = try readElement(in: outer.content, at: tbs.nextOffset)
        let sigBitString = try readElement(in: outer.content, at: sigAlg.nextOffset)
        guard sigBitString.tag == 0x03, sigBitString.content.count >= 2 else {
            throw RemoteDeskError.invalidData("X.509 证书签名字段不是有效的 BIT STRING。")
        }
        return sigBitString.content.dropFirst(1)
    }

    /// Unwraps PKCS#8 PrivateKeyInfo DER to extract the inner PKCS#1 RSAPrivateKey DER.
    public static func unwrapPkcs8ToPkcs1PrivateKey(pkcs8Der: Data) throws -> Data {
        let outer = try readElement(in: pkcs8Der, at: 0)
        guard outer.tag == 0x30 else {
            throw RemoteDeskError.invalidData("PKCS#8 私钥不是 SEQUENCE。")
        }
        let version = try readElement(in: outer.content, at: 0)
        let algId = try readElement(in: outer.content, at: version.nextOffset)
        let keyOctet = try readElement(in: outer.content, at: algId.nextOffset)
        guard keyOctet.tag == 0x04 else {
            throw RemoteDeskError.invalidData("PKCS#8 私钥缺少 OCTET STRING。")
        }
        return keyOctet.content
    }

    // MARK: - PEM Helpers

    public static func encodePem(label: String, der: Data) -> String {
        let b64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN \(label)-----\n\(b64)\n-----END \(label)-----\n"
    }

    public static func decodePem(_ pem: String) throws -> (label: String, der: Data) {
        let lines = pem
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var label = ""
        var b64 = ""
        var inside = false

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("-----BEGIN ") && line.hasSuffix("-----") {
                label = String(line.dropFirst("-----BEGIN ".count).dropLast("-----".count))
                inside = true
                continue
            }
            if line.hasPrefix("-----END ") && line.hasSuffix("-----") {
                inside = false
                break
            }
            if inside && !line.isEmpty {
                b64.append(line)
            }
        }

        guard !b64.isEmpty, let der = Data(base64Encoded: b64) else {
            throw RemoteDeskError.invalidData("无效的 PEM 数据。")
        }
        return (label, der)
    }
}
