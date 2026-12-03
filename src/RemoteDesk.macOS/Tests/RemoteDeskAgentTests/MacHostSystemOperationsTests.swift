import XCTest
import AppKit
import RemoteDeskCore
@testable import RemoteDeskAgentLib

// MARK: - Test Doubles

final class RecordingCommandRunner: ShellCommandRunning, @unchecked Sendable {
    struct Invocation: Equatable, Sendable {
        let executablePath: String
        let arguments: [String]
    }

    private let lock = NSLock()
    private var _invocations: [Invocation] = []
    private let handler: @Sendable (String, [String]) -> CommandExecutionResult

    var invocations: [Invocation] {
        lock.lock()
        defer { lock.unlock() }
        return _invocations
    }

    init(handler: @escaping @Sendable (String, [String]) -> CommandExecutionResult = { _, _ in
        CommandExecutionResult(exitCode: 0, stdout: "", stderr: "")
    }) {
        self.handler = handler
    }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?,
        timeoutSeconds: TimeInterval
    ) -> CommandExecutionResult {
        lock.lock()
        _invocations.append(Invocation(executablePath: executablePath, arguments: arguments))
        lock.unlock()
        return handler(executablePath, arguments)
    }
}

final class MockDisplayBackend: DisplayBackendProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var currentMode: DisplayModeInfo
    private let supportedModes: [DisplayModeInfo]
    private var appliedHistory: [DisplayModeInfo] = []
    var shouldFailApply = false

    init(current: DisplayModeInfo, supported: [DisplayModeInfo]) {
        self.currentMode = current
        self.supportedModes = supported
    }

    var history: [DisplayModeInfo] {
        lock.lock()
        defer { lock.unlock() }
        return appliedHistory
    }

    func queryCurrentAndSupportedModes() -> (current: DisplayModeInfo, supported: [DisplayModeInfo])? {
        lock.lock()
        defer { lock.unlock() }
        return (currentMode, supportedModes)
    }

    func applyMode(_ target: DisplayModeInfo) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if shouldFailApply { return false }
        currentMode = target
        appliedHistory.append(target)
        return true
    }
}

final class InMemoryClipboardBackend: ClipboardBackendProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var content: MacClipboardContent = .empty

    func read() -> MacClipboardContent {
        lock.lock()
        defer { lock.unlock() }
        return content
    }

    func writeText(_ text: String) -> Bool {
        lock.lock()
        content = .text(text)
        lock.unlock()
        return true
    }

    func writePngImage(_ data: Data) -> Bool {
        lock.lock()
        content = .pngImage(data)
        lock.unlock()
        return true
    }
}

// MARK: - Tests

