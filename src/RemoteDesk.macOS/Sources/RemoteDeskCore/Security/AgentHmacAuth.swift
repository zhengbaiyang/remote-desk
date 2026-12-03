import Foundation
import CryptoKit
import CommonCrypto
import Security

public enum CryptoHexHelpers {
    public static func toLowerHex(_ data: Data) -> String {
        var result = String()
        result.reserveCapacity(data.count * 2)
        for byte in data {
            let hi = Int(byte >> 4)
            let lo = Int(byte & 0x0F)
            result.append(hexCharsLower[hi])
            result.append(hexCharsLower[lo])
        }
        return result
    }

    public static func toUpperHex(_ data: Data) -> String {
        var result = String()
        result.reserveCapacity(data.count * 2)
        for byte in data {
            let hi = Int(byte >> 4)
            let lo = Int(byte & 0x0F)
            result.append(hexCharsUpper[hi])
            result.append(hexCharsUpper[lo])
        }
        return result
    }

    public static func fromHex(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var data = Data(capacity: chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = hexNibble(chars[i]), let lo = hexNibble(chars[i + 1]) else {
                return nil
            }
            data.append((hi << 4) | lo)
            i += 2
        }
        return data
    }

    public static func randomBytes(_ count: Int) -> Data {
        var data = Data(count: count)
        let rc = data.withUnsafeMutableBytes { ptr in
            SecRandomCopyBytes(kSecRandomDefault, count, ptr.baseAddress!)
        }
        if rc != errSecSuccess {
            for i in 0..<count {
                data[i] = UInt8.random(in: 0...255)
            }
        }
        return data
    }

    public static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[a.startIndex.advanced(by: i)] ^ b[b.startIndex.advanced(by: i)]
        }
        return diff == 0
    }

    public static func sha256Hex(_ data: Data) -> String {
        toLowerHex(Data(SHA256.hash(data: data)))
    }

    public static func isLowerHex(_ s: String, expectedLength: Int) -> Bool {
        guard s.count == expectedLength else { return false }
        return s.unicodeScalars.allSatisfy { v in
            let u = v.value
            return (u >= 0x30 && u <= 0x39) || (u >= 0x61 && u <= 0x66)
        }
    }

    private static let hexCharsLower: [Character] = Array("0123456789abcdef")
    private static let hexCharsUpper: [Character] = Array("0123456789ABCDEF")

    private static func hexNibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 0x30...0x39: return ascii - 0x30
        case 0x41...0x46: return ascii - 0x41 + 10
        case 0x61...0x66: return ascii - 0x61 + 10
        default: return nil
        }
    }
}

public enum SecurityPinHasher {
    private static let saltBytes = 16
    private static let hashBytes = 32
    private static let iterations: UInt32 = 100_000

    public static func hashPin(_ pin: String) throws -> (saltHex: String, hashHex: String) {
        let trimmedCheck = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCheck.isEmpty || pin.count < 4 || pin.count > 64 || DeviceProfile.containsControlCharacter(pin) {
            throw RemoteDeskError.validationError("安全密码需为 4 到 64 个非控制字符。")
        }

        let salt = CryptoHexHelpers.randomBytes(saltBytes)
        let hash = try derivePbkdf2Sha256(password: Data(pin.utf8), salt: salt, keyByteCount: hashBytes)
        return (CryptoHexHelpers.toLowerHex(salt), CryptoHexHelpers.toLowerHex(hash))
    }

    public static func verifyPin(_ pin: String?, saltHex: String?, expectedHashHex: String?) -> Bool {
        guard let pin, !pin.isEmpty,
              let saltHex, !saltHex.isEmpty,
              let expectedHashHex, !expectedHashHex.isEmpty else {
            return false
        }

        guard let salt = CryptoHexHelpers.fromHex(saltHex),
              let expected = CryptoHexHelpers.fromHex(expectedHashHex),
              !expected.isEmpty else {
            return false
        }

        guard let actual = try? derivePbkdf2Sha256(password: Data(pin.utf8), salt: salt, keyByteCount: expected.count) else {
            return false
        }

        return CryptoHexHelpers.constantTimeEqual(actual, expected)
    }

