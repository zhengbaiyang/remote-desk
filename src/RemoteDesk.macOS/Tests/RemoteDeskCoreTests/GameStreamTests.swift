import XCTest
import Security
@testable import RemoteDeskCore

final class GameStreamTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteDeskGSTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testGameStreamIdentityGenerationPersistenceAndCrypto() throws {
        let idDir = tempDir.appendingPathComponent("identity", isDirectory: true)
        let id1 = try GameStreamIdentity.loadOrCreate(directory: idDir)

        XCTAssertEqual(id1.uniqueId.count, 16)
        XCTAssertTrue(id1.clientCertPem.hasPrefix("-----BEGIN CERTIFICATE-----\n"))
        XCTAssertEqual(id1.clientCertSignature.count, 256) // 2048-bit RSA signature

        // Security.framework accepts the generated DER certificate and Subject CN
        let summary = SecCertificateCopySubjectSummary(id1.certificate) as String?
        XCTAssertEqual(summary, "NVIDIA GameStream Client")

        // Reload returns identical identity
        let id2 = try GameStreamIdentity.loadOrCreate(directory: idDir)
        XCTAssertEqual(id2.uniqueId, id1.uniqueId)
        XCTAssertEqual(id2.clientCertPem, id1.clientCertPem)
        XCTAssertEqual(id2.clientCertSignature, id1.clientCertSignature)

        // Sign & verify round-trip (SHA-256 & SHA-1)
        let message = Data("gamestream-pairing-secret-16bytes".utf8)
        let sig256 = try id1.signData(message, useSha256: true)
        XCTAssertEqual(sig256.count, 256)
        XCTAssertTrue(try GameStreamIdentity.verifySignature(certificateDer: id1.certificateDer, data: message, signature: sig256, useSha256: true))
        XCTAssertFalse(try GameStreamIdentity.verifySignature(certificateDer: id1.certificateDer, data: Data("wrong".utf8), signature: sig256, useSha256: true))

        let sig1 = try id1.signData(message, useSha256: false)
        XCTAssertTrue(try GameStreamIdentity.verifySignature(certificateDer: id1.certificateDer, data: message, signature: sig1, useSha256: false))

        // Resolving mTLS SecIdentity uses an isolated ephemeral temp keychain (zero login Keychain writes)
        let secId = id1.resolveSecIdentity()
        XCTAssertNotNil(secId)

        // Verify RFC 7292 PKCS#12 archive builder used on iOS produces a valid DER payload
        if let keyDer = SecKeyCopyExternalRepresentation(id1.privateKey, nil) as Data? {
            let p12 = try GameStreamIdentity.buildPkcs12Archive(
                certificateDer: id1.certificateDer,
                pkcs1PrivateKeyDer: keyDer,
                password: "test-pass"
            )
            XCTAssertGreaterThan(p12.count, 200)
        }

