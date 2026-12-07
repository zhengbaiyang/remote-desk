import Foundation
#if os(iOS)
import Security
#endif

/// Persists a stable per-device `localDeviceKey` across app upgrades and reinstalls
/// (using Keychain + UserDefaults on iOS, and UserDefaults backup on macOS without Keychain prompts).
public enum StableDeviceKeyStore {
    private static let defaultsKey = "com.remotedesk.stableLocalDeviceKey"
    private static let keychainService = "com.remotedesk.device-identity"
    private static let keychainAccount = "localDeviceKey"

    /// Resolves an existing stable key from Keychain (iOS), `settingsKey`, or `UserDefaults`,
    /// or generates and persists a new 32-char lowercase hex key.
    public static func resolveOrCreateKey(
        settingsKey: String?,
        userDefaults: UserDefaults = .standard,
        useKeychain: Bool = true
    ) -> String {
        #if os(iOS)
        if useKeychain, let kcKey = readFromKeychain(), isValidKey(kcKey) {
            userDefaults.set(kcKey, forKey: defaultsKey)
            return kcKey
        }
        #else
        _ = useKeychain
        #endif

        if let sKey = normalizedValidKey(settingsKey) {
            persistBackup(sKey, userDefaults: userDefaults, useKeychain: useKeychain)
            return sKey
        }

        if let udKey = normalizedValidKey(userDefaults.string(forKey: defaultsKey)) {
            persistBackup(udKey, userDefaults: userDefaults, useKeychain: useKeychain)
            return udKey
        }

        let generated = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(16))
        persistBackup(generated, userDefaults: userDefaults, useKeychain: useKeychain)
        return generated
    }

    public static func isValidKey(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.hasPrefix("-") else { return false }
        return trimmed.unicodeScalars.allSatisfy { s in
            (s.value >= 0x30 && s.value <= 0x39)
                || (s.value >= 0x41 && s.value <= 0x5A)
                || (s.value >= 0x61 && s.value <= 0x7A)
                || s.value == 0x5F // _
                || s.value == 0x2E // .
                || s.value == 0x2D // -
        }
    }

    private static func normalizedValidKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidKey(trimmed) ? trimmed : nil
    }

    private static func persistBackup(_ key: String, userDefaults: UserDefaults, useKeychain: Bool) {
        userDefaults.set(key, forKey: defaultsKey)
        #if os(iOS)
        if useKeychain {
            writeToKeychain(key)
        }
        #else
        _ = useKeychain
        #endif
    }

    #if os(iOS)
    private static func readFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func writeToKeychain(_ value: String) {
        guard let data = value.data(using: .utf8) else { return }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            _ = SecItemAdd(addQuery as CFDictionary, nil)
        }
    }
    #endif
}
