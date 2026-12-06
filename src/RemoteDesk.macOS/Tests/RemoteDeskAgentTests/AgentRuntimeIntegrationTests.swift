import XCTest
import RemoteDeskCore
@testable import RemoteDeskAgentLib

final class AgentRuntimeIntegrationTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RDAgentRT-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testAgentRuntimeIpcAndPeerServerFullIntegration() async throws {
        let ipcSocket = tempDir.appendingPathComponent("agent.sock").path
        let configPath = tempDir.appendingPathComponent("agent-config.json").path
        let logPath = tempDir.appendingPathComponent("agent.log").path
        let uploadDir = tempDir.appendingPathComponent("Downloads/RemoteDesk", isDirectory: true)
        let keyDir = tempDir.appendingPathComponent("keys", isDirectory: true)

        let powerRunner = RecordingCommandRunner()
        let displayBackend = MockDisplayBackend(
            current: DisplayModeInfo(width: 2560, height: 1440, refreshRate: 60),
            supported: [
                DisplayModeInfo(width: 2560, height: 1440, refreshRate: 60),
                DisplayModeInfo(width: 1920, height: 1080, refreshRate: 120),
            ]
        )
        let hostOps = MacHostSystemOperations(
            isSystemService: false,
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: displayBackend,
            commandRunner: powerRunner,
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: uploadDir,
            displayRestoreStateURL: tempDir.appendingPathComponent("display-restore.json"),
            powerActionDelaySeconds: 2.0,
            isRootProvider: { false }
        )

        final class StopBox: @unchecked Sendable {
            var stopCalled = false
        }
        let stopBox = StopBox()

        let runtime = AgentRuntime(
            isSystemService: false,
            socketPathOverride: ipcSocket,
            configPathOverride: configPath,
            logPathOverride: logPath,
            settingsStore: SettingsStore(url: tempDir.appendingPathComponent("settings.json")),
            hostOps: hostOps,
            peerBindHost: "127.0.0.1",
            peerPortOverride: 0,
            heartbeatIntervalSeconds: 60.0,
            manageExternalProcesses: false,
            secretKeyDirectoryOverride: keyDir,
            onStopRequested: { stopBox.stopCalled = true }
        )

        try await runtime.start()
        defer {
            Task { await runtime.stop() }
        }

        let boundPort = runtime.peerBoundPort
        XCTAssertGreaterThan(boundPort, 0)

        let ipc = AgentIpcClient()

        // 1. IPC get_status
        let initialStatus = await ipc.tryGetStatus(socketPathOverride: ipcSocket)
        XCTAssertNotNil(initialStatus)
        XCTAssertEqual(initialStatus?.serviceRunning, true)
        XCTAssertEqual(initialStatus?.agentPort, boundPort)
        XCTAssertEqual(initialStatus?.hostModeEnabled, false)

        // 2. IPC apply_config with agentAuthKey & hostModeEnabled
        let authKey = "integration-auth-key-2026"
        let applyPayload = AgentApplyConfigPayload(
            hostModeEnabled: true,
            deviceKey: "mac-mini-01",
            deviceName: "Mac Mini Studio",
            accountId: "acc-1",
            agentAuthKey: authKey,
            agentPort: boundPort
        )
        let (applyOk, appliedStatus, applyErr) = await ipc.applyConfig(applyPayload, socketPathOverride: ipcSocket)
        XCTAssertTrue(applyOk, applyErr ?? "")
        XCTAssertEqual(appliedStatus?.hostModeEnabled, true)

        // 3. IPC set_security_pin (first enable without pin should fail; setting pin succeeds)
        let (badPinOk, _, _) = await ipc.setSecurityPin(required: true, newPin: nil, socketPathOverride: ipcSocket)
        XCTAssertFalse(badPinOk)

        let (setPinOk, pinStatus, pinErr) = await ipc.setSecurityPin(required: true, newPin: "8848", socketPathOverride: ipcSocket)
        XCTAssertTrue(setPinOk, pinErr ?? "")
        XCTAssertEqual(pinStatus?.securityPinRequired, true)