        // Corrupted identity files are regenerated cleanly
        try Data("not-valid-pem".utf8).write(to: idDir.appendingPathComponent("client.crt"))
        let id3 = try GameStreamIdentity.loadOrCreate(directory: idDir)
        XCTAssertNotEqual(id3.uniqueId, id1.uniqueId)
        XCTAssertEqual(id3.clientCertSignature.count, 256)
    }

    func testGameStreamXmlParsersAndAes128EcbVector() throws {
        // NIST FIPS-197 Appendix B AES-128 ECB test vector
        let key = try XCTUnwrap(CryptoHexHelpers.fromHex("2b7e151628aed2a6abf7158809cf4f3c"))
        let pt = try XCTUnwrap(CryptoHexHelpers.fromHex("3243f6a8885a308d313198a2e0370734"))
        let expectedCt = try XCTUnwrap(CryptoHexHelpers.fromHex("3925841d02dc09fbdc118597196a0b32"))

        let ct = try GameStreamClient.aes128EcbEncrypt(key16: key, input: pt)
        XCTAssertEqual(ct, expectedCt)
        let dec = try GameStreamClient.aes128EcbDecrypt(key16: key, input: ct)
        XCTAssertEqual(dec, pt)

        let serverXml = """
        <root status_code="200">
          <hostname>Gaming-PC</hostname>
          <appversion>7.1.431.-1</appversion>
          <GfeVersion>3.23.0.74</GfeVersion>
          <PairStatus>1</PairStatus>
          <ServerCodecModeSupport>259</ServerCodecModeSupport>
          <currentgame>881448767</currentgame>
        </root>
        """
        let info = try GameStreamClient.parseServerInfoXml(serverXml)
        XCTAssertEqual(info.hostName, "Gaming-PC")
        XCTAssertEqual(info.pairStatus, 1)
        XCTAssertEqual(info.majorVersion, 7)
        XCTAssertEqual(info.currentGameId, 881448767)

        let errorXml = #"<root status_code="401" status_message="Unauthorized"></root>"#
        XCTAssertThrowsError(try GameStreamClient.parseServerInfoXml(errorXml))

        let appsXml = """
        <root status_code="200">
          <App><ID>881448767</ID><AppTitle>Desktop</AppTitle></App>
          <App><ID>1234</ID><AppTitle>Steam Big Picture</AppTitle></App>
        </root>
        """
        let apps = try GameStreamClient.parseAppListXml(appsXml)
        XCTAssertEqual(apps.count, 2)
        XCTAssertEqual(apps[0], GameStreamAppInfo(id: 881448767, title: "Desktop"))

        let launchXml = #"<root status_code="200"><gamesession>1</gamesession><sessionUrl0>rtsp://10.0.0.2:48010</sessionUrl0></root>"#
        XCTAssertEqual(try GameStreamClient.parseLaunchXml(launchXml, verb: "launch"), "rtsp://10.0.0.2:48010")
    }

    func testGameStreamSixStepCryptoPairingHandshake() async throws {
        let clientId = try GameStreamIdentity.loadOrCreate(directory: tempDir.appendingPathComponent("client-id"))
        let serverId = try GameStreamIdentity.loadOrCreate(directory: tempDir.appendingPathComponent("server-id"))
        let pin = "2468"

        final class MockPairServerState: @unchecked Sendable {
            var aesKey = Data()
            var clientCertDer = Data()
            var clientCertSig = Data()
            var serverChallenge = CryptoHexHelpers.randomBytes(16)
            var serverSecret = CryptoHexHelpers.randomBytes(16)
        }
        let state = MockPairServerState()

        MockGSURLProtocol.handler = { req in
            guard let url = req.url, let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                return (400, "")
            }
            var params: [String: String] = [:]
            for item in comps.queryItems ?? [] {
                params[item.name] = item.value ?? ""
            }

            if url.path == "/serverinfo" {
                return (200, "<root status_code=\"200\"><hostname>MockHost</hostname><appversion>7.1.431.-1</appversion><PairStatus>0</PairStatus></root>")
            }

            if url.path == "/pair" {
                if params["phrase"] == "getservercert" {
                    let salt = CryptoHexHelpers.fromHex(params["salt"] ?? "")!
                    var sp = Data()
                    sp.append(salt)
                    sp.append(Data(pin.utf8))
                    state.aesKey = Data(GameStreamClient.computeHash(sp, useSha256: true).prefix(16))

                    let clientCertPemBytes = CryptoHexHelpers.fromHex(params["clientcert"] ?? "")!
                    let clientCertPem = String(data: clientCertPemBytes, encoding: .utf8)!
                    let (der, sig) = try! GameStreamIdentity.extractCertificateSignatureBytes(from: clientCertPem)
                    state.clientCertDer = der
                    state.clientCertSig = sig

                    return (200, "<root status_code=\"200\"><paired>1</paired><plaincert>\(serverId.clientCertPemHex)</plaincert></root>")
                }

                if let encChallengeHex = params["clientchallenge"] {
                    let encChallenge = CryptoHexHelpers.fromHex(encChallengeHex)!
                    let clientChallenge = try! GameStreamClient.aes128EcbDecrypt(key16: state.aesKey, input: encChallenge)
                    var hInput = Data()
                    hInput.append(clientChallenge)
                    hInput.append(serverId.clientCertSignature)
                    hInput.append(state.serverSecret)
                    let respHash = GameStreamClient.computeHash(hInput, useSha256: true)
                    var plainResp = Data()
                    plainResp.append(respHash)
                    plainResp.append(state.serverChallenge)
                    let encResp = try! GameStreamClient.aes128EcbEncrypt(key16: state.aesKey, input: plainResp)
                    return (200, "<root status_code=\"200\"><paired>1</paired><challengeresponse>\(CryptoHexHelpers.toLowerHex(encResp))</challengeresponse></root>")
                }

                if let encServerRespHex = params["serverchallengeresp"] {
                    let _ = try! GameStreamClient.aes128EcbDecrypt(key16: state.aesKey, input: CryptoHexHelpers.fromHex(encServerRespHex)!)
                    let serverSig = try! serverId.signData(state.serverSecret, useSha256: true)
                    var pairingSecret = Data()
                    pairingSecret.append(state.serverSecret)
                    pairingSecret.append(serverSig)
                    return (200, "<root status_code=\"200\"><paired>1</paired><pairingsecret>\(CryptoHexHelpers.toLowerHex(pairingSecret))</pairingsecret></root>")
                }

                if let clientSecretHex = params["clientpairingsecret"] {
                    let bytes = CryptoHexHelpers.fromHex(clientSecretHex)!
                    let cSecret = Data(bytes.prefix(16))
                    let cSig = Data(bytes.dropFirst(16))
                    let ok = try! GameStreamIdentity.verifySignature(certificateDer: state.clientCertDer, data: cSecret, signature: cSig, useSha256: true)
                    return (200, "<root status_code=\"200\"><paired>\(ok ? 1 : 0)</paired></root>")
                }

                if params["phrase"] == "pairchallenge" {
                    return (200, "<root status_code=\"200\"><paired>1</paired></root>")
                }
            }

            return (404, "")
        }
        defer { MockGSURLProtocol.handler = nil }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockGSURLProtocol.self]
        let gsClient = GameStreamClient(identity: clientId, urlSession: URLSession(configuration: cfg))

        let (success, message) = try await gsClient.pairWithPin(host: "10.126.126.9", pin: pin)
        XCTAssertTrue(success, message)
    }
}

private final class MockGSURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) -> (Int, String))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.handler?(request) ?? (500, "")
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/xml"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
