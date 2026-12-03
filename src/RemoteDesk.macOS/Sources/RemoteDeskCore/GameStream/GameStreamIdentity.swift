import Foundation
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
