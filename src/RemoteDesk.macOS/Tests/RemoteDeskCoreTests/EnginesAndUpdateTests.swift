import XCTest
@testable import RemoteDeskCore

final class EnginesAndUpdateTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteDeskEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testEngineCatalogArm64AndX86_64AssetSelectionAndMirror() {
        let easyTierAssets: [(name: String, downloadUrl: String)] = [
            ("easytier-windows-x86_64-v2.2.0.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.2.0/easytier-windows-x86_64-v2.2.0.zip"),
            ("easytier-linux-x86_64-v2.2.0.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.2.0/easytier-linux-x86_64-v2.2.0.zip"),
            ("easytier-macos-aarch64-v2.2.0.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.2.0/easytier-macos-aarch64-v2.2.0.zip"),
            ("easytier-macos-x86_64-v2.2.0.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.2.0/easytier-macos-x86_64-v2.2.0.zip"),
            ("easytier-macos-aarch64-v2.2.0.zip.sha256", "https://github.com/EasyTier/EasyTier/releases/download/v2.2.0/easytier-macos-aarch64-v2.2.0.zip.sha256"),
        ]

        let etArm = EngineCatalog.selectBestAsset(descriptor: EngineCatalog.get(.easyTier, architecture: .arm64), assets: easyTierAssets, architecture: .arm64)
        XCTAssertEqual(etArm?.name, "easytier-macos-aarch64-v2.2.0.zip")

        let etIntel = EngineCatalog.selectBestAsset(descriptor: EngineCatalog.get(.easyTier, architecture: .x86_64), assets: easyTierAssets, architecture: .x86_64)
        XCTAssertEqual(etIntel?.name, "easytier-macos-x86_64-v2.2.0.zip")

        let sunshineAssets: [(name: String, downloadUrl: String)] = [
            ("sunshine-windows-portable.zip", "https://github.com/LizardByte/Sunshine/releases/download/v1/sunshine-windows-portable.zip"),
            ("sunshine-macos-arm64.tar.gz", "https://github.com/LizardByte/Sunshine/releases/download/v1/sunshine-macos-arm64.tar.gz"),
            ("sunshine-macos-x86_64.tar.gz", "https://github.com/LizardByte/Sunshine/releases/download/v1/sunshine-macos-x86_64.tar.gz"),
            ("sunshine-ubuntu-24.04-amd64.deb", "https://github.com/LizardByte/Sunshine/releases/download/v1/sunshine-ubuntu-24.04-amd64.deb"),
        ]

        let sunArm = EngineCatalog.selectBestAsset(descriptor: EngineCatalog.get(.sunshine, architecture: .arm64), assets: sunshineAssets, architecture: .arm64)
        XCTAssertEqual(sunArm?.name, "sunshine-macos-arm64.tar.gz")

        let sunIntel = EngineCatalog.selectBestAsset(descriptor: EngineCatalog.get(.sunshine, architecture: .x86_64), assets: sunshineAssets, architecture: .x86_64)
        XCTAssertEqual(sunIntel?.name, "sunshine-macos-x86_64.tar.gz")

