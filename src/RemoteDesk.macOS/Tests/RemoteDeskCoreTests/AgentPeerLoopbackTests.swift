import XCTest
@testable import RemoteDeskCore

final class AgentPeerLoopbackTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteDeskPeerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testAgentPeerServerAndClientFullLoopbackSuite() async throws {
        let authKey = "loopback-test-auth-key-2026"
        let (pinSalt, pinHash) = try SecurityPinHasher.hashPin("9527")
        let uploadDir = tempDir.appendingPathComponent("Downloads/RemoteDesk", isDirectory: true)

        actor MockHostState {
            var clipboard = AgentClipboardDto(
                sequence: 1,
                kind: "text",
                text: "initial clip",
                sha256: CryptoHexHelpers.sha256Hex(Data("initial clip".utf8))
            )
            var display = DisplayModeInfo(width: 2560, height: 1440, refreshRate: 60)
            var privacyEnabled = false
            var lastPowerAction: String?
            var lastSubmittedPin: String?

            func setClipboard(_ req: AgentClipboardSetRequestDto) -> AgentClipboardSetResponseDto {
                let sha = CryptoHexHelpers.sha256Hex(Data((req.text ?? "").utf8))
                clipboard = AgentClipboardDto(
                    sequence: clipboard.sequence + 1,
                    kind: req.kind,
                    text: req.text,
                    imageBase64: req.imageBase64,
                    sha256: sha
                )
                return AgentClipboardSetResponseDto(ok: true, sha256: sha)
            }

            func applyDisplay(_ req: AgentDisplayApplyRequestDto) -> AgentDisplayApplyResultDto {
                let orig = display
                display = DisplayModeInfo(width: req.width, height: req.height, refreshRate: req.refreshRate)
                return AgentDisplayApplyResultDto(ok: true, changed: true, applied: display, original: orig)
            }

            func restoreDisplay() -> AgentDisplayApplyResultDto {
                display = DisplayModeInfo(width: 2560, height: 1440, refreshRate: 60)
                return AgentDisplayApplyResultDto(ok: true, changed: true, applied: display)
            }

            func setPrivacy(_ enabled: Bool) -> AgentPrivacyResultDto {
                privacyEnabled = enabled
                return AgentPrivacyResultDto(ok: true, enabled: enabled)
            }

            func executePower(_ action: String) -> AgentPowerResultDto {
                lastPowerAction = action
                return AgentPowerResultDto(ok: true, action: action, message: "executed \(action)")
            }

            func recordPin(_ pin: String) {
                lastSubmittedPin = pin
            }
        }
        let state = MockHostState()

        let handlers = AgentPeerFeatureHandlers(
            getClipboard: { await state.clipboard },
            setClipboard: { req in await state.setClipboard(req) },
            resolveUploadDirectory: { uploadDir },
            getDisplayState: {
                AgentDisplayStateDto(
                    current: await state.display,
                    supported: [
                        DisplayModeInfo(width: 1920, height: 1080, refreshRate: 120),
                        DisplayModeInfo(width: 2560, height: 1440, refreshRate: 60),
                    ],
                    overrideActive: false
                )
            },
            applyDisplayMode: { req in await state.applyDisplay(req) },
            restoreDisplayMode: { await state.restoreDisplay() },
            setPrivacyScreen: { enabled in await state.setPrivacy(enabled) },
            executePowerAction: { action in await state.executePower(action) }
        )

        let server = AgentPeerServer(
            getState: {
                AgentPeerServerState(
                    deviceKey: "mac-host-key",
                    hostname: "mac-studio",
                    sunshineReady: true,
                    sunshinePort: 47989,
                    agentAuthKey: authKey,
                    securityPinRequired: true,
                    securityPinSalt: pinSalt,
                    securityPinHash: pinHash,
                    agentVersion: "2.2.0"
                )
            },
            submitPinCallback: { pin, _, _ in
                await state.recordPin(pin)
                return (true, "配对成功", nil)
            },
            featureHandlers: handlers
        )

