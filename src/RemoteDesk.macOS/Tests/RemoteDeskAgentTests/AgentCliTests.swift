import XCTest
import RemoteDeskCore
@testable import RemoteDeskAgentLib

final class AgentCliTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RDCliTests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testCliParserCoversAllSubcommandsAndFlags() throws {
        XCTAssertEqual(try AgentCliParser.parse([]).get(), .help)
        XCTAssertEqual(try AgentCliParser.parse(["--help"]).get(), .help)
        XCTAssertEqual(try AgentCliParser.parse(["-h"]).get(), .help)
        XCTAssertEqual(try AgentCliParser.parse(["--version"]).get(), .version)
        XCTAssertEqual(try AgentCliParser.parse(["-v"]).get(), .version)

        XCTAssertEqual(try AgentCliParser.parse(["--daemon"]).get(), .daemon)
        XCTAssertEqual(try AgentCliParser.parse(["--system-service"]).get(), .systemService)
        XCTAssertEqual(try AgentCliParser.parse(["--session-bridge"]).get(), .sessionBridge)

        XCTAssertEqual(try AgentCliParser.parse(["status"]).get(), .status(json: false))
        XCTAssertEqual(try AgentCliParser.parse(["status", "--json"]).get(), .status(json: true))

        XCTAssertEqual(
            try AgentCliParser.parse(["login", "--server", "https://sync.local:11020", "--user", "alice", "--password=secret", "--trust"]).get(),
            .login(server: "https://sync.local:11020", username: "alice", password: "secret", autoTrust: true)
        )
        XCTAssertEqual(
            try AgentCliParser.parse(["register", "--url", "https://sync.local:11020", "--username", "bob", "--password", "pw", "--invite", "INV123"]).get(),
            .register(server: "https://sync.local:11020", username: "bob", password: "pw", inviteCode: "INV123", autoTrust: false)
        )
        XCTAssertEqual(try AgentCliParser.parse(["logout"]).get(), .logout)
        XCTAssertEqual(try AgentCliParser.parse(["sync"]).get(), .sync)

        XCTAssertEqual(try AgentCliParser.parse(["host", "start"]).get(), .host(.start))
        XCTAssertEqual(try AgentCliParser.parse(["host", "on"]).get(), .host(.start))
        XCTAssertEqual(try AgentCliParser.parse(["host", "stop"]).get(), .host(.stop))
        XCTAssertEqual(try AgentCliParser.parse(["host", "off"]).get(), .host(.stop))
        XCTAssertEqual(try AgentCliParser.parse(["host", "status"]).get(), .host(.status))
        XCTAssertEqual(try AgentCliParser.parse(["host"]).get(), .host(.status))

        XCTAssertEqual(try AgentCliParser.parse(["pair", "1234", "--name", "MacBook"]).get(), .pair(pin: "1234", clientName: "MacBook"))
        XCTAssertEqual(try AgentCliParser.parse(["pair", "--pin", "5678"]).get(), .pair(pin: "5678", clientName: nil))

        XCTAssertEqual(try AgentCliParser.parse(["security-pin", "status"]).get(), .securityPin(.status))
        XCTAssertEqual(try AgentCliParser.parse(["security-pin", "set", "9527"]).get(), .securityPin(.set(pin: "9527")))
        XCTAssertEqual(try AgentCliParser.parse(["security-pin", "on", "9527"]).get(), .securityPin(.set(pin: "9527")))
        XCTAssertEqual(try AgentCliParser.parse(["security-pin", "clear"]).get(), .securityPin(.clear))
        XCTAssertEqual(try AgentCliParser.parse(["security-pin", "off"]).get(), .securityPin(.clear))

        XCTAssertEqual(try AgentCliParser.parse(["engines", "status"]).get(), .engines(.status))
        XCTAssertEqual(
            try AgentCliParser.parse(["engines", "install", "easytier", "--mirror", "https://gh.proxy/"]).get(),
            .engines(.install(kind: .easyTier, mirrorPrefix: "https://gh.proxy/"))
        )
        XCTAssertEqual(
            try AgentCliParser.parse(["engines", "uninstall", "sunshine"]).get(),
            .engines(.uninstall(kind: .sunshine))
        )
        XCTAssertEqual(
            try AgentCliParser.parse(["engines", "import", "easytier", "/tmp/et.zip"]).get(),
            .engines(.importLocal(kind: .easyTier, path: "/tmp/et.zip"))
        )

        XCTAssertEqual(try AgentCliParser.parse(["permissions"]).get(), .permissions(json: false, openPane: nil))
        XCTAssertEqual(try AgentCliParser.parse(["permissions", "--json"]).get(), .permissions(json: true, openPane: nil))
        XCTAssertEqual(try AgentCliParser.parse(["permissions", "--open", "screen-recording"]).get(), .permissions(json: false, openPane: .screenRecording))