        // 4. PeerClient loopback against AgentRuntime's AgentPeerServer
        let peer = AgentPeerClient()

        let (infoOk, info, infoErr) = await peer.getInfo(targetHost: "127.0.0.1", agentPort: boundPort, agentAuthKey: authKey)
        XCTAssertTrue(infoOk, infoErr ?? "")
        XCTAssertEqual(info?.deviceKey, "mac-mini-01")
        XCTAssertEqual(info?.hostname, "Mac Mini Studio")
        XCTAssertEqual(info?.securityPinRequired, true)

        // Controlling state via IPC reflected in /agent/v1/info and cleared by reset_session_locks
        let setCtrl = await ipc.trySetControllingState(isControlling: true, socketPathOverride: ipcSocket)
        XCTAssertTrue(setCtrl)
        let (_, infoCtrl, _) = await peer.getInfo(targetHost: "127.0.0.1", agentPort: boundPort, agentAuthKey: authKey)
        XCTAssertEqual(infoCtrl?.isControllingOther, true)
        let resetOk = await ipc.tryResetSessionLocks(socketPathOverride: ipcSocket)
        XCTAssertTrue(resetOk)
        let (_, infoAfterReset, _) = await peer.getInfo(targetHost: "127.0.0.1", agentPort: boundPort, agentAuthKey: authKey)
        XCTAssertEqual(infoAfterReset?.isControllingOther, false)

        // Clipboard GET/POST via PeerServer -> MacHostSystemOperations
        let clipSet = await peer.setClipboard(
            targetHost: "127.0.0.1",
            agentPort: boundPort,
            agentAuthKey: authKey,
            payload: AgentClipboardSetRequestDto(kind: "text", text: "macOS peer clipboard test")
        )
        XCTAssertTrue(clipSet.ok)
        let (clipGetOk, clipDto, _) = await peer.getClipboard(targetHost: "127.0.0.1", agentPort: boundPort, agentAuthKey: authKey)
        XCTAssertTrue(clipGetOk)
        XCTAssertEqual(clipDto?.text, "macOS peer clipboard test")

        // Display GET / apply / restore via PeerServer
        let applyDisp = await peer.applyDisplayMode(
            targetHost: "127.0.0.1",
            agentPort: boundPort,
            agentAuthKey: authKey,
            width: 1920,
            height: 1080,
            refreshRate: 120
        )
        XCTAssertTrue(applyDisp.ok)
        XCTAssertTrue(applyDisp.changed)
        XCTAssertEqual(applyDisp.applied?.width, 1920)

        let restoreDisp = await peer.restoreDisplayMode(targetHost: "127.0.0.1", agentPort: boundPort, agentAuthKey: authKey)
        XCTAssertTrue(restoreDisp.ok)
        XCTAssertEqual(restoreDisp.applied?.width, 2560)

        // Privacy curtain via PeerServer
        let privOn = await peer.setPrivacyScreen(targetHost: "127.0.0.1", agentPort: boundPort, agentAuthKey: authKey, enabled: true)
        XCTAssertTrue(privOn.ok)
        XCTAssertTrue(privOn.enabled)
        XCTAssertTrue(hostOps.isPrivacyCurtainEnabled)

        let privOff = await peer.setPrivacyScreen(targetHost: "127.0.0.1", agentPort: boundPort, agentAuthKey: authKey, enabled: false)
        XCTAssertTrue(privOff.ok)
        XCTAssertFalse(privOff.enabled)

        // Safe mocked power lock via PeerServer
        let powerLock = await peer.executePowerAction(targetHost: "127.0.0.1", agentPort: boundPort, agentAuthKey: authKey, action: "lock")
        XCTAssertTrue(powerLock.ok)
        XCTAssertEqual(powerRunner.invocations.count, 1)

