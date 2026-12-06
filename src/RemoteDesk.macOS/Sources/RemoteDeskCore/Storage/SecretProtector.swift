import Foundation
import CryptoKit
import Security

public enum SecretProtectionScope: String, Sendable {
    case currentUser = "CurrentUser"
    case localMachine = "LocalMachine"
}

/// Protects local credentials using a `0600`-protected 32-byte AES-256-GCM master key file
/// (`~/Library/Application Support/RemoteDesk/.secret.key`) + HKDF-SHA256 key derivation.
///
/// Deliberately avoids macOS login Keychain (`SecItemAdd`/`SecItemCopyMatching`) so ad-hoc signed
/// multi-binary bundles (`RemoteDeskApp` + `remotedesk-agent`) and rebuilds never trigger
/// repeated macOS Keychain password prompts.
public enum SecretProtector {
    private static let legacyKeychainUserPrefix = "keychain-u:"
    private static let legacyKeychainMachinePrefix = "keychain-m:"
    private static let legacyKeychainShortPrefix = "kc:"
    private static let aesGcmUserPrefix = "aesgcm-u:"
    private static let aesGcmMachinePrefix = "aesgcm-m:"
    private static let dpapiUserPrefix = "dpapi-u:"
    private static let dpapiMachinePrefix = "dpapi-m:"
    private static let plainFallbackPrefix = "plain:"
    private static let secretKeyFileName = ".secret.key"
    private static let keySizeBytes = 32
    private static let nonceSizeBytes = 12
    private static let tagSizeBytes = 16

    private static let keyFileLock = NSLock()

    public static func protectCurrentUser(_ plaintext: String, keyDirectoryOverride: URL? = nil) throws -> String {
        try protect(plaintext, scope: .currentUser, keyDirectoryOverride: keyDirectoryOverride)
    }

    public static func protectLocalMachine(_ plaintext: String, keyDirectoryOverride: URL? = nil) throws -> String {
        try protect(plaintext, scope: .localMachine, keyDirectoryOverride: keyDirectoryOverride)
    }

    public static func protect(
        _ plaintext: String,
        scope: SecretProtectionScope,
        keyDirectoryOverride: URL? = nil,
        preferKeychain: Bool = false
    ) throws -> String {
        _ = preferKeychain
        if plaintext.isEmpty {
            return ""
        }
        return try protectWithAesGcm(plaintext, scope: scope, keyDirectoryOverride: keyDirectoryOverride)
    }

    public static func unprotect(_ protectedValue: String?, keyDirectoryOverride: URL? = nil) throws -> String {
        guard let protectedValue, !protectedValue.isEmpty else {
            return ""
        }

        if protectedValue.hasPrefix(plainFallbackPrefix) {
            let b64 = String(protectedValue.dropFirst(plainFallbackPrefix.count))
            guard let raw = Data(base64Encoded: b64), let text = String(data: raw, encoding: .utf8) else {
                throw RemoteDeskError.cryptoError("无效的明文凭据编码。")
            }
            return text
        }

        if protectedValue.hasPrefix(legacyKeychainUserPrefix) ||
           protectedValue.hasPrefix(legacyKeychainMachinePrefix) ||
           protectedValue.hasPrefix(legacyKeychainShortPrefix) {
            // Never query login Keychain for deprecated blobs (avoids macOS Keychain ACL prompts).
            throw RemoteDeskError.cryptoError("旧版钥匙串凭据已弃用，请重新登录以切换至本地加密存储。")
        }

        if protectedValue.hasPrefix(aesGcmUserPrefix) || protectedValue.hasPrefix(aesGcmMachinePrefix) {
            return try unprotectAesGcm(protectedValue, keyDirectoryOverride: keyDirectoryOverride)
        }

        if protectedValue.hasPrefix(dpapiUserPrefix) || protectedValue.hasPrefix(dpapiMachinePrefix) {
            throw RemoteDeskError.unsupported("无法在 macOS 平台解密 Windows DPAPI 凭据。")
        }

        // Legacy unprefixed plaintext compatibility.
        return protectedValue
    }

    public static func isLegacyKeychainValue(_ protectedValue: String?) -> Bool {
        guard let protectedValue, !protectedValue.isEmpty else { return false }
        return protectedValue.hasPrefix(legacyKeychainUserPrefix) ||
               protectedValue.hasPrefix(legacyKeychainMachinePrefix) ||
               protectedValue.hasPrefix(legacyKeychainShortPrefix)
    }

    public static func canUnprotect(_ protectedValue: String?, keyDirectoryOverride: URL? = nil) -> Bool {
        guard let text = tryUnprotect(protectedValue, keyDirectoryOverride: keyDirectoryOverride) else {
            return false
        }
        return !text.isEmpty
    }

    public static func tryUnprotect(_ protectedValue: String?, keyDirectoryOverride: URL? = nil) -> String? {
        guard let protectedValue, !protectedValue.isEmpty else { return nil }
        return try? unprotect(protectedValue, keyDirectoryOverride: keyDirectoryOverride)
    }

    public static func protectWithAesGcm(
        _ plaintext: String,
        scope: SecretProtectionScope,
        keyDirectoryOverride: URL? = nil
    ) throws -> String {
        if plaintext.isEmpty { return "" }

        let key = try deriveAesGcmKey(scope: scope, keyDirectoryOverride: keyDirectoryOverride, createIfMissing: true)
        let plainData = Data(plaintext.utf8)
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plainData, using: key, nonce: nonce)

