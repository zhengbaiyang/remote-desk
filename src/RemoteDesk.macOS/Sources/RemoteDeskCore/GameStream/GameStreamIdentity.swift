import Foundation
import CryptoKit
import CommonCrypto
import Security
import Darwin

public final class GameStreamIdentity: @unchecked Sendable {
    public let uniqueId: String
    public let certificateDer: Data
    public let certificate: SecCertificate
    public let privateKey: SecKey
    public let clientCertPem: String
    public let clientCertSignature: Data

    public var clientCertPemHex: String {
        CryptoHexHelpers.toLowerHex(Data(clientCertPem.utf8))
    }

    private let identityLock = NSLock()
    private var cachedSecIdentity: SecIdentity?
    private var ephemeralKeychainPath: String?

    deinit {
        if let path = ephemeralKeychainPath {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    public init(
        uniqueId: String,
        certificateDer: Data,
        certificate: SecCertificate,
        privateKey: SecKey,
        clientCertPem: String
    ) throws {
        self.uniqueId = uniqueId
        self.certificateDer = certificateDer
        self.certificate = certificate
        self.privateKey = privateKey
        self.clientCertPem = Self.normalizePemLineEndings(clientCertPem)
        self.clientCertSignature = try Asn1DerBuilder.extractCertificateSignatureBytes(certificateDer: certificateDer)
    }

    public static func getDefaultDirectoryURL() -> URL {
        AgentIpcConstants.getUserApplicationSupportDirectory()
            .appendingPathComponent("stream-identity", isDirectory: true)
    }

    public static func loadOrCreate(directory: URL? = nil) throws -> GameStreamIdentity {
        let dir = directory ?? getDefaultDirectoryURL()
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let certURL = dir.appendingPathComponent("client.crt")
        let keyURL = dir.appendingPathComponent("client.key")
        let uidURL = dir.appendingPathComponent("uniqueid.txt")

        if fm.fileExists(atPath: certURL.path) &&
           fm.fileExists(atPath: keyURL.path) &&
           fm.fileExists(atPath: uidURL.path) {
            if let uid = try? String(contentsOf: uidURL, encoding: .ascii).trimmingCharacters(in: .whitespacesAndNewlines),
               let certPem = try? String(contentsOf: certURL, encoding: .ascii),
               let keyPem = try? String(contentsOf: keyURL, encoding: .ascii),
               isValidHexUid(uid), !certPem.isEmpty, !keyPem.isEmpty,
               let loaded = try? buildIdentity(uniqueId: uid, certPem: certPem, keyPem: keyPem) {
                return loaded
            }
        }

        let newUid = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(8))
        let (privateKey, publicKey) = try generateRsa2048KeyPair()

        var exportError: Unmanaged<CFError>?
        guard let pubKeyDer = SecKeyCopyExternalRepresentation(publicKey, &exportError) as Data? else {
            throw RemoteDeskError.cryptoError("无法导出 RSA 公钥。")
        }
        guard let privKeyPkcs1Der = SecKeyCopyExternalRepresentation(privateKey, &exportError) as Data? else {
            throw RemoteDeskError.cryptoError("无法导出 RSA 私钥。")
        }

        let now = Date()
        let notBefore = now.addingTimeInterval(-86_400)
        let notAfter = now.addingTimeInterval(20 * 365.25 * 86_400)
        let serial = CryptoHexHelpers.randomBytes(8)

        let tbsDer = Asn1DerBuilder.buildTbsCertificate(
            serialNumber: serial,
            commonName: "NVIDIA GameStream Client",
            notBefore: notBefore,
            notAfter: notAfter,
            pkcs1PublicKeyDer: pubKeyDer
        )

        var signError: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(
            privateKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            tbsDer as CFData,
            &signError
        ) as Data? else {
            throw RemoteDeskError.cryptoError("无法自签名 GameStream 客户端证书。")
        }

        let certDer = Asn1DerBuilder.buildSignedCertificate(tbsDer: tbsDer, signatureBytes: sig)
        let certPem = Asn1DerBuilder.encodePem(label: "CERTIFICATE", der: certDer)
        let pkcs8Der = Asn1DerBuilder.wrapRsaPrivateKeyAsPkcs8(pkcs1PrivateKeyDer: privKeyPkcs1Der)
        let keyPem = Asn1DerBuilder.encodePem(label: "PRIVATE KEY", der: pkcs8Der)

        try Data(newUid.utf8).write(to: uidURL, options: .atomic)
        try Data(certPem.utf8).write(to: certURL, options: .atomic)
        try Data(keyPem.utf8).write(to: keyURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)

        return try buildIdentity(uniqueId: newUid, certPem: certPem, keyPem: keyPem)
    }

    public func signData(_ data: Data, useSha256: Bool) throws -> Data {
        let alg: SecKeyAlgorithm = useSha256 ? .rsaSignatureMessagePKCS1v15SHA256 : .rsaSignatureMessagePKCS1v15SHA1
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(privateKey, alg, data as CFData, &error) as Data? else {
            let desc = error?.takeRetainedValue().localizedDescription ?? "unknown"
            throw RemoteDeskError.cryptoError("RSA 签名失败：\(desc)")
        }
        return sig
    }

    public static func verifySignature(
        certificateDer: Data,
        data: Data,
        signature: Data,
        useSha256: Bool
    ) throws -> Bool {
        guard let cert = SecCertificateCreateWithData(nil, certificateDer as CFData),
              let pubKey = SecCertificateCopyKey(cert) else {
            throw RemoteDeskError.invalidData("目标主机证书不包含有效的 RSA 公钥。")
        }
        let alg: SecKeyAlgorithm = useSha256 ? .rsaSignatureMessagePKCS1v15SHA256 : .rsaSignatureMessagePKCS1v15SHA1
        var error: Unmanaged<CFError>?
        return SecKeyVerifySignature(pubKey, alg, data as CFData, signature as CFData, &error)
    }

    /// Lazily resolves a `SecIdentity` for TLS client authentication (mTLS with Sunshine 47984)
    /// using a process-private ephemeral temporary keychain file (`0600`) that is NEVER added to
    /// the user's login Keychain — preventing any persistent login Keychain entries or ACL dialogs.
    public func resolveSecIdentity() -> SecIdentity? {
        identityLock.lock()
        defer { identityLock.unlock() }
        if let cached = cachedSecIdentity {
            return cached
        }

        #if os(macOS)
        // Load SecKeychainCreate dynamically to create an isolated temp keychain without touching
        // the user's login keychain or triggering deprecation warnings.
        typealias FnSecKeychainCreate = @convention(c) (
            UnsafePointer<CChar>,
            UInt32,
            UnsafeRawPointer?,
            DarwinBoolean,
            UnsafeMutableRawPointer?,
            UnsafeMutablePointer<Unmanaged<SecKeychain>?>
        ) -> OSStatus

        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecKeychainCreate") else {
            return nil
        }
        let createKeychain = unsafeBitCast(sym, to: FnSecKeychainCreate.self)

        let tempPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("rd-gs-\(uniqueId)-\(UUID().uuidString.prefix(8)).keychain-db")
            .path
        let password = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(16))