        try server.start(bindHost: "127.0.0.1", port: 0)
        defer { server.stop() }
        let port = server.boundPort
        XCTAssertGreaterThan(port, 0)

        let client = AgentPeerClient()

        // 1. GET /agent/v1/info (valid auth & wrong auth)
        let (infoOk, info, infoErr) = await client.getInfo(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey)
        XCTAssertTrue(infoOk, infoErr ?? "")
        XCTAssertEqual(info?.deviceKey, "mac-host-key")
        XCTAssertEqual(info?.securityPinRequired, true)

        let (badOk, _, _) = await client.getInfo(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: "wrong-key")
        XCTAssertFalse(badOk)

        // 2. POST /agent/v1/pair with security PIN checks
        let pairNoSec = await client.submitPairPin(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, pin: "1234", clientName: "MacBook", securityPin: nil)
        XCTAssertFalse(pairNoSec.ok)
        XCTAssertEqual(pairNoSec.error, "SECURITY_PIN_REQUIRED")

        let pairBadSec = await client.submitPairPin(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, pin: "1234", clientName: "MacBook", securityPin: "0000")
        XCTAssertFalse(pairBadSec.ok)
        XCTAssertEqual(pairBadSec.error, "INVALID_SECURITY_PIN")

        let pairGood = await client.submitPairPin(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, pin: "4321", clientName: "MacBook", securityPin: "9527")
        XCTAssertTrue(pairGood.ok)
        let recordedPin = await state.lastSubmittedPin
        XCTAssertEqual(recordedPin, "4321")

        // 3. Session claim / conflict / release
        let claim1 = await client.claimSession(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, sessionId: "s-1", controllerDeviceKey: "ctrl-1", controllerName: "Ctrl 1")
        XCTAssertTrue(claim1.ok)

        let claim2 = await client.claimSession(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, sessionId: "s-2", controllerDeviceKey: "ctrl-2", controllerName: "Ctrl 2")
        XCTAssertFalse(claim2.ok)
        XCTAssertEqual(claim2.error, "HOST_BEING_CONTROLLED")

        await client.releaseSession(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, sessionId: "s-1")

        // Apply display + enable privacy, then verify /agent/v1/session/release auto-restores & disables privacy
        _ = await client.applyDisplayMode(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, width: 1920, height: 1080, refreshRate: 120)
        _ = await client.setPrivacyScreen(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, enabled: true)
        let claimAuto = await client.claimSession(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, sessionId: "s-auto", controllerDeviceKey: "ctrl-1", controllerName: "Ctrl 1")
        XCTAssertTrue(claimAuto.ok)
        await client.releaseSession(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, sessionId: "s-auto")
        let restoredAfterRelease = await state.display
        let privacyAfterRelease = await state.privacyEnabled
        XCTAssertEqual(restoredAfterRelease.width, 2560)
        XCTAssertFalse(privacyAfterRelease)

        // 4. Clipboard GET & POST
        let (clipOk, clip1, _) = await client.getClipboard(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey)
        XCTAssertTrue(clipOk)
        XCTAssertEqual(clip1?.text, "initial clip")

        let setClip = await client.setClipboard(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, payload: AgentClipboardSetRequestDto(kind: "text", text: "你好 macOS"))
        XCTAssertTrue(setClip.ok)

        let (_, clip2, _) = await client.getClipboard(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey)
        XCTAssertEqual(clip2?.text, "你好 macOS")

        // 5. Streaming file upload (UTF-8 filename + SHA-256 verification + collision naming)
        let localFile = tempDir.appendingPathComponent("测试报告 2026.bin")
        let payloadData = Data((0..<128_000).map { UInt8($0 & 0xFF) })
        try payloadData.write(to: localFile)