        var payload = Data(capacity: nonceSizeBytes + sealed.ciphertext.count + tagSizeBytes)
        payload.append(contentsOf: nonce)
        payload.append(sealed.ciphertext)
        payload.append(sealed.tag)

        let prefix = scope == .localMachine ? aesGcmMachinePrefix : aesGcmUserPrefix
        return prefix + payload.base64EncodedString()
    }

    public static func unprotectAesGcm(
        _ protectedValue: String,
        keyDirectoryOverride: URL? = nil
    ) throws -> String {
        let scope: SecretProtectionScope
        let encodedPayload: String
        if protectedValue.hasPrefix(aesGcmUserPrefix) {
            scope = .currentUser
            encodedPayload = String(protectedValue.dropFirst(aesGcmUserPrefix.count))
        } else if protectedValue.hasPrefix(aesGcmMachinePrefix) {
            scope = .localMachine
            encodedPayload = String(protectedValue.dropFirst(aesGcmMachinePrefix.count))
        } else {
            throw RemoteDeskError.cryptoError("无效的 AES-GCM 密文前缀。")
        }

        guard let payload = Data(base64Encoded: encodedPayload),
              payload.count >= nonceSizeBytes + tagSizeBytes else {
            throw RemoteDeskError.cryptoError("AES-GCM 密文长度无效。")
        }

        let nonceData = payload.prefix(nonceSizeBytes)
        let cipherLength = payload.count - nonceSizeBytes - tagSizeBytes
        let cipherData = payload.subdata(in: nonceSizeBytes..<(nonceSizeBytes + cipherLength))
        let tagData = payload.suffix(tagSizeBytes)

        let key = try deriveAesGcmKey(scope: scope, keyDirectoryOverride: keyDirectoryOverride, createIfMissing: false)
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: cipherData, tag: tagData)
        let plainData = try AES.GCM.open(box, using: key)
        guard let text = String(data: plainData, encoding: .utf8) else {
            throw RemoteDeskError.cryptoError("解密后的凭据不是有效的 UTF-8 文本。")
        }
        return text
    }

    // MARK: - AES-GCM Key Derivation & File Management

    private static func deriveAesGcmKey(
        scope: SecretProtectionScope,
        keyDirectoryOverride: URL?,
        createIfMissing: Bool
    ) throws -> SymmetricKey {
        let keyURL = resolveKeyFileURL(scope: scope, keyDirectoryOverride: keyDirectoryOverride)
        let rawKey = try loadOrCreateMasterKey(at: keyURL, createIfMissing: createIfMissing)
        let salt = Data()
        let info = Data("remotedesk-secret-v1:\(scope.rawValue)".utf8)
        let ikm = SymmetricKey(data: rawKey)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: info,
            outputByteCount: keySizeBytes
        )
    }

    private static func resolveKeyFileURL(scope: SecretProtectionScope, keyDirectoryOverride: URL?) -> URL {
        if let override = keyDirectoryOverride {
            return override.appendingPathComponent(secretKeyFileName)
        }
        #if os(macOS)
        if scope == .currentUser {
            return AgentIpcConstants.getUserApplicationSupportDirectory().appendingPathComponent(secretKeyFileName)
        }
        let sysKey = AgentIpcConstants.getSystemApplicationSupportDirectory().appendingPathComponent(secretKeyFileName)
        if FileManager.default.fileExists(atPath: sysKey.path) || AgentIpcConstants.isRoot() {
            return sysKey
        }
        return AgentIpcConstants.getUserApplicationSupportDirectory().appendingPathComponent(secretKeyFileName)
        #else
        _ = scope
        return AgentIpcConstants.getUserApplicationSupportDirectory().appendingPathComponent(secretKeyFileName)
        #endif
    }

    private static func loadOrCreateMasterKey(at keyURL: URL, createIfMissing: Bool) throws -> Data {
        keyFileLock.lock()
        defer { keyFileLock.unlock() }

        let fm = FileManager.default
        if fm.fileExists(atPath: keyURL.path) {
            let existing = try Data(contentsOf: keyURL)
            guard existing.count == keySizeBytes else {
                throw RemoteDeskError.cryptoError("密钥文件长度无效：\(keyURL.path)")
            }
            return existing
        }

        guard createIfMissing else {
            throw RemoteDeskError.cryptoError("找不到解密密钥文件：\(keyURL.path)")
        }

        let dir = keyURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var newKey = Data(count: keySizeBytes)
        let rc = newKey.withUnsafeMutableBytes { ptr in
            SecRandomCopyBytes(kSecRandomDefault, keySizeBytes, ptr.baseAddress!)
        }
        guard rc == errSecSuccess else {
            throw RemoteDeskError.cryptoError("无法生成随机加密主密钥。")
        }

        let tempURL = dir.appendingPathComponent("\(secretKeyFileName).\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tempURL) }

        let created = fm.createFile(atPath: tempURL.path, contents: newKey, attributes: [.posixPermissions: 0o600])
        guard created else {
            throw RemoteDeskError.ioError("无法写入加密主密钥文件。")
        }

        do {
            try fm.moveItem(at: tempURL, to: keyURL)
            return newKey
        } catch {
            if fm.fileExists(atPath: keyURL.path) {
                let raced = try Data(contentsOf: keyURL)
                guard raced.count == keySizeBytes else {
                    throw RemoteDeskError.cryptoError("密钥文件长度无效：\(keyURL.path)")
                }
                return raced
            }
            throw error
        }
    }
}