        XCTAssertEqual(try AgentCliParser.parse(["service", "install"]).get(), .service(.install(executablePath: nil)))
        XCTAssertEqual(try AgentCliParser.parse(["service", "uninstall", "--purge"]).get(), .service(.uninstall(purge: true)))
        XCTAssertEqual(try AgentCliParser.parse(["service", "start"]).get(), .service(.start))
        XCTAssertEqual(try AgentCliParser.parse(["service", "stop"]).get(), .service(.stop))
        XCTAssertEqual(try AgentCliParser.parse(["service", "status"]).get(), .service(.status))

        // Invalid commands fail cleanly
        if case .success = AgentCliParser.parse(["unknown-cmd"]) {
            XCTFail("Expected parse error for unknown command")
        }
        if case .success = AgentCliParser.parse(["engines", "install", "invalid-engine"]) {
            XCTFail("Expected parse error for invalid engine")
        }
        if case .success = AgentCliParser.parse(["host", "reboot"]) {
            XCTFail("Expected parse error for invalid host subcommand")
        }
    }

    func testCliRunnerStatusJsonPermissionsAndSecurityPinLifecycle() async throws {
        final class OutputCollector: @unchecked Sendable {
            private let lock = NSLock()
            var out: [String] = []
            var err: [String] = []
            func appendOut(_ s: String) { lock.lock(); out.append(s); lock.unlock() }
            func appendErr(_ s: String) { lock.lock(); err.append(s); lock.unlock() }
            func clear() { lock.lock(); out.removeAll(); err.removeAll(); lock.unlock() }
        }

        let collector = OutputCollector()
        let settingsStore = SettingsStore(url: tempDir.appendingPathComponent("settings.json"))
        let mockLaunchd = LaunchdServiceManager(
            daemonPlistPath: tempDir.appendingPathComponent("daemon.plist").path,
            userAgentPlistPath: tempDir.appendingPathComponent("agent.plist").path,
            commandRunner: RecordingCommandRunner { _, _ in CommandExecutionResult(exitCode: 1) }
        )
        let engineManager = EngineManager(rootDirectory: tempDir.appendingPathComponent("engines"))
        let missingSocket = tempDir.appendingPathComponent("no-such.sock").path

        let runner = AgentCliRunner(
            settingsStore: settingsStore,
            ipcClient: AgentIpcClient(),
            launchdManager: mockLaunchd,
            engineManager: engineManager,
            commandRunner: RecordingCommandRunner(),
            socketPathOverride: missingSocket,
            secretKeyDirectoryOverride: tempDir.appendingPathComponent("keys"),
            writeOut: { collector.appendOut($0) },
            writeErr: { collector.appendErr($0) }
        )

        // --version
        let verCode = await runner.run(arguments: ["--version"])
        XCTAssertEqual(verCode, 0)
        XCTAssertTrue(collector.out.joined(separator: "\n").contains("remotedesk-agent \(AgentIpcConstants.agentVersion)"))

        // permissions --json
        collector.clear()
        let permCode = await runner.run(arguments: ["permissions", "--json"])
        XCTAssertEqual(permCode, 0)
        let permJson = collector.out.joined(separator: "\n")
        let permDecoded = try JSONDecoder().decode(MacPermissionReport.self, from: Data(permJson.utf8))
        XCTAssertTrue(permDecoded.screenRecordingSettingsUrl.contains("Privacy_ScreenCapture"))

        // status --json
        collector.clear()
        let statusCode = await runner.run(arguments: ["status", "--json"])
        XCTAssertEqual(statusCode, 0)
        let statusJson = collector.out.joined(separator: "\n")
        let statusDecoded = try JSONDecoder().decode(AgentCliStatusJson.self, from: Data(statusJson.utf8))
        XCTAssertEqual(statusDecoded.version, AgentIpcConstants.agentVersion)
        XCTAssertEqual(statusDecoded.architecture, MacCpuArchitecture.current.rawValue)
        XCTAssertFalse(statusDecoded.account.loggedIn)

        // security-pin set -> status -> clear
        collector.clear()
        let setPinCode = await runner.run(arguments: ["security-pin", "set", "2468"])
        XCTAssertEqual(setPinCode, 0)
        let savedAfterSet = try settingsStore.load()
        XCTAssertTrue(savedAfterSet.securityPinRequired)
        XCTAssertTrue(SecurityPinHasher.verifyPin("2468", saltHex: savedAfterSet.securityPinSalt, expectedHashHex: savedAfterSet.securityPinHash))

        let clearPinCode = await runner.run(arguments: ["security-pin", "clear"])
        XCTAssertEqual(clearPinCode, 0)
        let savedAfterClear = try settingsStore.load()
        XCTAssertFalse(savedAfterClear.securityPinRequired)
        XCTAssertNil(savedAfterClear.securityPinHash)

        // host start -> stop
        let hostStartCode = await runner.run(arguments: ["host", "start"])
        XCTAssertEqual(hostStartCode, 0)
        XCTAssertTrue(try settingsStore.load().hostModeEnabled)

        let hostStopCode = await runner.run(arguments: ["host", "stop"])
        XCTAssertEqual(hostStopCode, 0)
        XCTAssertFalse(try settingsStore.load().hostModeEnabled)
    }
}