        let up1 = await client.uploadFile(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, localFileURL: localFile)
        XCTAssertTrue(up1.ok, up1.message ?? "")
        XCTAssertEqual(up1.fileName, "测试报告 2026.bin")
        XCTAssertEqual(up1.sizeBytes, Int64(payloadData.count))
        XCTAssertEqual(up1.sha256, CryptoHexHelpers.sha256Hex(payloadData))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: try XCTUnwrap(up1.savedPath))), payloadData)

        let up2 = await client.uploadFile(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, localFileURL: localFile)
        XCTAssertTrue(up2.ok)
        XCTAssertEqual(up2.fileName, "测试报告 2026 (1).bin")

        // 6. Display GET / apply / restore
        let (dispOk, dispState, _) = await client.getDisplayState(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey)
        XCTAssertTrue(dispOk)
        XCTAssertEqual(dispState?.current.width, 2560)

        let applyRes = await client.applyDisplayMode(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, width: 1920, height: 1080, refreshRate: 120)
        XCTAssertTrue(applyRes.ok)
        XCTAssertEqual(applyRes.applied?.width, 1920)

        let restoreRes = await client.restoreDisplayMode(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey)
        XCTAssertTrue(restoreRes.ok)
        XCTAssertEqual(restoreRes.applied?.width, 2560)

        // 7. Privacy & Power
        let priv = await client.setPrivacyScreen(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, enabled: true)
        XCTAssertTrue(priv.ok)
        XCTAssertTrue(priv.enabled)

        let pwr = await client.executePowerAction(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, action: "lock")
        XCTAssertTrue(pwr.ok)
        let lastPower = await state.lastPowerAction
        XCTAssertEqual(lastPower, "lock")

        let badPwr = await client.executePowerAction(targetHost: "127.0.0.1", agentPort: port, agentAuthKey: authKey, action: "format_disk")
        XCTAssertFalse(badPwr.ok)
        XCTAssertEqual(badPwr.error, "INVALID_POWER_ACTION")
    }

    func testAgentPeerFileUploadRejectsTamperedSha256AndCleansTempFile() async throws {
        let authKey = "upload-checksum-key"
        let uploadDir = tempDir.appendingPathComponent("UploadChecksum", isDirectory: true)

        let server = AgentPeerServer(
            getState: {
                AgentPeerServerState(deviceKey: "k1", hostname: "mac", sunshineReady: true, agentAuthKey: authKey)
            },
            submitPinCallback: { _, _, _ in (true, "ok", nil) },
            featureHandlers: AgentPeerFeatureHandlers(resolveUploadDirectory: { uploadDir })
        )
        try server.start(bindHost: "127.0.0.1", port: 0)
        defer { server.stop() }

        let body = Data("actual file bytes".utf8)
        let fakeSha = CryptoHexHelpers.sha256Hex(Data("different bytes".utf8))
        let ts = Int64(Date().timeIntervalSince1970)
        let nonce = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(12))
        let sig = AgentHmacAuth.computeSignatureFromBodyHash(
            authKey: authKey,
            method: "POST",
            path: "/agent/v1/files/upload",
            timestamp: ts,
            nonce: nonce,
            bodySha256Hex: fakeSha
        )

        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(server.boundPort)/agent/v1/files/upload")!)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")
        req.setValue("\(ts)", forHTTPHeaderField: AgentHmacAuth.headerTimestamp)
        req.setValue(nonce, forHTTPHeaderField: AgentHmacAuth.headerNonce)
        req.setValue(sig, forHTTPHeaderField: AgentHmacAuth.headerSignature)
        req.setValue(Data("bad.txt".utf8).base64EncodedString(), forHTTPHeaderField: AgentHmacAuth.headerFileName)
        req.setValue(fakeSha, forHTTPHeaderField: AgentHmacAuth.headerFileSha256)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(resp as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 400)
        let dto = try JSONDecoder().decode(AgentFileUploadResultDto.self, from: data)
        XCTAssertFalse(dto.ok)
        XCTAssertEqual(dto.error, "CHECKSUM_MISMATCH")

        // Ensure upload dir has no leftover temp or saved file
        let files = (try? FileManager.default.contentsOfDirectory(atPath: uploadDir.path)) ?? []
        XCTAssertTrue(files.isEmpty, "Temp files should be cleaned up, found: \(files)")
    }
}