        var unmanagedKc: Unmanaged<SecKeychain>?
        let createStatus: OSStatus = tempPath.withCString { pathPtr in
            password.withCString { pwPtr in
                createKeychain(pathPtr, UInt32(password.utf8.count), pwPtr, DarwinBoolean(false), nil, &unmanagedKc)
            }
        }
        guard createStatus == errSecSuccess, let keychainRef = unmanagedKc?.takeRetainedValue() else {
            try? FileManager.default.removeItem(atPath: tempPath)
            return nil
        }
        _ = chmod(tempPath, 0o600)
        ephemeralKeychainPath = tempPath

        // Import key and certificate exclusively into the process-private ephemeral keychain.
        var keyErr: Unmanaged<CFError>?
        guard let keyDer = SecKeyCopyExternalRepresentation(privateKey, &keyErr) as Data? else {
            return nil
        }
        let keyPem = Asn1DerBuilder.encodePem(label: "RSA PRIVATE KEY", der: keyDer)

        var importFormat = SecExternalFormat.formatPEMSequence
        var importItemType = SecExternalItemType.itemTypePrivateKey
        var keyParams = SecItemImportExportKeyParameters()
        var importedKeyItems: CFArray?
        let keyImportStatus = SecItemImport(
            Data(keyPem.utf8) as CFData,
            nil,
            &importFormat,
            &importItemType,
            [],
            &keyParams,
            keychainRef,
            &importedKeyItems
        )
        guard keyImportStatus == errSecSuccess else {
            return nil
        }

        var certFormat = SecExternalFormat.formatPEMSequence
        var certItemType = SecExternalItemType.itemTypeCertificate
        var certParams = SecItemImportExportKeyParameters()
        var importedCertItems: CFArray?
        let certImportStatus = SecItemImport(
            Data(clientCertPem.utf8) as CFData,
            nil,
            &certFormat,
            &certItemType,
            [],
            &certParams,
            keychainRef,
            &importedCertItems
        )
        guard certImportStatus == errSecSuccess else {
            return nil
        }