        // Mirror rewrite
        let ghUrl = "https://github.com/EasyTier/EasyTier/releases/download/v2.2.0/a.zip"
        XCTAssertEqual(EngineCatalog.applyMirror(ghUrl, mirrorPrefix: "https://mirror.example.com"), "https://mirror.example.com/\(ghUrl)")
        XCTAssertEqual(EngineCatalog.applyMirror(ghUrl, mirrorPrefix: "http://insecure.example.com"), ghUrl)
        XCTAssertEqual(EngineCatalog.applyMirror("https://other.com/a.zip", mirrorPrefix: "https://mirror.example.com"), "https://other.com/a.zip")
    }

    func testEngineManagerArchiveValidationAndLocalImport() async throws {
        XCTAssertNoThrow(try EngineManager.validateArchiveEntryPath("easytier/easytier-core"))
        XCTAssertThrowsError(try EngineManager.validateArchiveEntryPath("../evil"))
        XCTAssertThrowsError(try EngineManager.validateArchiveEntryPath("/etc/passwd"))
        XCTAssertThrowsError(try EngineManager.validateArchiveEntryPath("a/b\u{0000}c"))

        let manager = EngineManager(rootDirectory: tempDir.appendingPathComponent("engines"))
        XCTAssertEqual(manager.inspect(.easyTier).state, .notInstalled)

        // Create a dummy executable file and import locally
        let dummyBin = tempDir.appendingPathComponent("easytier-core")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: dummyBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dummyBin.path)

        let status = try await manager.installFromLocalFile(.easyTier, localURL: dummyBin)
        XCTAssertEqual(status.state, .managedInstalled)
        XCTAssertEqual(status.installedVersion, "local")
        XCTAssertNotNil(status.executablePath)

        try manager.uninstallManaged(.easyTier)
        XCTAssertEqual(manager.inspect(.easyTier).state, .notInstalled)
    }

    func testEasyTierConfigArgsAndPeerJsonParsing() throws {
        let cfg = EasyTierConfig(
            enabled: true,
            networkName: "rd_net",
            networkSecret: "sec123",
            virtualIpv4: "10.126.126.5/24",
            autoAssignIpv4: false,
            peerUrl: "tcp://1.2.3.4:11010",
            fallbackPeerUrl: "ws://1.2.3.4:11011"
        )
        let args = try EasyTierManager.buildCoreArguments(config: cfg, hostName: "My MacBook Pro!")
        XCTAssertTrue(args.contains("--network-name"))
        XCTAssertTrue(args.contains("-i"))
        XCTAssertTrue(args.contains("10.126.126.5/24"))
        XCTAssertTrue(args.contains("tcp://1.2.3.4:11010"))
        XCTAssertTrue(args.contains("ws://1.2.3.4:11011"))
        XCTAssertTrue(args.contains("My-MacBook-Pro"))
        XCTAssertTrue(args.contains("127.0.0.1:15888"))

        // Reject shell injection & invalid IPv4
        XCTAssertThrowsError(try EasyTierConfig.validateNetworkToken("abc;rm",))
        XCTAssertThrowsError(try EasyTierConfig.validateNetworkToken("-flag"))
        XCTAssertThrowsError(try EasyTierConfig.validatePeerUrl("http://1.2.3.4:11010"))
        XCTAssertThrowsError(try EasyTierConfig.validateVirtualIpv4("127.0.0.1/24"))
        XCTAssertThrowsError(try EasyTierConfig.validateVirtualIpv4("10.0.0.1/32"))

        let json = """
        [
          {"hostname":"mac-local","ipv4":"10.126.126.2/24","cost":"Local","lat_ms":"-","tunnel_proto":"-"},
          {"hostname":"win-gpu","ipv4":"10.126.126.3/24","cost":"p2p","lat_ms":"2.4ms","tunnel_proto":"udp"},
          {"hostname":"aliyun-relay","ipv4":"-","cost":2,"lat_ms":18.5,"tunnel_proto":"tcp"}
        ]
        """
        let peers = EasyTierManager.parsePeersJson(json)
        XCTAssertEqual(peers.count, 3)
        XCTAssertTrue(peers[0].isSelf)
        XCTAssertEqual(EasyTierManager.tryExtractLocalIpv4(peers), "10.126.126.2")
        XCTAssertEqual(peers[1].connectionType, EasyTierManager.connectionTypeP2P)
        XCTAssertEqual(peers[1].latencyMs, 2.4)
        XCTAssertEqual(peers[2].connectionType, EasyTierManager.connectionTypeRelay)
        XCTAssertTrue(EasyTierManager.isRelayOnlyPeer(peers[2]))
    }

    func testSunshineConfigHardeningAndLocalApi() async throws {
        let confURL = tempDir.appendingPathComponent("sunshine/sunshine.conf")
        try FileManager.default.createDirectory(at: confURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("upnp = on\ncustom_flag = 42\n".utf8).write(to: confURL)

        try SunshineManager.ensureSafeLocalConfig(at: confURL, isManagedInstall: true)
        let text = try String(contentsOf: confURL, encoding: .utf8)
        XCTAssertTrue(text.contains("origin_web_ui_allowed = pc"))
        XCTAssertTrue(text.contains("upnp = off"))
        XCTAssertTrue(text.contains("address_family = both"))
        XCTAssertTrue(text.contains("system_tray = disabled"))
        XCTAssertTrue(text.contains("custom_flag = 42"))

        // Pairing order prioritizes matching IP (including ::ffff: mapped IPv6)
        let pairings = [
            SunshinePendingPairing(id: "p1", name: "Other", address: "10.0.0.9"),
            SunshinePendingPairing(id: "p2", name: "Match", address: "::ffff:10.126.126.5"),
        ]
        let ordered = SunshineManager.orderPendingPairings(pairings, remoteClientIp: "10.126.126.5")
        XCTAssertEqual(ordered.first?.id, "p2")

        // Mock Sunshine 2026 local API with CSRF + pairing_id
        MockSunshineURLProtocol.handler = { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            if method == "GET" && path == "/api/pin" {
                return (200, #"{"pairings":[{"id":"pair-99","name":"MacBook","address":"10.126.126.5"}]}"#)
            }
            if method == "GET" && path == "/api/csrf-token" {
                return (200, #"{"csrf_token":"csrf-xyz"}"#)
            }
            if method == "POST" && path == "/api/pin" {
                let csrf = req.value(forHTTPHeaderField: "X-CSRF-Token")
                if csrf == "csrf-xyz" {
                    return (200, #"{"status":true}"#)
                }
                return (400, #"{"error":"Missing CSRF token"}"#)
            }
            return (404, "{}")
        }
        defer { MockSunshineURLProtocol.handler = nil }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockSunshineURLProtocol.self]
        let res = await SunshineManager.submitPairingPinDetailed(
            pin: "1357",
            clientName: "MacBook",
            username: "remotedesk",
            password: "pwd",
            baseURL: URL(string: "https://127.0.0.1:47990")!,
            urlSession: URLSession(configuration: cfg),
            remoteClientIp: "10.126.126.5"
        )
        XCTAssertTrue(res.success, res.message)
    }

    func testAppUpdateServiceMacOsUniversalDmgAndSemVer() throws {
        XCTAssertEqual(try AppUpdateService.normalizeRepository(nil), "zhengbaiyang/remote-desk")
        XCTAssertEqual(try AppUpdateService.normalizeRepository("https://github.com/foo/bar.git"), "foo/bar")
        XCTAssertThrowsError(try AppUpdateService.normalizeRepository("https://evil.com/foo/bar"))

        XCTAssertTrue(AppUpdateService.isNewerVersion(current: "2.2.0", latestTagOrVersion: "v2.3.0"))
        XCTAssertFalse(AppUpdateService.isNewerVersion(current: "2.2.0", latestTagOrVersion: "v2.2.0"))
        XCTAssertFalse(AppUpdateService.isNewerVersion(current: "2.3.0", latestTagOrVersion: "v2.2.9"))

        let releaseJson = """
        {
          "tag_name": "v2.4.0",
          "name": "RemoteDesk v2.4.0",
          "body": "macOS Universal2 support",
          "html_url": "https://github.com/zhengbaiyang/remote-desk/releases/tag/v2.4.0",
          "assets": [
            {"name": "RemoteDesk.Windows-win-Setup.exe", "browser_download_url": "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.4.0/RemoteDesk.Windows-win-Setup.exe", "size": 50000000},
            {"name": "RemoteDesk-2.4.0-macos-universal.dmg", "browser_download_url": "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.4.0/RemoteDesk-2.4.0-macos-universal.dmg", "size": 24000000},
            {"name": "RemoteDesk-2.4.0-macos-universal.zip", "browser_download_url": "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.4.0/RemoteDesk-2.4.0-macos-universal.zip", "size": 22000000},
            {"name": "RemoteDesk-2.4.0-macos-universal.dmg.sha256", "browser_download_url": "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.4.0/RemoteDesk-2.4.0-macos-universal.dmg.sha256", "size": 96}
          ]
        }
        """

        let armResult = try AppUpdateService.parseLatestReleaseJson(releaseJson, currentVersion: "2.2.0", architecture: .arm64)
        XCTAssertTrue(armResult.isUpdateAvailable)
        XCTAssertEqual(armResult.latestVersion, "2.4.0")
        XCTAssertEqual(armResult.setupAsset?.name, "RemoteDesk-2.4.0-macos-universal.dmg")

        let x64Result = try AppUpdateService.parseLatestReleaseJson(releaseJson, currentVersion: "2.2.0", architecture: .x86_64)
        XCTAssertEqual(x64Result.setupAsset?.name, "RemoteDesk-2.4.0-macos-universal.dmg")
    }

    func testSunshineAndEasyTierSingleInstanceGuardsAndPortProbe() throws {
        let stateDir = tempDir.appendingPathComponent("singleton-state", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)

        // 1. SunshineManager single-instance lock + PID file reuse (isolated from real system Sunshine)
        let started1 = try SunshineManager.startSunshineHost(
            sunshineExecutable: "/bin/sleep",
            arguments: ["30"],
            stateDirectory: stateDir,
            checkControlPort: false,
            matchSystemProcessName: false
        )
        XCTAssertTrue(started1)
        let pid1 = try XCTUnwrap(ProcessSingletonGuard.readPidFile(at: SunshineManager.pidFileURL(stateDirectory: stateDir)))
        XCTAssertTrue(ProcessSingletonGuard.isPidAlive(pid1))
        defer { _ = SunshineManager.stopSunshineHost(stateDirectory: stateDir, matchSystemProcessName: false) }

        // Second start MUST reuse pid1 and NOT spawn a duplicate
        let started2 = try SunshineManager.startSunshineHost(
            sunshineExecutable: "/bin/sleep",
            arguments: ["30"],
            stateDirectory: stateDir,
            checkControlPort: false,
            matchSystemProcessName: false
        )
        XCTAssertTrue(started2)
        let pid2 = try XCTUnwrap(ProcessSingletonGuard.readPidFile(at: SunshineManager.pidFileURL(stateDirectory: stateDir)))
        XCTAssertEqual(pid2, pid1)

        // Stop cleanly terminates pid1 and removes sunshine.pid
        let stopped = SunshineManager.stopSunshineHost(stateDirectory: stateDir, matchSystemProcessName: false)
        XCTAssertTrue(stopped)
        XCTAssertFalse(ProcessSingletonGuard.isPidAlive(pid1))
        XCTAssertNil(ProcessSingletonGuard.readPidFile(at: SunshineManager.pidFileURL(stateDirectory: stateDir)))

        // 2. EasyTierManager single-instance lock + PID file reuse
        let dummyEtScript = tempDir.appendingPathComponent("dummy-easytier")
        try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: dummyEtScript)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dummyEtScript.path)

        let etConfig = EasyTierConfig(enabled: true, networkName: "net_test", networkSecret: "sec_test", autoAssignIpv4: true, peerUrl: "tcp://1.2.3.4:11010")
        XCTAssertTrue(try EasyTierManager.startMesh(coreExecutable: dummyEtScript.path, config: etConfig, stateDirectory: stateDir, matchSystemProcessName: false))
        let etPid1 = try XCTUnwrap(ProcessSingletonGuard.readPidFile(at: EasyTierManager.pidFileURL(stateDirectory: stateDir)))
        XCTAssertTrue(ProcessSingletonGuard.isPidAlive(etPid1))
        defer { _ = EasyTierManager.stopMesh(stateDirectory: stateDir, matchSystemProcessName: false) }

        XCTAssertTrue(try EasyTierManager.startMesh(coreExecutable: dummyEtScript.path, config: etConfig, stateDirectory: stateDir, matchSystemProcessName: false))
        let etPid2 = try XCTUnwrap(ProcessSingletonGuard.readPidFile(at: EasyTierManager.pidFileURL(stateDirectory: stateDir)))
        XCTAssertEqual(etPid2, etPid1)

        XCTAssertTrue(EasyTierManager.stopMesh(stateDirectory: stateDir, matchSystemProcessName: false))
        XCTAssertFalse(ProcessSingletonGuard.isPidAlive(etPid1))
        XCTAssertNil(ProcessSingletonGuard.readPidFile(at: EasyTierManager.pidFileURL(stateDirectory: stateDir)))

        // 3. ProcessSingletonGuard TCP port probe verifies live listener vs closed port
        let peerServer = AgentPeerServer(
            getState: { AgentPeerServerState(deviceKey: "k", hostname: "h", sunshineReady: true, agentAuthKey: "a") },
            submitPinCallback: { _, _, _ in (true, "ok", nil) }
        )
        try peerServer.start(bindHost: "127.0.0.1", port: 0)
        let listenPort = peerServer.boundPort
        XCTAssertTrue(ProcessSingletonGuard.isLocalTcpPortListening(port: listenPort))
        peerServer.stop()
        XCTAssertFalse(ProcessSingletonGuard.isLocalTcpPortListening(port: listenPort))
    }
}

private final class MockSunshineURLProtocol: URLProtocol, @unchecked Sendable {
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