final class MacHostSystemOperationsTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteDeskAgentHostTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testGpuEncoderProbeReportsVideoToolbox() {
        let ops = MacHostSystemOperations(
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: MockDisplayBackend(
                current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60),
                supported: []
            ),
            commandRunner: RecordingCommandRunner(),
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
            displayRestoreStateURL: tempDir.appendingPathComponent("display.json")
        )

        let encoders = ops.detectGpuEncoders()
        XCTAssertFalse(encoders.isEmpty)
        for enc in encoders {
            XCTAssertFalse(enc.adapterName.isEmpty)
            XCTAssertFalse(enc.vendor.isEmpty)
            XCTAssertTrue(enc.encoderName.contains("VideoToolbox"), "Expected VideoToolbox encoder, got \(enc.encoderName)")
        }

        XCTAssertEqual(MacHostSystemOperations.classifyGpuVendor(name: "Apple M3 Max", hasUnifiedMemory: true), "Apple")
        XCTAssertEqual(MacHostSystemOperations.classifyGpuVendor(name: "AMD Radeon Pro 5500M", hasUnifiedMemory: false), "AMD")
        XCTAssertEqual(MacHostSystemOperations.classifyGpuVendor(name: "Intel Iris Plus Graphics", hasUnifiedMemory: false), "Intel")
    }

    func testPermissionProbeAndDeepLinkURLs() {
        let report = MacHostSystemOperations.buildPermissionReport()
        XCTAssertTrue(report.screenRecordingSettingsUrl.contains("Privacy_ScreenCapture"))
        XCTAssertTrue(report.accessibilitySettingsUrl.contains("Privacy_Accessibility"))
        XCTAssertTrue(report.localNetworkSettingsUrl.contains("Privacy_LocalNetwork"))
        XCTAssertFalse(report.guidance.isEmpty)

        XCTAssertEqual(MacPrivacySettingsURLs.screenRecording.scheme, "x-apple.systempreferences")
        XCTAssertEqual(MacPrivacySettingsURLs.accessibility.scheme, "x-apple.systempreferences")
        XCTAssertEqual(MacPrivacySettingsURLs.localNetwork.scheme, "x-apple.systempreferences")
    }

    func testLiveCoreGraphicsDisplayEnumerationDoesNotCrash() {
        let backend = MacCoreGraphicsDisplayBackend()
        if let snapshot = backend.queryCurrentAndSupportedModes() {
            XCTAssertGreaterThan(snapshot.current.width, 0)
            XCTAssertGreaterThan(snapshot.current.height, 0)
            XCTAssertGreaterThan(snapshot.current.refreshRate, 0)
            XCTAssertFalse(snapshot.supported.isEmpty)
        }
    }

    func testDisplayApplyPersistAndRestoreRoundtrip() async throws {
        let restoreURL = tempDir.appendingPathComponent("display-restore.json")
        let initial = DisplayModeInfo(width: 2560, height: 1440, refreshRate: 60)
        let target = DisplayModeInfo(width: 1920, height: 1080, refreshRate: 120)
        let backend = MockDisplayBackend(
            current: initial,
            supported: [initial, target, DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60)]
        )

        let ops = MacHostSystemOperations(
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: backend,
            commandRunner: RecordingCommandRunner(),
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
            displayRestoreStateURL: restoreURL
        )

        let stateBefore = await ops.getDisplayState()
        XCTAssertEqual(stateBefore.current, initial)
        XCTAssertFalse(stateBefore.overrideActive)

        let applyRes = await ops.applyDisplayMode(AgentDisplayApplyRequestDto(width: 1920, height: 1080, refreshRate: 120))
        XCTAssertTrue(applyRes.ok)
        XCTAssertTrue(applyRes.changed)
        XCTAssertEqual(applyRes.applied, target)
        XCTAssertEqual(applyRes.original, initial)
        XCTAssertTrue(FileManager.default.fileExists(atPath: restoreURL.path))

        // Applying identical mode is a clean no-op
        let noopRes = await ops.applyDisplayMode(AgentDisplayApplyRequestDto(width: 1920, height: 1080, refreshRate: 120))
        XCTAssertTrue(noopRes.ok)
        XCTAssertFalse(noopRes.changed)

        // Simulate restart: new MacHostSystemOperations instance reloads persisted original mode
        let reloadedOps = MacHostSystemOperations(
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: backend,
            commandRunner: RecordingCommandRunner(),
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
            displayRestoreStateURL: restoreURL
        )
        let stateAfterReload = await reloadedOps.getDisplayState()
        XCTAssertTrue(stateAfterReload.overrideActive)
        XCTAssertEqual(stateAfterReload.original, initial)

        let restoreRes = await reloadedOps.restoreDisplayMode()
        XCTAssertTrue(restoreRes.ok)
        XCTAssertTrue(restoreRes.changed)
        XCTAssertEqual(restoreRes.applied, initial)
        XCTAssertFalse(FileManager.default.fileExists(atPath: restoreURL.path))
    }

    func testClipboardTextAndPngRoundtripWithUniquePasteboard() async throws {
        // Use an isolated named NSPasteboard so tests exercise AppKit NSPasteboard without clobbering user clipboard.
        let uniquePB = NSPasteboard.withUniqueName()
        defer { uniquePB.releaseGlobally() }

        let ops = MacHostSystemOperations(
            clipboardBackend: MacPasteboardBackend(pasteboardName: uniquePB.name),
            displayBackend: MockDisplayBackend(current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60), supported: []),
            commandRunner: RecordingCommandRunner(),
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
            displayRestoreStateURL: tempDir.appendingPathComponent("display.json")
        )

        // 1. UTF-8 text roundtrip
        let textRes = await ops.setClipboard(AgentClipboardSetRequestDto(kind: "text", text: "Hello RemoteDesk 你好世界"))
        XCTAssertTrue(textRes.ok)
        XCTAssertNotNil(textRes.sha256)

        let readText = await ops.getClipboard()
        XCTAssertEqual(readText.kind, "text")
        XCTAssertEqual(readText.text, "Hello RemoteDesk 你好世界")
        XCTAssertEqual(readText.sha256, textRes.sha256)
        XCTAssertGreaterThan(readText.sequence, 0)

        // 2. PNG image roundtrip (minimal valid 1x1 PNG bytes)
        let pngData = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])

        let imgRes = await ops.setClipboard(AgentClipboardSetRequestDto(kind: "image", imageBase64: pngData.base64EncodedString()))
        XCTAssertTrue(imgRes.ok)
        XCTAssertEqual(imgRes.sha256, MacHostSystemOperations.computeClipboardSha256(kind: "image", payloadBytes: pngData))

        let readImg = await ops.getClipboard()
        XCTAssertEqual(readImg.kind, "image")
        XCTAssertEqual(readImg.imageBase64, pngData.base64EncodedString())
        XCTAssertEqual(readImg.sha256, imgRes.sha256)

        // 3. Reject invalid PNG signature
        let badPng = await ops.setClipboard(AgentClipboardSetRequestDto(kind: "image", imageBase64: Data("not a png".utf8).base64EncodedString()))
        XCTAssertFalse(badPng.ok)
        XCTAssertEqual(badPng.error, "INVALID_PNG")

        // 4. Reject oversized text (> 1 MB)
        let hugeText = String(repeating: "A", count: MacHostSystemOperations.maxClipboardTextBytes + 16)
        let hugeRes = await ops.setClipboard(AgentClipboardSetRequestDto(kind: "text", text: hugeText))
        XCTAssertFalse(hugeRes.ok)
        XCTAssertEqual(hugeRes.error, "CLIPBOARD_TOO_LARGE")
    }

    func testSafeMockedPowerActions() async throws {
        // 1. Lock succeeds with CGSession -suspend
        let lockRunner = RecordingCommandRunner()
        let ops = MacHostSystemOperations(
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: MockDisplayBackend(current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60), supported: []),
            commandRunner: lockRunner,
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
            displayRestoreStateURL: tempDir.appendingPathComponent("display.json"),
            powerActionDelaySeconds: 2.0,
            isRootProvider: { true }
        )

        let lockRes = await ops.executePowerAction("lock")
        XCTAssertTrue(lockRes.ok)
        XCTAssertEqual(lockRunner.invocations.count, 1)
        XCTAssertTrue(lockRunner.invocations[0].executablePath.hasSuffix("CGSession"))
        XCTAssertEqual(lockRunner.invocations[0].arguments, ["-suspend"])

        // 2. Lock falls back to pmset displaysleepnow when CGSession fails
        let fallbackRunner = RecordingCommandRunner { exe, _ in
            if exe.hasSuffix("CGSession") {
                return CommandExecutionResult(exitCode: 1, stderr: "not available")
            }
            return CommandExecutionResult(exitCode: 0)
        }
        let fallbackOps = MacHostSystemOperations(
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: MockDisplayBackend(current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60), supported: []),
            commandRunner: fallbackRunner,
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
            displayRestoreStateURL: tempDir.appendingPathComponent("display.json")
        )
        let lockFb = await fallbackOps.executePowerAction("lock")
        XCTAssertTrue(lockFb.ok)
        XCTAssertEqual(fallbackRunner.invocations.count, 2)
        XCTAssertEqual(fallbackRunner.invocations[1].executablePath, "/usr/bin/pmset")
        XCTAssertEqual(fallbackRunner.invocations[1].arguments, ["displaysleepnow"])

        // 3. Restart scheduled then cancelled before execution
        let cancelRunner = RecordingCommandRunner()
        let cancelOps = MacHostSystemOperations(
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: MockDisplayBackend(current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60), supported: []),
            commandRunner: cancelRunner,
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
            displayRestoreStateURL: tempDir.appendingPathComponent("display.json"),
            powerActionDelaySeconds: 3.0,
            isRootProvider: { true }
        )
        let restartRes = await cancelOps.executePowerAction("restart")
        XCTAssertTrue(restartRes.ok)
        XCTAssertTrue(cancelOps.hasPendingPowerAction)

        let cancelRes = await cancelOps.executePowerAction("cancel_shutdown")
        XCTAssertTrue(cancelRes.ok)
        XCTAssertFalse(cancelOps.hasPendingPowerAction)
        XCTAssertTrue(cancelRunner.invocations.isEmpty)

        // 4. Fast mocked shutdown executes /sbin/shutdown -h now when root
        let fastRunner = RecordingCommandRunner()
        let fastOps = MacHostSystemOperations(
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: MockDisplayBackend(current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60), supported: []),
            commandRunner: fastRunner,
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
            displayRestoreStateURL: tempDir.appendingPathComponent("display.json"),
            powerActionDelaySeconds: 0.05,
            isRootProvider: { true }
        )
        let shutdownRes = await fastOps.executePowerAction("shutdown")
        XCTAssertTrue(shutdownRes.ok)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(fastRunner.invocations.count, 1)
        XCTAssertEqual(fastRunner.invocations[0].executablePath, "/sbin/shutdown")
        XCTAssertEqual(fastRunner.invocations[0].arguments, ["-h", "now"])

        // 5. Invalid power action rejected
        let invalidRes = await fastOps.executePowerAction("self_destruct")
        XCTAssertFalse(invalidRes.ok)
        XCTAssertEqual(invalidRes.error, "INVALID_POWER_ACTION")
    }

    func testPrivacyCurtainStateAndEmergencyDismissShortcuts() async {
        final class FlagBox: @unchecked Sendable {
            var dismissed = false
        }
        let flag = FlagBox()
        let curtain = MacPrivacyCurtainController(headlessMode: true) {
            flag.dismissed = true
        }

        XCTAssertFalse(curtain.isEnabled)
        let onRes = await curtain.setEnabled(true)
        XCTAssertTrue(onRes.ok)
        XCTAssertTrue(onRes.enabled)
        XCTAssertTrue(curtain.isEnabled)

        // Emergency shortcut detection: Ctrl+Alt+End and Cmd+Ctrl+Option+Esc
        XCTAssertTrue(MacPrivacyCurtainController.isEmergencyDismissShortcut(
            keyCode: MacPrivacyCurtainController.endKeyCode,
            modifierFlags: [.control, .option]
        ))
        XCTAssertTrue(MacPrivacyCurtainController.isEmergencyDismissShortcut(
            keyCode: MacPrivacyCurtainController.escapeKeyCode,
            modifierFlags: [.command, .control, .option]
        ))
        XCTAssertFalse(MacPrivacyCurtainController.isEmergencyDismissShortcut(
            keyCode: MacPrivacyCurtainController.endKeyCode,
            modifierFlags: [.command]
        ))
        XCTAssertFalse(MacPrivacyCurtainController.isEmergencyDismissShortcut(
            keyCode: 0,
            modifierFlags: [.control, .option]
        ))

        curtain.triggerEmergencyDismiss()
        XCTAssertFalse(curtain.isEnabled)
        XCTAssertTrue(flag.dismissed)

        let ops = MacHostSystemOperations(
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: MockDisplayBackend(current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60), supported: []),
            commandRunner: RecordingCommandRunner(),
            privacyCurtain: curtain,
            uploadDirectoryOverride: tempDir.appendingPathComponent("uploads"),
            displayRestoreStateURL: tempDir.appendingPathComponent("display.json")
        )
        _ = await ops.setPrivacyScreen(enabled: true)
        XCTAssertTrue(ops.isPrivacyCurtainEnabled)
        await ops.cleanupOnStop()
        XCTAssertFalse(ops.isPrivacyCurtainEnabled)
    }

    func testUploadDirectoryAutoCreated() async {
        let uploadDir = tempDir.appendingPathComponent("Downloads/RemoteDesk", isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: uploadDir.path))

        let ops = MacHostSystemOperations(
            clipboardBackend: InMemoryClipboardBackend(),
            displayBackend: MockDisplayBackend(current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60), supported: []),
            commandRunner: RecordingCommandRunner(),
            privacyCurtain: MacPrivacyCurtainController(headlessMode: true),
            uploadDirectoryOverride: uploadDir,
            displayRestoreStateURL: tempDir.appendingPathComponent("display.json")
        )

        let resolved = await ops.resolveUploadDirectory()
        XCTAssertEqual(resolved.standardizedFileURL, uploadDir.standardizedFileURL)
        var isDir: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir))
        XCTAssertTrue(isDir.boolValue)
    }
}