        // File upload via PeerServer into hostOps upload dir
        let sampleFile = tempDir.appendingPathComponent("hello-mac.txt")
        let sampleBytes = Data("RemoteDesk macOS upload payload".utf8)
        try sampleBytes.write(to: sampleFile)
        let uploadRes = await peer.uploadFile(targetHost: "127.0.0.1", agentPort: boundPort, agentAuthKey: authKey, localFileURL: sampleFile)
        XCTAssertTrue(uploadRes.ok, uploadRes.message ?? "")
        XCTAssertEqual(uploadRes.fileName, "hello-mac.txt")
        XCTAssertTrue(uploadRes.savedPath?.hasPrefix(uploadDir.path) == true)

        // 5. IPC stop_self invokes callback
        let stopOk = await ipc.tryRequestServiceStop(socketPathOverride: ipcSocket)
        XCTAssertTrue(stopOk)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(stopBox.stopCalled)

        await runtime.stop()
    }

    func testSessionBridgeForwardingFromSystemService() async throws {
        let bridgeSocket = tempDir.appendingPathComponent("bridge.sock").path
        let bridgeUploadDir = tempDir.appendingPathComponent("UserDownloads/RemoteDesk", isDirectory: true)
        let bridgePowerRunner = RecordingCommandRunner()

        let userHostOps = MacHostSystemOperations(
            isSystemService: false,
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: MockDisplayBackend(
                current: DisplayModeInfo(width: 3024, height: 1964, refreshRate: 120),
                supported: [DisplayModeInfo(width: 3024, height: 1964, refreshRate: 120)]
            ),
            commandRunner: bridgePowerRunner,
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: bridgeUploadDir,
            displayRestoreStateURL: tempDir.appendingPathComponent("bridge-display.json")
        )

        let bridge = MacSessionBridgeServer(socketPathOverride: bridgeSocket, hostOps: userHostOps)
        try bridge.start()
        defer {
            Task { await bridge.stop() }
        }
        XCTAssertTrue(bridge.isListening)

        // Root daemon MacHostSystemOperations configured to forward to bridgeSocket
        let daemonHostOps = MacHostSystemOperations(
            isSystemService: true,
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: MockDisplayBackend(current: DisplayModeInfo(width: 800, height: 600, refreshRate: 60), supported: []),
            commandRunner: RecordingCommandRunner(),
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            displayRestoreStateURL: tempDir.appendingPathComponent("daemon-display.json"),
            sessionBridgeSocketOverride: bridgeSocket
        )

        // Clipboard forwarded across session bridge
        let setRes = await daemonHostOps.setClipboard(AgentClipboardSetRequestDto(kind: "text", text: "bridged-text"))
        XCTAssertTrue(setRes.ok)
        let getRes = await daemonHostOps.getClipboard()
        XCTAssertEqual(getRes.text, "bridged-text")

        // Display state comes from Aqua user session (3024x1964@120), not daemon fallback (800x600)
        let disp = await daemonHostOps.getDisplayState()
        XCTAssertEqual(disp.current.width, 3024)
        XCTAssertEqual(disp.current.refreshRate, 120)

        // Upload directory resolved via Aqua user session
        let resolvedUpload = await daemonHostOps.resolveUploadDirectory()
        XCTAssertEqual(resolvedUpload.standardizedFileURL, bridgeUploadDir.standardizedFileURL)

        // Privacy toggle forwarded to user session curtain
        let privRes = await daemonHostOps.setPrivacyScreen(enabled: true)
        XCTAssertTrue(privRes.ok)
        XCTAssertTrue(userHostOps.isPrivacyCurtainEnabled)

        // Power lock forwarded to user session
        let lockRes = await daemonHostOps.executePowerAction("lock")
        XCTAssertTrue(lockRes.ok)
        XCTAssertEqual(bridgePowerRunner.invocations.count, 1)

        await bridge.stop()
        XCTAssertFalse(bridge.isListening)
    }

    func testCheckinReportsMacOsVersionFormatAndUpdatesLastCheckin() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockSyncURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)

        final class CapturedCheckin: @unchecked Sendable {
            private let lock = NSLock()
            var lastRequest: SyncCheckinRequest?
            func set(_ req: SyncCheckinRequest) {
                lock.lock()
                lastRequest = req
                lock.unlock()
            }
            func get() -> SyncCheckinRequest? {
                lock.lock()
                defer { lock.unlock() }
                return lastRequest
            }
        }
        let captured = CapturedCheckin()

        MockSyncURLProtocol.handler = { request in
            let bodyData = Self.readBody(from: request)
            if let decoded = try? JSONDecoder().decode(SyncCheckinRequest.self, from: bodyData) {
                captured.set(decoded)
            }
            let json = """
            {
              "device": {
                "id": "d-1",
                "deviceKey": "mac-key-99",
                "name": "Test Mac",
                "hostname": "test-mac",
                "virtualIpv4": "10.126.126.42",
                "sunshineReady": false,
                "sunshinePort": 47989,
                "agentPort": 47999,
                "securityPinRequired": false,
                "lastSeenAtUtc": 1700000000,
                "isOnline": true
              },
              "devices": [],
              "serverTimeUtc": 1700000123
            }
            """
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(json.utf8))
        }
        defer { MockSyncURLProtocol.handler = nil }

        let keyDir = tempDir.appendingPathComponent("sync-keys", isDirectory: true)
        let runtime = AgentRuntime(
            isSystemService: false,
            socketPathOverride: tempDir.appendingPathComponent("sync-agent.sock").path,
            configPathOverride: tempDir.appendingPathComponent("sync-config.json").path,
            logPathOverride: tempDir.appendingPathComponent("sync.log").path,
            settingsStore: SettingsStore(url: tempDir.appendingPathComponent("sync-settings.json")),
            syncClient: SyncApiClient(urlSession: mockSession),
            hostOps: MacHostSystemOperations(
                clipboardBackend: InMemoryClipboardBackend(),
                displayBackend: MockDisplayBackend(current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60), supported: []),
                commandRunner: RecordingCommandRunner(),
                privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
                uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
                displayRestoreStateURL: tempDir.appendingPathComponent("d.json")
            ),
            peerBindHost: "127.0.0.1",
            peerPortOverride: 0,
            heartbeatIntervalSeconds: 60.0,
            manageExternalProcesses: false,
            secretKeyDirectoryOverride: keyDir
        )

        try await runtime.start()
        defer {
            Task { await runtime.stop() }
        }

        let payload = AgentApplyConfigPayload(
            easyTier: EasyTierConfig(enabled: true, networkName: "net", networkSecret: "sec", virtualIpv4: "10.126.126.10/24", autoAssignIpv4: false, peerUrl: "tcp://1.2.3.4:11010"),
            hostModeEnabled: false,
            deviceKey: "mac-key-99",
            deviceName: "Test Mac",
            accountId: "u-1",
            agentAuthKey: "k-1",
            agentPort: runtime.peerBoundPort,
            syncServerUrl: "https://sync.example.test:11020",
            syncSessionToken: "tok-123"
        )
        let payloadJson = String(data: try JSONEncoder().encode(payload), encoding: .utf8)
        let applyResp = await runtime.executeIpcCommand(AgentIpcRequest(command: AgentIpcCommand.applyConfig.rawValue, payloadJson: payloadJson))
        XCTAssertTrue(applyResp.ok)

        let ok = await runtime.trySendCheckin()
        XCTAssertTrue(ok)

        let req = try XCTUnwrap(captured.get())
        XCTAssertEqual(req.deviceKey, "mac-key-99")
        XCTAssertTrue(req.osVersion?.hasPrefix("macOS ") == true, "Unexpected osVersion: \(req.osVersion ?? "nil")")
        XCTAssertTrue(req.osVersion?.contains("(\(MacCpuArchitecture.current.rawValue))") == true)

        let status = await runtime.queryRuntimeStatus()
        XCTAssertEqual(status.lastCheckinUtc, 1700000123)
        XCTAssertEqual(runtime.currentConfig.easyTier?.virtualIpv4, "10.126.126.42/24")

        await runtime.stop()
    }

    private static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n > 0 { data.append(buf, count: n) } else { break }
        }
        return data
    }
}

private final class MockSyncURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var _handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); _handler = newValue; lock.unlock() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