        let importedCert = (importedCertItems as? [Any])?.first.flatMap { $0 as CFTypeRef }
        let certRef = (importedCert != nil && CFGetTypeID(importedCert!) == SecCertificateGetTypeID())
            ? (importedCert as! SecCertificate)
            : certificate

        var identity: SecIdentity?
        let idStatus = SecIdentityCreateWithCertificate(keychainRef, certRef, &identity)
        if idStatus == errSecSuccess, let identity {
            cachedSecIdentity = identity
            return identity
        }
        return nil
        #else
        // On iOS, SecKeychain/SecItemImport do not exist. Prefer in-memory SecPKCS12Import
        // (works even on unsigned TrollStore IPAs without keychain-access-groups entitlements),
        // with app-sandboxed Keychain SecItemAdd as fallback.
        if let p12Identity = resolveSecIdentityViaPkcs12() {
            cachedSecIdentity = p12Identity
            return p12Identity
        }
        if let kcIdentity = resolveSecIdentityViaAppKeychain() {
            cachedSecIdentity = kcIdentity
            return kcIdentity
        }
        return nil
        #endif
    }

    #if !os(macOS)
    private func resolveSecIdentityViaPkcs12() -> SecIdentity? {
        var keyErr: Unmanaged<CFError>?
        guard let pkcs1KeyDer = SecKeyCopyExternalRepresentation(privateKey, &keyErr) as Data? else {
            return nil
        }
        let password = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(12))
        guard let p12Data = try? Self.buildPkcs12Archive(
            certificateDer: certificateDer,
            pkcs1PrivateKeyDer: pkcs1KeyDer,
            password: password
        ) else {
            return nil
        }

        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var items: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess,
              let entries = items as? [[String: Any]] else {
            return nil
        }
        for entry in entries {
            if let rawId = entry[kSecImportItemIdentity as String] {
                let cfVal = rawId as CFTypeRef
                if CFGetTypeID(cfVal) == SecIdentityGetTypeID() {
                    return (cfVal as! SecIdentity)
                }
            }
        }
        return nil
    }

    private func resolveSecIdentityViaAppKeychain() -> SecIdentity? {
        if let existing = findMatchingAppKeychainIdentity() {
            return existing
        }

        let tag = Data("com.remotedesk.gamestream.\(uniqueId)".utf8)
        let keyQuery: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: privateKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let keyStatus = SecItemAdd(keyQuery as CFDictionary, nil)
        guard keyStatus == errSecSuccess || keyStatus == errSecDuplicateItem else {
            return nil
        }

        let certQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: "RemoteDesk-GameStream-\(uniqueId)",
        ]
        let certStatus = SecItemAdd(certQuery as CFDictionary, nil)
        guard certStatus == errSecSuccess || certStatus == errSecDuplicateItem else {
            return nil
        }

        return findMatchingAppKeychainIdentity()
    }

    private func findMatchingAppKeychainIdentity() -> SecIdentity? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [Any] else {
            return nil
        }
        for item in items {
            let cfVal = item as CFTypeRef
            guard CFGetTypeID(cfVal) == SecIdentityGetTypeID() else { continue }
            let identity = cfVal as! SecIdentity
            var cert: SecCertificate?
            if SecIdentityCopyCertificate(identity, &cert) == errSecSuccess,
               let cert,
               (SecCertificateCopyData(cert) as Data) == certificateDer {
                return identity
            }
        }
        return nil
    }
    #endif

    /// Builds an RFC 7292 PKCS#12 archive containing the X.509 certificate and 3DES-CBC shrouded PKCS#8 private key.
    internal static func buildPkcs12Archive(
        certificateDer: Data,
        pkcs1PrivateKeyDer: Data,
        password: String
    ) throws -> Data {
        let oidData: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01]
        let oidShroudedKeyBag: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x02]
        let oidCertBag: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x03]
        let oidX509Cert: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x16, 0x01]
        let oidLocalKeyId: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x15]
        let oidPbeSha1And3Des: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x01, 0x03]
        let oidSha1: [UInt8] = [0x2B, 0x0E, 0x03, 0x02, 0x1A]

        let iterations = 1
        let localKeyId = CryptoHexHelpers.randomBytes(4)
        let localKeyAttr = Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeOID(oidLocalKeyId),
            Asn1DerBuilder.encodeSet([Asn1DerBuilder.encodeOctetString(localKeyId)]),
        ])
        let bagAttrs = Asn1DerBuilder.encodeSet([localKeyAttr])

        let pkcs8 = Asn1DerBuilder.wrapRsaPrivateKeyAsPkcs8(pkcs1PrivateKeyDer: pkcs1PrivateKeyDer)
        let encSalt = CryptoHexHelpers.randomBytes(8)
        let encKey = pkcs12Kdf(password: password, salt: encSalt, iterations: iterations, idByte: 1, outputBytes: 24)
        let encIv = pkcs12Kdf(password: password, salt: encSalt, iterations: iterations, idByte: 2, outputBytes: 8)
        let encryptedKey = try tripleDesCbcEncrypt(key24: encKey, iv8: encIv, plaintext: pkcs8)

        let pbeAlgId = Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeOID(oidPbeSha1And3Des),
            Asn1DerBuilder.encodeSequence([
                Asn1DerBuilder.encodeOctetString(encSalt),
                Asn1DerBuilder.encodeInteger(smallValue: iterations),
            ]),
        ])
        let encryptedPrivateKeyInfo = Asn1DerBuilder.encodeSequence([
            pbeAlgId,
            Asn1DerBuilder.encodeOctetString(encryptedKey),
        ])
        let shroudedKeyBag = Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeOID(oidShroudedKeyBag),
            Asn1DerBuilder.encodeExplicitContext(tagNumber: 0, content: encryptedPrivateKeyInfo),
            bagAttrs,
        ])

        let certBagValue = Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeOID(oidX509Cert),
            Asn1DerBuilder.encodeExplicitContext(tagNumber: 0, content: Asn1DerBuilder.encodeOctetString(certificateDer)),
        ])
        let certBag = Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeOID(oidCertBag),
            Asn1DerBuilder.encodeExplicitContext(tagNumber: 0, content: certBagValue),
            bagAttrs,
        ])

        let certSafeContentInfo = Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeOID(oidData),
            Asn1DerBuilder.encodeExplicitContext(tagNumber: 0, content: Asn1DerBuilder.encodeOctetString(Asn1DerBuilder.encodeSequence([certBag]))),
        ])
        let keySafeContentInfo = Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeOID(oidData),
            Asn1DerBuilder.encodeExplicitContext(tagNumber: 0, content: Asn1DerBuilder.encodeOctetString(Asn1DerBuilder.encodeSequence([shroudedKeyBag]))),
        ])

        let authenticatedSafe = Asn1DerBuilder.encodeSequence([certSafeContentInfo, keySafeContentInfo])
        let authSafeContentInfo = Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeOID(oidData),
            Asn1DerBuilder.encodeExplicitContext(tagNumber: 0, content: Asn1DerBuilder.encodeOctetString(authenticatedSafe)),
        ])

        let macSalt = CryptoHexHelpers.randomBytes(8)
        let macKey = pkcs12Kdf(password: password, salt: macSalt, iterations: iterations, idByte: 3, outputBytes: 20)
        var macDigest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        macKey.withUnsafeBytes { keyPtr in
            authenticatedSafe.withUnsafeBytes { dataPtr in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA1),
                    keyPtr.baseAddress,
                    macKey.count,
                    dataPtr.baseAddress,
                    authenticatedSafe.count,
                    &macDigest
                )
            }
        }
        let digestInfo = Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeAlgorithmIdentifier(oid: oidSha1),
            Asn1DerBuilder.encodeOctetString(Data(macDigest)),
        ])
        let macData = Asn1DerBuilder.encodeSequence([
            digestInfo,
            Asn1DerBuilder.encodeOctetString(macSalt),
            Asn1DerBuilder.encodeInteger(smallValue: iterations),
        ])

        return Asn1DerBuilder.encodeSequence([
            Asn1DerBuilder.encodeInteger(smallValue: 3),
            authSafeContentInfo,
            macData,
        ])
    }

    private static func pkcs12Kdf(password: String, salt: Data, iterations: Int, idByte: UInt8, outputBytes: Int) -> Data {
        let v = 64
        var pwBytes = [UInt8]()
        pwBytes.reserveCapacity((password.utf16.count + 1) * 2)
        for unit in password.utf16 {
            pwBytes.append(UInt8(unit >> 8))
            pwBytes.append(UInt8(unit & 0xFF))
        }
        pwBytes.append(0)
        pwBytes.append(0)

        func padToBlock(_ src: [UInt8]) -> [UInt8] {
            guard !src.isEmpty else { return [] }
            let blocks = (src.count + v - 1) / v
            let total = blocks * v
            var out = [UInt8]()
            out.reserveCapacity(total)
            for i in 0..<total {
                out.append(src[i % src.count])
            }
            return out
        }

        let d = [UInt8](repeating: idByte, count: v)
        var iBuf = padToBlock([UInt8](salt)) + padToBlock(pwBytes)
        var result = Data()
        result.reserveCapacity(outputBytes)

        while result.count < outputBytes {
            var a = Data(d)
            a.append(contentsOf: iBuf)
            for _ in 0..<max(1, iterations) {
                a = Data(Insecure.SHA1.hash(data: a))
            }
            result.append(a)
            if result.count >= outputBytes { break }

            let aBytes = [UInt8](a)
            var b = [UInt8](repeating: 0, count: v)
            for idx in 0..<v {
                b[idx] = aBytes[idx % aBytes.count]
            }
            // Add (B + 1) mod 2^(8*v) to each v-byte block of iBuf
            var blockIdx = 0
            while blockIdx < iBuf.count {
                var carry: UInt16 = 1
                var k = v - 1
                while true {
                    let sum = UInt16(iBuf[blockIdx + k]) + UInt16(b[k]) + carry
                    iBuf[blockIdx + k] = UInt8(sum & 0xFF)
                    carry = sum >> 8
                    if k == 0 { break }
                    k -= 1
                }
                blockIdx += v
            }
        }

        return Data(result.prefix(outputBytes))
    }

    private static func tripleDesCbcEncrypt(key24: Data, iv8: Data, plaintext: Data) throws -> Data {
        let outCap = plaintext.count + kCCBlockSize3DES
        var out = Data(count: outCap)
        var outMoved = 0
        let status: CCCryptorStatus = out.withUnsafeMutableBytes { outPtr in
            plaintext.withUnsafeBytes { inPtr in
                key24.withUnsafeBytes { keyPtr in
                    iv8.withUnsafeBytes { ivPtr in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithm3DES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress,
                            key24.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress,
                            plaintext.count,
                            outPtr.baseAddress,
                            outCap,
                            &outMoved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw RemoteDeskError.cryptoError("PKCS#12 3DES 加密失败（状态码 \(status)）。")
        }
        out.count = outMoved
        return out
    }

    public static func extractCertificateSignatureBytes(from certPem: String) throws -> (der: Data, signature: Data) {
        let (_, der) = try Asn1DerBuilder.decodePem(certPem)
        let sig = try Asn1DerBuilder.extractCertificateSignatureBytes(certificateDer: der)
        return (der, sig)
    }

    // MARK: - Private

    private static func buildIdentity(uniqueId: String, certPem: String, keyPem: String) throws -> GameStreamIdentity {
        let (_, certDer) = try Asn1DerBuilder.decodePem(certPem)
        guard let secCert = SecCertificateCreateWithData(nil, certDer as CFData) else {
            throw RemoteDeskError.invalidData("无法解析 GameStream X.509 证书。")
        }

        let (keyLabel, rawKeyDer) = try Asn1DerBuilder.decodePem(keyPem)
        let pkcs1Der: Data
        if keyLabel == "RSA PRIVATE KEY" {
            pkcs1Der = rawKeyDer
        } else {
            pkcs1Der = try Asn1DerBuilder.unwrapPkcs8ToPkcs1PrivateKey(pkcs8Der: rawKeyDer)
        }

        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        var err: Unmanaged<CFError>?
        guard let privKey = SecKeyCreateWithData(pkcs1Der as CFData, attrs as CFDictionary, &err) else {
            let desc = err?.takeRetainedValue().localizedDescription ?? "unknown"
            throw RemoteDeskError.cryptoError("无法导入 RSA 私钥：\(desc)")
        }

        return try GameStreamIdentity(
            uniqueId: uniqueId,
            certificateDer: certDer,
            certificate: secCert,
            privateKey: privKey,
            clientCertPem: certPem
        )
    }

    private static func generateRsa2048KeyPair() throws -> (privateKey: SecKey, publicKey: SecKey) {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecAttrIsPermanent as String: false,
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attrs as CFDictionary, &error),
              let publicKey = SecKeyCopyPublicKey(privateKey) else {
            let desc = error?.takeRetainedValue().localizedDescription ?? "unknown"
            throw RemoteDeskError.cryptoError("无法生成 2048 位 RSA 密钥对：\(desc)")
        }
        return (privateKey, publicKey)
    }

    private static func normalizePemLineEndings(_ pem: String) -> String {
        pem.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func isValidHexUid(_ uid: String) -> Bool {
        guard uid.count == 16 else { return false }
        return uid.unicodeScalars.allSatisfy { s in
            let v = s.value
            return (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x46) || (v >= 0x61 && v <= 0x66)
        }
    }
}
