import XCTest
@testable import RemoteDeskCore

final class SecurityAndSyncTests: XCTestCase {
    func testSecurityPinHasherPbkdf2() throws {
        let (saltHex, hashHex) = try SecurityPinHasher.hashPin("8421")
        XCTAssertEqual(saltHex.count, 32)
        XCTAssertEqual(hashHex.count, 64)
        XCTAssertTrue(SecurityPinHasher.verifyPin("8421", saltHex: saltHex, expectedHashHex: hashHex))
        XCTAssertFalse(SecurityPinHasher.verifyPin("8422", saltHex: saltHex, expectedHashHex: hashHex))
        XCTAssertFalse(SecurityPinHasher.verifyPin(nil, saltHex: saltHex, expectedHashHex: hashHex))
        XCTAssertFalse(SecurityPinHasher.verifyPin("8421", saltHex: "zzzz", expectedHashHex: hashHex))

        XCTAssertThrowsError(try SecurityPinHasher.hashPin("123"))
        XCTAssertThrowsError(try SecurityPinHasher.hashPin("12\n34"))
    }

    func testAgentHmacAuthSignVerifySkewAndReplay() {
        let auth = AgentHmacAuth()
        let key = "shared-mesh-auth-key-2026"
        let body = Data(#"{"pin":"1234"}"#.utf8)
        let now: Int64 = 1_700_000_000
        let nonce = "a1b2c3d4e5f6a1b2"

        let sig = AgentHmacAuth.computeSignature(authKey: key, method: "post", path: "/agent/v1/pair", timestamp: now, nonce: nonce, body: body)
        XCTAssertEqual(sig.count, 64)

        // Valid signature passes first time
        XCTAssertTrue(auth.verifySignature(authKey: key, method: "POST", path: "/agent/v1/pair", timestamp: now, nonce: nonce, body: body, providedSignatureHex: sig, nowUnixSeconds: now + 30))

        // Replay of same nonce fails
        XCTAssertFalse(auth.verifySignature(authKey: key, method: "POST", path: "/agent/v1/pair", timestamp: now, nonce: nonce, body: body, providedSignatureHex: sig, nowUnixSeconds: now + 31))

        // Clock skew > 60s rejected
        let nonce2 = "1122334455667788"
        let sig2 = AgentHmacAuth.computeSignature(authKey: key, method: "GET", path: "/agent/v1/info", timestamp: now, nonce: nonce2, body: Data())
        XCTAssertFalse(auth.verifySignature(authKey: key, method: "GET", path: "/agent/v1/info", timestamp: now, nonce: nonce2, body: Data(), providedSignatureHex: sig2, nowUnixSeconds: now + 61))
        XCTAssertTrue(auth.verifySignature(authKey: key, method: "GET", path: "/agent/v1/info", timestamp: now, nonce: nonce2, body: Data(), providedSignatureHex: sig2, nowUnixSeconds: now - 60))

        // Wrong key or tampered body rejected
        let nonce3 = "abcdef0123456789"
        let sig3 = AgentHmacAuth.computeSignature(authKey: key, method: "POST", path: "/agent/v1/pair", timestamp: now, nonce: nonce3, body: body)
        XCTAssertFalse(auth.verifySignature(authKey: "wrong-key", method: "POST", path: "/agent/v1/pair", timestamp: now, nonce: nonce3, body: body, providedSignatureHex: sig3, nowUnixSeconds: now))
        XCTAssertFalse(auth.verifySignature(authKey: key, method: "POST", path: "/agent/v1/pair", timestamp: now, nonce: nonce3, body: Data("tampered".utf8), providedSignatureHex: sig3, nowUnixSeconds: now))
    }

    func testTofuTlsPinningDelegate() {
        let thumbA = String(repeating: "A", count: 64)
        let thumbB = String(repeating: "B", count: 64)

        // TOFU accepts and records first thumbprint
        let tofu = TofuTlsPinningDelegate(expectedThumbprint: nil, allowTrustOnFirstUse: true)
        XCTAssertTrue(tofu.evaluate(actualThumbprint: thumbA.lowercased(), systemTrusted: false))
        XCTAssertEqual(tofu.observedThumbprint, thumbA)
        XCTAssertNil(tofu.mismatch)

        // Strict pin accepts matching thumbprint
        let pinnedOk = TofuTlsPinningDelegate(expectedThumbprint: thumbA, allowTrustOnFirstUse: false)
        XCTAssertTrue(pinnedOk.evaluate(actualThumbprint: thumbA, systemTrusted: false))
        XCTAssertEqual(pinnedOk.observedThumbprint, thumbA)

        // Strict pin rejects mismatch and records both fingerprints
        let pinnedFail = TofuTlsPinningDelegate(expectedThumbprint: thumbA, allowTrustOnFirstUse: true)
        XCTAssertFalse(pinnedFail.evaluate(actualThumbprint: thumbB, systemTrusted: false))
        XCTAssertEqual(pinnedFail.mismatch, .init(expected: thumbA, actual: thumbB))

        // No pin & TOFU disabled rejects untrusted cert
        let rejectUntrusted = TofuTlsPinningDelegate(expectedThumbprint: nil, allowTrustOnFirstUse: false)
        XCTAssertFalse(rejectUntrusted.evaluate(actualThumbprint: thumbA, systemTrusted: false))
        XCTAssertTrue(rejectUntrusted.evaluate(actualThumbprint: thumbA, systemTrusted: true))

        // Real 20-year self-signed SecCertificate (non-standards-compliant under macOS ATS)
        // must still be accepted under TOFU and pinned by SHA-256 thumbprint.
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rd-tofu-cert-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let identity = try! GameStreamIdentity.loadOrCreate(directory: tmpDir)
        let certThumb = TofuTlsPinningDelegate.sha256Thumbprint(of: identity.certificate)
        XCTAssertEqual(certThumb.count, 64)

        let certTofu = TofuTlsPinningDelegate(expectedThumbprint: nil, allowTrustOnFirstUse: true)
        XCTAssertTrue(certTofu.evaluate(leafCertificate: identity.certificate, systemTrusted: false))
        XCTAssertEqual(certTofu.observedThumbprint, certThumb)

        let certPinned = TofuTlsPinningDelegate(expectedThumbprint: certThumb, allowTrustOnFirstUse: false)
        XCTAssertTrue(certPinned.evaluate(leafCertificate: identity.certificate, systemTrusted: false))
    }

    func testSyncApiClientNormalizationAndEndpoints() async throws {
        XCTAssertEqual(try SyncApiClient.normalizeServerUrl("203.0.113.10:11020/"), "https://203.0.113.10:11020")
        XCTAssertEqual(try SyncApiClient.normalizeServerUrl("http://127.0.0.1:11020///"), "http://127.0.0.1:11020")
        XCTAssertThrowsError(try SyncApiClient.normalizeServerUrl("ftp://example.com"))
        XCTAssertThrowsError(try SyncApiClient.normalizeServerUrl("   "))

        MockSyncURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            switch (method, path) {
            case ("GET", "/api/v1/health"):
                return (200, #"{"ok":true,"version":"1.0.0","registrationMode":"invite"}"#)
            case ("POST", "/api/v1/auth/login"):
                return (200, #"{"token":"tok-1","user":{"id":"u1","username":"alice","createdAtUtc":1700000000},"meshConfig":{"peerUrl":"tcp://1.2.3.4:11010","fallbackWsUrl":"ws://1.2.3.4:11011","networkName":"rd-alice","networkSecret":"sec","agentAuthKey":"akey","subnetCidr":"10.126.126.0/24"}}"#)
            case ("POST", "/api/v1/sessions/acquire"):
                return (409, #"{"error":"TARGET_BUSY","message":"目标设备正被远控"}"#)
            case ("POST", "/api/v1/sessions/heartbeat"):
                return (404, #"{"error":"NOT_FOUND","message":"旧版服务器不支持"}"#)
            default:
                return (404, #"{"error":"NOT_FOUND","message":"unknown"}"#)
            }
        }
        defer { MockSyncURLProtocol.handler = nil }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockSyncURLProtocol.self]
        let client = SyncApiClient(urlSession: URLSession(configuration: cfg))

        let (health, _) = try await client.checkHealth(serverUrl: "https://sync.test:11020", expectedThumbprint: nil)
        XCTAssertTrue(health.ok)
        XCTAssertEqual(health.registrationMode, "invite")

        let auth = try await client.login(serverUrl: "https://sync.test:11020", username: "alice", password: "secret", expectedThumbprint: nil)
        XCTAssertEqual(auth.token, "tok-1")
        XCTAssertEqual(auth.meshConfig.agentAuthKey, "akey")

        let conflict = try await client.acquireRemoteSession(serverUrl: "https://sync.test:11020", sessionToken: "tok-1", sessionId: "s1", controllerDeviceKey: "k1", targetDeviceKey: "k2", expectedThumbprint: nil)
        XCTAssertFalse(conflict.ok)
        XCTAssertEqual(conflict.errorCode, "TARGET_BUSY")

        let unsupported = try await client.heartbeatRemoteSession(serverUrl: "https://sync.test:11020", sessionToken: "tok-1", sessionId: "s1", controllerDeviceKey: "k1", targetDeviceKey: "k2", expectedThumbprint: nil)
        XCTAssertTrue(unsupported.ok)
        XCTAssertTrue(unsupported.unsupportedByServer)
    }

    func testServerSyncDevicePayloadDecodingAndLegacyTokenHelpers() async throws {
        // Exact JSON structure produced by server/sync/storage.py `_row_to_device_dict`
        let devicesPayload = """
        {
          "devices": [
            {
              "id": "dev-win-1",
              "deviceKey": "key-win-1",
              "name": "Gaming-PC",
              "hostname": "DESKTOP-GAME",
              "virtualIpv4": "10.126.126.2",
              "lanIpv4": "192.168.1.88",
              "lanIpv6": null,
              "sunshineReady": true,
              "sunshinePort": 47989,
              "agentPort": 47999,
              "securityPinRequired": false,
              "gpuEncoder": "NVENC",
              "osVersion": "Microsoft Windows NT 10.0.22631.0",
              "lastSeenAtUtc": 1796182500,
              "isOnline": true,
              "remoteControlState": "idle",
              "controlledByDeviceKey": null,
              "controlledByDeviceName": null,
              "controllingTargetDeviceKey": null,
              "controllingTargetDeviceName": null
            },
            {
              "id": "dev-mac-2",
              "deviceKey": "key-mac-2",
              "name": "MacBook Pro",
              "hostname": "mbp.local",
              "virtualIpv4": "10.126.126.5",
              "lanIpv4": "192.168.1.99",
              "lanIpv6": null,
              "sunshineReady": false,
              "sunshinePort": 47989,
              "agentPort": 47999,
              "securityPinRequired": true,
              "gpuEncoder": "VideoToolbox",
              "osVersion": "macOS 26.7.2 (x86_64)",
              "lastSeenAtUtc": 1796182000,
              "isOnline": false,
              "remoteControlState": "controlled",
              "controlledByDeviceKey": "key-win-1",
              "controlledByDeviceName": "Gaming-PC",
              "controllingTargetDeviceKey": null,
              "controllingTargetDeviceName": null
            }
          ],
          "serverTimeUtc": 1796182520
        }
        """

        MockSyncURLProtocol.handler = { req in
            if req.httpMethod == "GET" && req.url?.path == "/api/v1/devices" {
                return (200, devicesPayload)
            }
            return (404, "{}")
        }
        defer { MockSyncURLProtocol.handler = nil }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockSyncURLProtocol.self]
        let client = SyncApiClient(urlSession: URLSession(configuration: cfg))

        let result = try await client.getDevices(serverUrl: "https://sync.test:11020", sessionToken: "tok-1", expectedThumbprint: nil)
        XCTAssertEqual(result.serverTimeUtc, 1796182520)
        XCTAssertEqual(result.devices.count, 2)
        XCTAssertTrue(result.devices[0].isOnline)
        XCTAssertEqual(result.devices[0].virtualIpv4, "10.126.126.2")
        XCTAssertEqual(result.devices[0].remoteControlState, "idle")
        XCTAssertFalse(result.devices[1].isOnline)
        XCTAssertEqual(result.devices[1].remoteControlState, "controlled")
        XCTAssertEqual(result.devices[1].controlledByDeviceName, "Gaming-PC")

        // Verify legacy Keychain token detection helpers
        XCTAssertTrue(SecretProtector.isLegacyKeychainValue("keychain-u:u-1234"))
        XCTAssertTrue(SecretProtector.isLegacyKeychainValue("keychain-m:m-1234"))
        XCTAssertTrue(SecretProtector.isLegacyKeychainValue("kc:old"))
        XCTAssertFalse(SecretProtector.isLegacyKeychainValue("aesgcm-u:AAAA"))
        XCTAssertFalse(SecretProtector.canUnprotect("keychain-u:u-1234"))
    }
}

private final class MockSyncURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) -> (Int, String))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.handler?(request) ?? (500, "{}")
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
