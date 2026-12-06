import Foundation
import CryptoKit
import Security

/// URLSessionDelegate implementing SHA-256 certificate pinning + Trust-On-First-Use (TOFU)
/// matching the C# `SyncApiClient` TLS validation semantics.
public final class TofuTlsPinningDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    public struct MismatchInfo: Equatable, Sendable {
        public let expected: String
        public let actual: String

        public init(expected: String, actual: String) {
            self.expected = expected
            self.actual = actual
        }
    }

    private let lock = NSLock()
    private let expectedThumbprint: String?
    private let allowTrustOnFirstUse: Bool
    private var _observedThumbprint: String?
    private var _mismatch: MismatchInfo?

    public var observedThumbprint: String? {
        lock.lock()
        defer { lock.unlock() }
        return _observedThumbprint
    }

    public var mismatch: MismatchInfo? {
        lock.lock()
        defer { lock.unlock() }
        return _mismatch
    }

    public init(expectedThumbprint: String?, allowTrustOnFirstUse: Bool) {
        if let raw = expectedThumbprint?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            self.expectedThumbprint = raw.uppercased()
        } else {
            self.expectedThumbprint = nil
        }
        self.allowTrustOnFirstUse = allowTrustOnFirstUse
        super.init()
    }

    public static func sha256Thumbprint(of certificate: SecCertificate) -> String {
        let der = SecCertificateCopyData(certificate) as Data
        let digest = SHA256.hash(data: der)
        return CryptoHexHelpers.toUpperHex(Data(digest))
    }

    public func evaluate(leafCertificate: SecCertificate?, systemTrusted: Bool) -> Bool {
        if systemTrusted {
            return true
        }
        guard let leafCertificate else {
            return false
        }
        let actual = Self.sha256Thumbprint(of: leafCertificate)
        return evaluate(actualThumbprint: actual, systemTrusted: false)
    }

    public func evaluate(actualThumbprint: String, systemTrusted: Bool) -> Bool {
        if systemTrusted {
            return true
        }
        let actual = actualThumbprint.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !actual.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }

        if let expected = expectedThumbprint {
            if actual.caseInsensitiveCompare(expected) == .orderedSame {
                _observedThumbprint = actual
                return true
            }
            _mismatch = MismatchInfo(expected: expected, actual: actual)
            return false
        }

        if allowTrustOnFirstUse {
            _observedThumbprint = actual
            return true
        }

        return false
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handleChallenge(challenge, completionHandler: completionHandler)
    }

    private func handleChallenge(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        var cfError: CFError?
        let systemTrusted = SecTrustEvaluateWithError(serverTrust, &cfError)
        if systemTrusted {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
            return
        }

        let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate]
        let leaf = chain?.first
        if evaluate(leafCertificate: leaf, systemTrusted: false) {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