    private static func derivePbkdf2Sha256(password: Data, salt: Data, keyByteCount: Int) throws -> Data {
        var derived = Data(count: keyByteCount)
        let status: CCCryptorStatus = derived.withUnsafeMutableBytes { derivedPtr in
            salt.withUnsafeBytes { saltPtr in
                password.withUnsafeBytes { pwdPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pwdPtr.bindMemory(to: Int8.self).baseAddress,
                        password.count,
                        saltPtr.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        derivedPtr.bindMemory(to: UInt8.self).baseAddress,
                        keyByteCount
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw RemoteDeskError.cryptoError("PBKDF2-SHA256 派生失败（错误码 \(status)）。")
        }
        return derived
    }
}

public final class AgentHmacAuth: @unchecked Sendable {
    public static let headerTimestamp = "X-RD-Timestamp"
    public static let headerNonce = "X-RD-Nonce"
    public static let headerSignature = "X-RD-Signature"
    public static let headerFileSha256 = "X-RD-File-Sha256"
    public static let headerFileName = "X-RD-File-Name"
    public static let maxClockSkewSeconds: Int64 = 60

    private let lock = NSLock()
    private var seenNonces: [String: Int64] = [:]

    public init() {}

    public static func computeSignature(
        authKey: String,
        method: String,
        path: String,
        timestamp: Int64,
        nonce: String,
        body: Data
    ) -> String {
        let bodyHash = CryptoHexHelpers.sha256Hex(body)
        return computeSignatureFromBodyHash(
            authKey: authKey,
            method: method,
            path: path,
            timestamp: timestamp,
            nonce: nonce,
            bodySha256Hex: bodyHash
        )
    }

    public static func computeSignatureFromBodyHash(
        authKey: String,
        method: String,
        path: String,
        timestamp: Int64,
        nonce: String,
        bodySha256Hex: String
    ) -> String {
        let normalizedHash = bodySha256Hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonical = "\(method.uppercased())\n\(path)\n\(timestamp)\n\(nonce)\n\(normalizedHash)"
        let key = SymmetricKey(data: Data(authKey.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(canonical.utf8), using: key)
        return CryptoHexHelpers.toLowerHex(Data(mac))
    }

    public func verifySignature(
        authKey: String?,
        method: String,
        path: String,
        timestamp: Int64,
        nonce: String?,
        body: Data,
        providedSignatureHex: String?,
        nowUnixSeconds: Int64? = nil
    ) -> Bool {
        let bodyHash = CryptoHexHelpers.sha256Hex(body)
        return verifySignatureFromBodyHash(
            authKey: authKey,
            method: method,
            path: path,
            timestamp: timestamp,
            nonce: nonce,
            bodySha256Hex: bodyHash,
            providedSignatureHex: providedSignatureHex,
            nowUnixSeconds: nowUnixSeconds
        )
    }

    public func verifySignatureFromBodyHash(
        authKey: String?,
        method: String,
        path: String,
        timestamp: Int64,
        nonce: String?,
        bodySha256Hex: String?,
        providedSignatureHex: String?,
        nowUnixSeconds: Int64? = nil
    ) -> Bool {
        guard let authKey, !authKey.isEmpty,
              let nonce, !nonce.isEmpty,
              let bodySha256Hex, !bodySha256Hex.isEmpty,
              let providedSignatureHex, !providedSignatureHex.isEmpty else {
            return false
        }

        guard nonce.count >= 8 && nonce.count <= 64 else {
            return false
        }

        let normalizedHash = bodySha256Hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard CryptoHexHelpers.isLowerHex(normalizedHash, expectedLength: 64) else {
            return false
        }

        let now = nowUnixSeconds ?? Int64(Date().timeIntervalSince1970)
        if abs(now - timestamp) > Self.maxClockSkewSeconds {
            return false
        }

        let expectedHex = Self.computeSignatureFromBodyHash(
            authKey: authKey,
            method: method,
            path: path,
            timestamp: timestamp,
            nonce: nonce,
            bodySha256Hex: normalizedHash
        )

        guard let expectedBytes = CryptoHexHelpers.fromHex(expectedHex),
              let providedBytes = CryptoHexHelpers.fromHex(providedSignatureHex.trimmingCharacters(in: .whitespacesAndNewlines)),
              CryptoHexHelpers.constantTimeEqual(expectedBytes, providedBytes) else {
            return false
        }

        lock.lock()
        defer { lock.unlock() }
        pruneExpiredNoncesLocked(now: now)
        if seenNonces[nonce] != nil {
            return false
        }
        seenNonces[nonce] = now
        return true
    }

    private func pruneExpiredNoncesLocked(now: Int64) {
        guard seenNonces.count >= 256 else { return }
        let cutoff = now - Self.maxClockSkewSeconds * 2
        seenNonces = seenNonces.filter { $0.value >= cutoff }
    }
}
