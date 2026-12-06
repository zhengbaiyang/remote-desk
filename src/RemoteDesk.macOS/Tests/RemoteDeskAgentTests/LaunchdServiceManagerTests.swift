import XCTest
import RemoteDeskCore
@testable import RemoteDeskAgentLib

final class LaunchdServiceManagerTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RDLaunchdTests-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testPlistGenerationProducesValidApplePlists() throws {
        let manager = LaunchdServiceManager(
            daemonPlistPath: tempDir.appendingPathComponent("com.remotedesk.agent.plist").path,
            userAgentPlistPath: tempDir.appendingPathComponent("com.remotedesk.useragent.plist").path,
            systemWorkingDirectory: tempDir.appendingPathComponent("support").path,
            systemLogDirectory: tempDir.appendingPathComponent("logs").path,
            userUid: 501,
            commandRunner: RecordingCommandRunner()
        )

        let exePath = "/Applications/RemoteDesk.app/Contents/MacOS/remotedesk-agent"
        let daemonData = try manager.generateLaunchDaemonPlistData(executablePath: exePath)
        let daemonObj = try XCTUnwrap(try PropertyListSerialization.propertyList(from: daemonData, format: nil) as? [String: Any])
        XCTAssertEqual(daemonObj["Label"] as? String, "com.remotedesk.agent")
        XCTAssertEqual(daemonObj["ProgramArguments"] as? [String], [exePath, "--system-service"])
        XCTAssertEqual(daemonObj["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(daemonObj["ProcessType"] as? String, "Interactive")
        XCTAssertEqual(daemonObj["ThrottleInterval"] as? Int, 5)
        let daemonKeepAlive = try XCTUnwrap(daemonObj["KeepAlive"] as? [String: Any])
        XCTAssertEqual(daemonKeepAlive["SuccessfulExit"] as? Bool, false)

        let agentData = try manager.generateLaunchAgentPlistData(executablePath: exePath)
        let agentObj = try XCTUnwrap(try PropertyListSerialization.propertyList(from: agentData, format: nil) as? [String: Any])
        XCTAssertEqual(agentObj["Label"] as? String, "com.remotedesk.useragent")
        XCTAssertEqual(agentObj["LimitLoadToSessionType"] as? String, "Aqua")
        XCTAssertEqual(agentObj["ProgramArguments"] as? [String], [exePath, "--session-bridge"])
        XCTAssertEqual(agentObj["RunAtLoad"] as? Bool, true)
    }

    func testRootInstallStartStopStatusUninstallCommands() {
        let daemonPlist = tempDir.appendingPathComponent("LaunchDaemons/com.remotedesk.agent.plist").path
        let agentPlist = tempDir.appendingPathComponent("LaunchAgents/com.remotedesk.useragent.plist").path
        let workDir = tempDir.appendingPathComponent("AppSupport").path
        let logDir = tempDir.appendingPathComponent("Logs").path

        let runner = RecordingCommandRunner { _, args in
            if args.first == "print" {
                return CommandExecutionResult(
                    exitCode: 0,
                    stdout: """
                    system/com.remotedesk.agent = {
                        state = running
                        pid = 4242
                    }
                    """
                )
            }
            return CommandExecutionResult(exitCode: 0)
        }

        let manager = LaunchdServiceManager(
            daemonPlistPath: daemonPlist,
            userAgentPlistPath: agentPlist,
            systemWorkingDirectory: workDir,
            systemLogDirectory: logDir,
            userUid: 501,
            commandRunner: runner,
            isRootProvider: { true }
        )

        // Install
        let installRes = manager.install(executablePath: "/usr/local/bin/remotedesk-agent", startImmediately: true)
        XCTAssertTrue(installRes.ok, installRes.message)
        XCTAssertFalse(installRes.usedElevation)
        XCTAssertTrue(FileManager.default.fileExists(atPath: daemonPlist))
        XCTAssertTrue(FileManager.default.fileExists(atPath: agentPlist))

        XCTAssertTrue(runner.invocations.contains { $0.executablePath == "/bin/launchctl" && $0.arguments == ["bootstrap", "system", daemonPlist] })
        XCTAssertTrue(runner.invocations.contains { $0.executablePath == "/bin/launchctl" && $0.arguments == ["kickstart", "-k", "system/com.remotedesk.agent"] })
        XCTAssertTrue(runner.invocations.contains { $0.executablePath == "/bin/launchctl" && $0.arguments == ["bootstrap", "gui/501", agentPlist] })

        // Status
        let status = manager.getStatus()
        XCTAssertTrue(status.systemDaemon.installed)
        XCTAssertTrue(status.systemDaemon.loaded)
        XCTAssertTrue(status.systemDaemon.running)
        XCTAssertEqual(status.systemDaemon.pid, 4242)

        // Start & Stop
        let startRes = manager.start()
        XCTAssertTrue(startRes.ok)
        let stopRes = manager.stop()
        XCTAssertTrue(stopRes.ok)
        XCTAssertTrue(runner.invocations.contains { $0.arguments == ["bootout", "system/com.remotedesk.agent"] })
        XCTAssertTrue(runner.invocations.contains { $0.arguments == ["bootout", "gui/501/com.remotedesk.useragent"] })

        // Uninstall with purge
        let uninstallRes = manager.uninstall(purgeData: true)
        XCTAssertTrue(uninstallRes.ok)
        XCTAssertFalse(FileManager.default.fileExists(atPath: daemonPlist))
        XCTAssertFalse(FileManager.default.fileExists(atPath: agentPlist))
        XCTAssertFalse(FileManager.default.fileExists(atPath: workDir))
    }

    func testNonRootOperationsUseOsascriptElevation() {
        let daemonPlist = tempDir.appendingPathComponent("LaunchDaemons/com.remotedesk.agent.plist").path
        let agentPlist = tempDir.appendingPathComponent("LaunchAgents/com.remotedesk.useragent.plist").path
        let runner = RecordingCommandRunner()

        let manager = LaunchdServiceManager(
            daemonPlistPath: daemonPlist,
            userAgentPlistPath: agentPlist,
            systemWorkingDirectory: tempDir.appendingPathComponent("Support With Spaces").path,
            systemLogDirectory: tempDir.appendingPathComponent("Logs").path,
            userUid: 501,
            commandRunner: runner,
            isRootProvider: { false }
        )

        let installRes = manager.install(executablePath: "/Applications/RemoteDesk.app/Contents/MacOS/remotedesk-agent")
        XCTAssertTrue(installRes.ok)
        XCTAssertTrue(installRes.usedElevation)

        let osascriptCalls = runner.invocations.filter { $0.executablePath == "/usr/bin/osascript" }
        XCTAssertEqual(osascriptCalls.count, 1)
        XCTAssertEqual(osascriptCalls[0].arguments.first, "-e")
        let scriptArg = osascriptCalls[0].arguments.last ?? ""
        XCTAssertTrue(scriptArg.contains("with administrator privileges"))
        XCTAssertTrue(scriptArg.contains("/bin/launchctl bootstrap"))

        // Uninstall also elevates via osascript
        let uninstallRes = manager.uninstall(purgeData: false)
        XCTAssertTrue(uninstallRes.ok)
        XCTAssertTrue(uninstallRes.usedElevation)
        XCTAssertEqual(runner.invocations.filter { $0.executablePath == "/usr/bin/osascript" }.count, 2)
    }

    func testLaunchctlPrintParsingAndShellQuoting() {
        let running = LaunchdServiceManager.parseLaunchctlPrintOutput("state = running\npid = 9102\n")
        XCTAssertTrue(running.running)
        XCTAssertEqual(running.pid, 9102)

        let waiting = LaunchdServiceManager.parseLaunchctlPrintOutput("state = waiting\n")
        XCTAssertFalse(waiting.running)
        XCTAssertNil(waiting.pid)

        XCTAssertEqual(LaunchdServiceManager.shellSingleQuote("a'b"), "'a'\"'\"'b'")
        XCTAssertEqual(LaunchdServiceManager.appleScriptEscape("echo \"hi\" \\"), "echo \\\"hi\\\" \\\\")
    }
}
