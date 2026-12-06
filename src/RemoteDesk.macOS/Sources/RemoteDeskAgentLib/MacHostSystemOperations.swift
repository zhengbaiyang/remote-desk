import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import CoreMedia
import CryptoKit
import Metal
import VideoToolbox
import Darwin
import RemoteDeskCore

// MARK: - Injectable Command Runner

public struct CommandExecutionResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool

    public var succeeded: Bool {
        !timedOut && exitCode == 0
    }

    public init(exitCode: Int32, stdout: String = "", stderr: String = "", timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

public protocol ShellCommandRunning: Sendable {
    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]?,
        timeoutSeconds: TimeInterval
    ) -> CommandExecutionResult
}

public extension ShellCommandRunning {
    func run(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval = 10.0
    ) -> CommandExecutionResult {
        run(executablePath: executablePath, arguments: arguments, environment: nil, timeoutSeconds: timeoutSeconds)
    }
}

public final class ProcessCommandRunner: ShellCommandRunning, @unchecked Sendable {
    public init() {}

    public func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeoutSeconds: TimeInterval = 10.0
    ) -> CommandExecutionResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        if let environment {
            var merged = ProcessInfo.processInfo.environment
            for (k, v) in environment {
                merged[k] = v
            }
            process.environment = merged
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutAccumulator = LockedDataBuffer()
        let stderrAccumulator = LockedDataBuffer()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                stdoutAccumulator.append(chunk)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                stderrAccumulator.append(chunk)
            }
        }

        let finishedSemaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            finishedSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            return CommandExecutionResult(exitCode: -1, stdout: "", stderr: error.localizedDescription, timedOut: false)
        }

        let waitResult = finishedSemaphore.wait(timeout: .now() + max(0.1, timeoutSeconds))
        let timedOut = waitResult == .timedOut
        if timedOut && process.isRunning {
            process.terminate()
            _ = finishedSemaphore.wait(timeout: .now() + 1.0)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }

        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil

        if let remainingOut = try? stdoutPipe.fileHandleForReading.readToEnd(), !remainingOut.isEmpty {
            stdoutAccumulator.append(remainingOut)
        }
        if let remainingErr = try? stderrPipe.fileHandleForReading.readToEnd(), !remainingErr.isEmpty {
            stderrAccumulator.append(remainingErr)
        }

        let stdout = String(data: stdoutAccumulator.snapshot(), encoding: .utf8) ?? ""
        let stderr = String(data: stderrAccumulator.snapshot(), encoding: .utf8) ?? ""
        let code: Int32 = timedOut ? -1 : process.terminationStatus
        return CommandExecutionResult(exitCode: code, stdout: stdout, stderr: stderr, timedOut: timedOut)
    }
}

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

// MARK: - macOS Privacy Settings Deep Links & Permission Report

public enum MacPrivacySettingsURLs {
    public static let screenRecording = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    public static let accessibility = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    public static let localNetwork = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!
    public static let fullDiskAccess = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
}

public struct MacPermissionReport: Codable, Equatable, Sendable {
    public var status: MacPermissionStatus
    public var screenRecordingSettingsUrl: String
    public var accessibilitySettingsUrl: String
    public var localNetworkSettingsUrl: String
    public var guidance: [String]

    public init(
        status: MacPermissionStatus,
        screenRecordingSettingsUrl: String = MacPrivacySettingsURLs.screenRecording.absoluteString,
        accessibilitySettingsUrl: String = MacPrivacySettingsURLs.accessibility.absoluteString,
        localNetworkSettingsUrl: String = MacPrivacySettingsURLs.localNetwork.absoluteString,
        guidance: [String]
    ) {
        self.status = status
        self.screenRecordingSettingsUrl = screenRecordingSettingsUrl
        self.accessibilitySettingsUrl = accessibilitySettingsUrl
        self.localNetworkSettingsUrl = localNetworkSettingsUrl
        self.guidance = guidance
    }
}

// MARK: - Clipboard Backend

public enum MacClipboardContent: Equatable, Sendable {
    case empty
    case text(String)
    case pngImage(Data)
}

public protocol ClipboardBackendProtocol: Sendable {
    func read() -> MacClipboardContent
    func writeText(_ text: String) -> Bool
    func writePngImage(_ data: Data) -> Bool
}

public final class MacPasteboardBackend: ClipboardBackendProtocol, @unchecked Sendable {
    private let pasteboardName: NSPasteboard.Name?
    private let lock = NSLock()

    public init(pasteboardName: NSPasteboard.Name? = nil) {
        self.pasteboardName = pasteboardName
    }

    private func resolvePasteboard() -> NSPasteboard {
        if let pasteboardName {
            return NSPasteboard(name: pasteboardName)
        }
        return NSPasteboard.general
    }

    public func read() -> MacClipboardContent {
        lock.lock()
        defer { lock.unlock() }

        let pb = resolvePasteboard()
        if let pngData = pb.data(forType: .png), !pngData.isEmpty {
            return .pngImage(pngData)
        }

        if let tiffData = pb.data(forType: .tiff), !tiffData.isEmpty,
           let rep = NSBitmapImageRep(data: tiffData),
           let pngData = rep.representation(using: .png, properties: [:]),
           !pngData.isEmpty {
            return .pngImage(pngData)
        }

        if let text = pb.string(forType: .string), !text.isEmpty {
            return .text(text)
        }

        return .empty
    }

    public func writeText(_ text: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let pb = resolvePasteboard()
        pb.clearContents()
        return pb.setString(text, forType: .string)
    }

    public func writePngImage(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let pb = resolvePasteboard()
        pb.clearContents()
        return pb.setData(data, forType: .png)
    }
}

// MARK: - Display Backend

public protocol DisplayBackendProtocol: Sendable {
    func queryCurrentAndSupportedModes() -> (current: DisplayModeInfo, supported: [DisplayModeInfo])?
    func applyMode(_ target: DisplayModeInfo) -> Bool
}

public final class MacCoreGraphicsDisplayBackend: DisplayBackendProtocol, @unchecked Sendable {
    public init() {}

    public func queryCurrentAndSupportedModes() -> (current: DisplayModeInfo, supported: [DisplayModeInfo])? {
        let displayId = CGMainDisplayID()
        guard displayId != kCGNullDirectDisplay else { return nil }

        guard let currentCG = CGDisplayCopyDisplayMode(displayId) else {
            let w = Int(CGDisplayPixelsWide(displayId))
            let h = Int(CGDisplayPixelsHigh(displayId))
            guard w > 0, h > 0 else { return nil }
            let fallback = DisplayModeInfo(width: w, height: h, refreshRate: 60)
            return (fallback, [fallback])
        }

        let current = Self.convertMode(currentCG)
        let options: CFDictionary = [
            kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any,
        ] as CFDictionary

        var seen = Set<String>()
        var supported: [DisplayModeInfo] = []

        if let rawModes = CGDisplayCopyAllDisplayModes(displayId, options) as? [CGDisplayMode] {
            for mode in rawModes {
                guard mode.isUsableForDesktopGUI() else { continue }
                let info = Self.convertMode(mode)
                guard info.width > 0, info.height > 0, info.refreshRate > 0 else { continue }
                let key = "\(info.width)x\(info.height)@\(info.refreshRate)"
                if seen.insert(key).inserted {
                    supported.append(info)
                }
            }
        }

        let curKey = "\(current.width)x\(current.height)@\(current.refreshRate)"
        if seen.insert(curKey).inserted {
            supported.append(current)
        }

        supported.sort { lhs, rhs in
            let areaL = Int64(lhs.width) * Int64(lhs.height)
            let areaR = Int64(rhs.width) * Int64(rhs.height)
            if areaL != areaR { return areaL > areaR }
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            return lhs.refreshRate > rhs.refreshRate
        }

        return (current, supported)
    }

    public func applyMode(_ target: DisplayModeInfo) -> Bool {
        let displayId = CGMainDisplayID()
        guard displayId != kCGNullDirectDisplay else { return false }

        let options: CFDictionary = [
            kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any,
        ] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayId, options) as? [CGDisplayMode] else {
            return false
        }

        let matching = rawModes.filter { mode in
            guard mode.isUsableForDesktopGUI() else { return false }
            let info = Self.convertMode(mode)
            return info.width == target.width && info.height == target.height && info.refreshRate == target.refreshRate
        }

        let fallbackSameResolution = rawModes
            .filter { mode in
                mode.isUsableForDesktopGUI() && mode.width == target.width && mode.height == target.height
            }
            .min { lhs, rhs in
                let dL = abs(Self.convertMode(lhs).refreshRate - target.refreshRate)
                let dR = abs(Self.convertMode(rhs).refreshRate - target.refreshRate)
                if dL != dR { return dL < dR }
                return lhs.pixelWidth > rhs.pixelWidth
            }

        // Prefer HiDPI / highest pixel width matching logical resolution if multiple modes exist.
        guard let chosen = matching.max(by: { $0.pixelWidth < $1.pixelWidth }) ?? fallbackSameResolution else {
            return false
        }

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            return false
        }

        let cfgStatus = CGConfigureDisplayWithDisplayMode(config, displayId, chosen, nil)
        guard cfgStatus == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }

        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    private static func convertMode(_ mode: CGDisplayMode) -> DisplayModeInfo {
        let rawRefresh = mode.refreshRate
        let hz = rawRefresh > 1.0 ? Int(rawRefresh.rounded()) : 60
        return DisplayModeInfo(width: mode.width, height: mode.height, refreshRate: max(1, hz))
    }
}

// MARK: - Privacy Curtain Controller

/// Covers all physical displays with black `NSWindow`s having `sharingType = .none` so that
/// Sunshine screen capture continues streaming the live desktop while local onlookers see black.
/// Emergency local dismiss shortcuts: `Ctrl+Alt+End` (Windows parity) or `Cmd+Ctrl+Option+Esc`.
public final class MacPrivacyCurtainController: @unchecked Sendable {
    public static let endKeyCode: UInt16 = 119    // kVK_End
    public static let escapeKeyCode: UInt16 = 53  // kVK_Escape

    private let lock = NSLock()
    private let headlessMode: Bool
    private let onEmergencyDismiss: (@Sendable () -> Void)?
    private var _isEnabled = false
    private var curtainWindows: [NSWindow] = []
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?

    public var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isEnabled
    }

    public var activeWindowCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return curtainWindows.count
    }

    public init(
        headlessMode: Bool? = nil,
        onEmergencyDismiss: (@Sendable () -> Void)? = nil
    ) {
        if let headlessMode {
            self.headlessMode = headlessMode
        } else {
            self.headlessMode = Self.detectHeadlessEnvironment()
        }
        self.onEmergencyDismiss = onEmergencyDismiss
    }

    deinit {
        disableSync()
    }

    /// Returns `true` when the key event matches `Ctrl+Alt+End` or `Cmd+Ctrl+Option+Esc`.
    public static func isEmergencyDismissShortcut(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        let relevant = modifierFlags.intersection([.control, .option, .command, .shift])
        if keyCode == endKeyCode && relevant == [.control, .option] {
            return true
        }
        if keyCode == escapeKeyCode && relevant == [.command, .control, .option] {
            return true
        }
        return false
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) async -> AgentPrivacyResultDto {
        if enabled {
            return await enable()
        } else {
            return await disable()
        }
    }

    public func enable() async -> AgentPrivacyResultDto {
        if headlessMode {
            lock.withLock {
                _isEnabled = true
            }
            return AgentPrivacyResultDto(
                ok: true,
                enabled: true,
                error: nil,
                message: "已开启防窥黑屏（支持 Ctrl+Alt+End 或 Cmd+Ctrl+Option+Esc 紧急退出）。"
            )
        }

        let createdCount: Int = await MainActor.run {
            self.tearDownWindowsOnMainActor()
            let screens = NSScreen.screens
            guard !screens.isEmpty else {
                return 0
            }

            var windows: [NSWindow] = []
            for screen in screens {
                let window = NSWindow(
                    contentRect: screen.frame,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false,
                    screen: screen
                )
                window.setFrame(screen.frame, display: true)
                window.backgroundColor = .black
                window.isOpaque = true
                window.hasShadow = false
                window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                // Exclude from screen capture (Sunshine continues capturing desktop below).
                window.sharingType = .none
                // Let injected remote input pass through to underlying desktop windows.
                window.ignoresMouseEvents = true
                window.isReleasedWhenClosed = false
                window.orderFrontRegardless()
                windows.append(window)
            }

            self.lock.lock()
            self.curtainWindows = windows
            self._isEnabled = true
            self.lock.unlock()

            self.installEmergencyDismissMonitorsOnMainActor()
            return windows.count
        }

        guard createdCount > 0 else {
            return AgentPrivacyResultDto(
                ok: false,
                enabled: false,
                error: "NO_ACTIVE_DISPLAY",
                message: "当前未检测到可用图形显示器，无法开启防窥黑屏。"
            )
        }

        return AgentPrivacyResultDto(
            ok: true,
            enabled: true,
            error: nil,
            message: "已开启防窥黑屏（覆盖 \(createdCount) 块屏幕，按 Ctrl+Alt+End 或 Cmd+Ctrl+Option+Esc 可本地紧急解除）。"
        )
    }

    public func disable() async -> AgentPrivacyResultDto {
        if headlessMode {
            lock.withLock {
                _isEnabled = false
            }
            return AgentPrivacyResultDto(ok: true, enabled: false, error: nil, message: "已关闭防窥黑屏。")
        }

        await MainActor.run {
            self.tearDownWindowsOnMainActor()
        }
        return AgentPrivacyResultDto(ok: true, enabled: false, error: nil, message: "已关闭防窥黑屏。")
    }

    public func triggerEmergencyDismiss() {
        let wasEnabled: Bool
        lock.lock()
        wasEnabled = _isEnabled
        lock.unlock()
        guard wasEnabled else { return }

        disableSync()
        onEmergencyDismiss?()
    }

    public func disableSync() {
        if headlessMode {
            lock.lock()
            _isEnabled = false
            lock.unlock()
            return
        }

        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.tearDownWindowsOnMainActor()
            }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    self.tearDownWindowsOnMainActor()
                }
            }
        }
    }

    @MainActor
    private func installEmergencyDismissMonitorsOnMainActor() {
        removeMonitorsOnMainActor()

        let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if Self.isEmergencyDismissShortcut(keyCode: event.keyCode, modifierFlags: event.modifierFlags) {
                self?.triggerEmergencyDismiss()
            }
        }
        let localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if Self.isEmergencyDismissShortcut(keyCode: event.keyCode, modifierFlags: event.modifierFlags) {
                self?.triggerEmergencyDismiss()
                return nil
            }
            return event
        }

        lock.lock()
        self.globalKeyMonitor = globalMonitor
        self.localKeyMonitor = localMonitor
        lock.unlock()
    }

    @MainActor
    private func removeMonitorsOnMainActor() {
        lock.lock()
        let globalMon = globalKeyMonitor
        let localMon = localKeyMonitor
        globalKeyMonitor = nil
        localKeyMonitor = nil
        lock.unlock()

        if let globalMon {
            NSEvent.removeMonitor(globalMon)
        }
        if let localMon {
            NSEvent.removeMonitor(localMon)
        }
    }

    @MainActor
    private func tearDownWindowsOnMainActor() {
        removeMonitorsOnMainActor()

        lock.lock()
        let windows = curtainWindows
        curtainWindows = []
        _isEnabled = false
        lock.unlock()

        for window in windows {
            window.orderOut(nil)
            window.close()
        }
    }

    private static func detectHeadlessEnvironment() -> Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["XCTestBundlePath"] != nil {
            return true
        }
        if let raw = env["REMOTEDESK_HEADLESS"]?.lowercased(), raw == "1" || raw == "true" {
            return true
        }
        // Running as root LaunchDaemon outside Aqua session cannot instantiate AppKit windows directly.
        if AgentIpcConstants.isRoot() && NSApp == nil {
            return true
        }
        return false
    }
}

// MARK: - MacHostSystemOperations

public final class MacHostSystemOperations: HostSystemOperationsProtocol, @unchecked Sendable {
    public static let maxClipboardTextLength = 1_000_000
    public static let maxClipboardTextBytes = 1024 * 1024
    public static let maxClipboardImagePngBytes = 8 * 1024 * 1024
    public static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    private static let cgSessionPath = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
    private static let pmsetPath = "/usr/bin/pmset"
    private static let shutdownPath = "/sbin/shutdown"
    private static let osascriptPath = "/usr/bin/osascript"
    private static let statPath = "/usr/bin/stat"

    private let isSystemService: Bool
    private let clipboardBackend: ClipboardBackendProtocol
    private let displayBackend: DisplayBackendProtocol
    private let commandRunner: ShellCommandRunning
    private let privacyCurtain: MacPrivacyCurtainController
    private let uploadDirectoryOverride: URL?
    private let displayRestoreStateURL: URL
    private let sessionBridgeSocketOverride: String?
    private let powerActionDelaySeconds: TimeInterval
    private let isRootProvider: @Sendable () -> Bool
    private let logger: (@Sendable (String) -> Void)?
    private let ipcClient = AgentIpcClient()

    private let clipboardLock = NSLock()
    private var clipboardSequence: Int64 = 0
    private var lastClipboardSha256: String?

    private let displayLock = NSLock()
    private var displayOverrideActive = false
    private var originalDisplayMode: DisplayModeInfo?

    private let powerLock = NSLock()
    private var pendingPowerTask: Task<Void, Never>?
    private var pendingPowerAction: String?

    public init(
        isSystemService: Bool = false,
        clipboardBackend: ClipboardBackendProtocol = MacPasteboardBackend(),
        displayBackend: DisplayBackendProtocol = MacCoreGraphicsDisplayBackend(),
        commandRunner: ShellCommandRunning = ProcessCommandRunner(),
        privacyCurtain: MacPrivacyCurtainController? = nil,
        uploadDirectoryOverride: URL? = nil,
        displayRestoreStateURL: URL? = nil,
        sessionBridgeSocketOverride: String? = nil,
        powerActionDelaySeconds: TimeInterval = 5.0,
        isRootProvider: @escaping @Sendable () -> Bool = { AgentIpcConstants.isRoot() },
        logger: (@Sendable (String) -> Void)? = nil
    ) {
        self.isSystemService = isSystemService
        self.clipboardBackend = clipboardBackend
        self.displayBackend = displayBackend
        self.commandRunner = commandRunner
        self.privacyCurtain = privacyCurtain ?? MacPrivacyCurtainController()
        self.uploadDirectoryOverride = uploadDirectoryOverride
        self.displayRestoreStateURL = displayRestoreStateURL
            ?? AgentIpcConstants.getDataDirectory(isSystemService: isSystemService)
                .appendingPathComponent("display-restore.json")
        self.sessionBridgeSocketOverride = sessionBridgeSocketOverride
        self.powerActionDelaySeconds = max(0.0, powerActionDelaySeconds)
        self.isRootProvider = isRootProvider
        self.logger = logger

        loadPersistedDisplayRestoreState()
    }

    deinit {
        cancelPendingPowerTask()
        privacyCurtain.disableSync()
    }

    public var isPrivacyCurtainEnabled: Bool {
        privacyCurtain.isEnabled
    }

    public var hasPendingPowerAction: Bool {
        powerLock.lock()
        defer { powerLock.unlock() }
        return pendingPowerTask != nil
    }

    // MARK: - Clipboard

    public func getClipboard() async -> AgentClipboardDto {
        if isSystemService, let bridged: AgentClipboardDto = await forwardToSessionBridge(command: "clipboard_get") {
            return bridged
        }

        switch clipboardBackend.read() {
        case .pngImage(let data):
            guard !data.isEmpty, data.count <= Self.maxClipboardImagePngBytes, Self.isPngSignature(data) else {
                return currentEmptyClipboardDto()
            }
            return recordClipboardImage(data)

        case .text(let text):
            let utf8 = Data(text.utf8)
            guard !utf8.isEmpty, utf8.count <= Self.maxClipboardTextBytes, text.count <= Self.maxClipboardTextLength else {
                return currentEmptyClipboardDto()
            }
            return recordClipboardText(text, utf8Data: utf8)

        case .empty:
            return currentEmptyClipboardDto()
        }
    }

    public func setClipboard(_ request: AgentClipboardSetRequestDto) async -> AgentClipboardSetResponseDto {
        if isSystemService,
           let payloadData = try? JSONEncoder().encode(request),
           let payloadJson = String(data: payloadData, encoding: .utf8),
           let bridged: AgentClipboardSetResponseDto = await forwardToSessionBridge(command: "clipboard_set", payloadJson: payloadJson) {
            return bridged
        }

        let kind = request.kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch kind {
        case "text":
            guard let text = request.text else {
                return AgentClipboardSetResponseDto(ok: false, error: "INVALID_CLIPBOARD", message: "剪贴板文本内容为空。")
            }
            let utf8 = Data(text.utf8)
            guard utf8.count <= Self.maxClipboardTextBytes, text.count <= Self.maxClipboardTextLength else {
                return AgentClipboardSetResponseDto(ok: false, error: "CLIPBOARD_TOO_LARGE", message: "剪贴板文本超过 1 MB 上限。")
            }
            guard clipboardBackend.writeText(text) else {
                return AgentClipboardSetResponseDto(ok: false, error: "CLIPBOARD_WRITE_FAILED", message: "写入 macOS 剪贴板失败。")
            }
            let sha = Self.computeClipboardSha256(kind: "text", payloadBytes: utf8)
            recordWrittenHash(sha)
            return AgentClipboardSetResponseDto(ok: true, sha256: sha, error: nil, message: "已同步剪贴板文本。")

        case "image":
            guard let b64 = request.imageBase64?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !b64.isEmpty,
                  let imageData = Data(base64Encoded: b64) else {
                return AgentClipboardSetResponseDto(ok: false, error: "INVALID_IMAGE", message: "剪贴板图片 Base64 数据无效。")
            }
            guard imageData.count <= Self.maxClipboardImagePngBytes else {
                return AgentClipboardSetResponseDto(ok: false, error: "CLIPBOARD_TOO_LARGE", message: "剪贴板图片超过 8 MB 上限。")
            }
            guard Self.isPngSignature(imageData) else {
                return AgentClipboardSetResponseDto(ok: false, error: "INVALID_PNG", message: "剪贴板图片必须为有效的 PNG 格式。")
            }
            guard clipboardBackend.writePngImage(imageData) else {
                return AgentClipboardSetResponseDto(ok: false, error: "CLIPBOARD_WRITE_FAILED", message: "写入 macOS 图片剪贴板失败。")
            }
            let sha = Self.computeClipboardSha256(kind: "image", payloadBytes: imageData)
            recordWrittenHash(sha)
            return AgentClipboardSetResponseDto(ok: true, sha256: sha, error: nil, message: "已同步剪贴板图片。")

        default:
            return AgentClipboardSetResponseDto(ok: false, error: "INVALID_CLIPBOARD", message: "不支持的剪贴板类型：\(request.kind)")
        }
    }

    public static func computeClipboardSha256(kind: String, payloadBytes: Data) -> String {
        var combined = Data((kind + ":").utf8)
        combined.append(payloadBytes)
        return CryptoHexHelpers.sha256Hex(combined)
    }

    public static func isPngSignature(_ data: Data) -> Bool {
        guard data.count >= pngSignature.count else { return false }
        return data.prefix(pngSignature.count).elementsEqual(pngSignature)
    }

    // MARK: - File Upload Receive Directory

    public func resolveUploadDirectory() async -> URL {
        if let override = uploadDirectoryOverride {
            try? FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
            return override
        }

        if isSystemService {
            if let bridgedPath: String = await forwardToSessionBridge(command: "get_upload_dir"),
               !bridgedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let url = URL(fileURLWithPath: bridgedPath, isDirectory: true)
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                return url
            }

            if let consoleUser = detectActiveConsoleUser(),
               let home = resolveHomeDirectory(forUser: consoleUser) {
                let dir = home
                    .appendingPathComponent("Downloads", isDirectory: true)
                    .appendingPathComponent("RemoteDesk", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                return dir
            }

            let fallback = AgentIpcConstants.getSystemApplicationSupportDirectory()
                .appendingPathComponent("uploads", isDirectory: true)
            try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
            return fallback
        }

        let dir = AgentIpcConstants.getDefaultDownloadsReceiveDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Display

    public func getDisplayState() async -> AgentDisplayStateDto {
        if isSystemService, let bridged: AgentDisplayStateDto = await forwardToSessionBridge(command: "display_get") {
            return bridged
        }

        guard let snapshot = displayBackend.queryCurrentAndSupportedModes() else {
            return AgentDisplayStateDto(
                current: DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60),
                supported: [],
                overrideActive: false,
                original: nil
            )
        }

        let (active, orig) = displayLock.withLock {
            (displayOverrideActive, originalDisplayMode)
        }

        return AgentDisplayStateDto(
            current: snapshot.current,
            supported: snapshot.supported,
            overrideActive: active,
            original: orig
        )
    }

    public func applyDisplayMode(_ request: AgentDisplayApplyRequestDto) async -> AgentDisplayApplyResultDto {
        if isSystemService,
           let payloadData = try? JSONEncoder().encode(request),
           let payloadJson = String(data: payloadData, encoding: .utf8),
           let bridged: AgentDisplayApplyResultDto = await forwardToSessionBridge(command: "display_apply", payloadJson: payloadJson) {
            return bridged
        }

        guard let snapshot = displayBackend.queryCurrentAndSupportedModes() else {
            return AgentDisplayApplyResultDto(
                ok: false,
                changed: false,
                error: "DISPLAY_UNAVAILABLE",
                message: "当前无可用活动显示器。"
            )
        }

        let target: DisplayModeInfo
        do {
            target = try DisplayResolutionPlanner.selectBestMode(
                targetWidth: request.width,
                targetHeight: request.height,
                targetRefreshRate: request.refreshRate,
                currentMode: snapshot.current,
                supportedModes: snapshot.supported
            )
        } catch {
            return AgentDisplayApplyResultDto(
                ok: false,
                changed: false,
                error: "INVALID_DISPLAY_MODE",
                message: error.localizedDescription
            )
        }

        if target == snapshot.current {
            let orig = displayLock.withLock { originalDisplayMode }
            return AgentDisplayApplyResultDto(
                ok: true,
                changed: false,
                applied: snapshot.current,
                original: orig ?? snapshot.current,
                error: nil,
                message: "当前分辨率已匹配，无需切换。"
            )
        }

        let (previousOriginal, hadOverride) = displayLock.withLock {
            (originalDisplayMode, displayOverrideActive)
        }

        let savedOriginal = hadOverride ? (previousOriginal ?? snapshot.current) : snapshot.current
        guard displayBackend.applyMode(target) else {
            return AgentDisplayApplyResultDto(
                ok: false,
                changed: false,
                applied: snapshot.current,
                original: previousOriginal,
                error: "DISPLAY_APPLY_FAILED",
                message: "切换 macOS 显示器模式（\(target.width)x\(target.height)@\(target.refreshRate)Hz）失败。"
            )
        }

        displayLock.withLock {
            displayOverrideActive = true
            originalDisplayMode = savedOriginal
        }
        persistDisplayRestoreState(savedOriginal)

        return AgentDisplayApplyResultDto(
            ok: true,
            changed: true,
            applied: target,
            original: savedOriginal,
            error: nil,
            message: "已切换显示器为 \(target.width)x\(target.height)@\(target.refreshRate)Hz。"
        )
    }

    public func restoreDisplayMode() async -> AgentDisplayApplyResultDto {
        if isSystemService, let bridged: AgentDisplayApplyResultDto = await forwardToSessionBridge(command: "display_restore") {
            return bridged
        }

        var (active, original) = displayLock.withLock {
            (displayOverrideActive, originalDisplayMode)
        }
        if !active || original == nil {
            loadPersistedDisplayRestoreState()
            (active, original) = displayLock.withLock {
                (displayOverrideActive, originalDisplayMode)
            }
        }

        guard active, let original else {
            let current = displayBackend.queryCurrentAndSupportedModes()?.current
            return AgentDisplayApplyResultDto(
                ok: true,
                changed: false,
                applied: current,
                original: nil,
                error: nil,
                message: "当前未修改分辨率，无需恢复。"
            )
        }

        let current = displayBackend.queryCurrentAndSupportedModes()?.current
        if current == original {
            clearDisplayRestoreState()
            return AgentDisplayApplyResultDto(
                ok: true,
                changed: false,
                applied: original,
                original: original,
                error: nil,
                message: "显示器已处于原始分辨率。"
            )
        }

        guard displayBackend.applyMode(original) else {
            return AgentDisplayApplyResultDto(
                ok: false,
                changed: false,
                applied: current,
                original: original,
                error: "DISPLAY_RESTORE_FAILED",
                message: "恢复原始显示器分辨率（\(original.width)x\(original.height)@\(original.refreshRate)Hz）失败。"
            )
        }

        clearDisplayRestoreState()
        return AgentDisplayApplyResultDto(
            ok: true,
            changed: true,
            applied: original,
            original: original,
            error: nil,
            message: "已恢复原始分辨率 \(original.width)x\(original.height)@\(original.refreshRate)Hz。"
        )
    }

    // MARK: - Privacy Screen

    public func setPrivacyScreen(enabled: Bool) async -> AgentPrivacyResultDto {
        if isSystemService,
           let payloadData = try? JSONEncoder().encode(AgentPrivacyRequestDto(enabled: enabled)),
           let payloadJson = String(data: payloadData, encoding: .utf8),
           let bridged: AgentPrivacyResultDto = await forwardToSessionBridge(command: "privacy_set", payloadJson: payloadJson) {
            return bridged
        }

        return await privacyCurtain.setEnabled(enabled)
    }

    // MARK: - Power Control

    public func executePowerAction(_ action: String) async -> AgentPowerResultDto {
        let normalized = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch normalized {
        case "lock":
            if isSystemService, let bridged: AgentPowerResultDto = await forwardToSessionBridge(command: "power_lock") {
                return bridged
            }
            return executeLocalLock()

        case "restart":
            schedulePowerAction(action: "restart", shutdownFlag: "-r", appleScriptVerb: "restart")
            return AgentPowerResultDto(
                ok: true,
                action: "restart",
                error: nil,
                message: "目标主机将在 \(Int(ceil(powerActionDelaySeconds))) 秒内重启。"
            )

        case "shutdown":
            schedulePowerAction(action: "shutdown", shutdownFlag: "-h", appleScriptVerb: "shut down")
            return AgentPowerResultDto(
                ok: true,
                action: "shutdown",
                error: nil,
                message: "目标主机将在 \(Int(ceil(powerActionDelaySeconds))) 秒内关机。"
            )

        case "cancel_shutdown":
            let hadPending = cancelPendingPowerTask()
            let msg = hadPending ? "已取消计划中的关机/重启任务。" : "当前没有待执行的关机/重启任务。"
            return AgentPowerResultDto(ok: true, action: "cancel_shutdown", error: nil, message: msg)

        default:
            return AgentPowerResultDto(
                ok: false,
                action: action,
                error: "INVALID_POWER_ACTION",
                message: "不支持的电源操作：\(action)"
            )
        }
    }

    // MARK: - GPU / VideoToolbox Encoder Detection

    public func detectGpuEncoders() -> [GpuEncoderInfo] {
        Self.probeGpuEncoders()
    }

    public static func probeGpuEncoders() -> [GpuEncoderInfo] {
        let av1Codec = CMVideoCodecType(0x61763031) // 'av01'
        let hasH264 = VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
        let hasHevc = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let hasAv1 = VTIsHardwareDecodeSupported(av1Codec)

        var codecs: [String] = []
        if hasH264 { codecs.append("H.264") }
        if hasHevc { codecs.append("HEVC") }
        if hasAv1 { codecs.append("AV1") }
        if codecs.isEmpty {
            codecs = ["H.264"]
        }
        let codecList = codecs.joined(separator: "/")

        let devices = MTLCopyAllDevices()
        if devices.isEmpty {
            return [
                GpuEncoderInfo(
                    adapterName: "macOS VideoToolbox",
                    vendor: MacCpuArchitecture.current == .arm64 ? "Apple" : "Metal",
                    encoderName: "VideoToolbox (\(codecList))"
                ),
            ]
        }

        var results: [GpuEncoderInfo] = []
        var seen = Set<String>()
        for device in devices {
            let name = device.name
            guard seen.insert(name).inserted else { continue }
            let vendor = classifyGpuVendor(name: name, hasUnifiedMemory: device.hasUnifiedMemory)
            let encoderName: String
            if vendor == "Apple" {
                encoderName = "VideoToolbox (Apple Media Engine: \(codecList))"
            } else {
                encoderName = "VideoToolbox (\(codecList))"
            }
            results.append(GpuEncoderInfo(adapterName: name, vendor: vendor, encoderName: encoderName))
        }
        return results
    }

    public static func classifyGpuVendor(name: String, hasUnifiedMemory: Bool) -> String {
        let lower = name.lowercased()
        if lower.contains("apple") || (MacCpuArchitecture.current == .arm64 && hasUnifiedMemory) {
            return "Apple"
        }
        if lower.contains("amd") || lower.contains("radeon") {
            return "AMD"
        }
        if lower.contains("intel") {
            return "Intel"
        }
        if lower.contains("nvidia") || lower.contains("geforce") {
            return "NVIDIA"
        }
        return "Metal"
    }

    // MARK: - Permissions

    public func checkPermissions() -> MacPermissionStatus {
        Self.probePermissions()
    }

    public static func probePermissions() -> MacPermissionStatus {
        let screenRecording = CGPreflightScreenCaptureAccess()
        let accessibility = AXIsProcessTrusted()
        return MacPermissionStatus(
            screenRecordingGranted: screenRecording,
            accessibilityGranted: accessibility,
            localNetworkLikelyAllowed: true
        )
    }

    public static func buildPermissionReport() -> MacPermissionReport {
        let status = probePermissions()
        var guidance: [String] = []
        if !status.screenRecordingGranted {
            guidance.append("请前往「系统设置 -> 隐私与安全性 -> 录屏与系统录音」允许 RemoteDesk / Sunshine。")
        }
        if !status.accessibilityGranted {
            guidance.append("请前往「系统设置 -> 隐私与安全性 -> 辅助功能」允许 RemoteDesk / Sunshine 以注入远控键鼠事件。")
        }
        guidance.append("如局域网发现或 EasyTier 连接受阻，请确认「系统设置 -> 隐私与安全性 -> 本地网络」中已允许 RemoteDesk。")
        return MacPermissionReport(status: status, guidance: guidance)
    }

    @discardableResult
    public static func requestScreenRecordingAccess() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    @discardableResult
    public static func requestAccessibilityAccess() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    // MARK: - Cleanup

    public func cleanupOnStop() async {
        _ = cancelPendingPowerTask()
        _ = await privacyCurtain.disable()
        _ = await restoreDisplayMode()
    }

    // MARK: - Private Helpers

    private func currentEmptyClipboardDto() -> AgentClipboardDto {
        clipboardLock.lock()
        let seq = clipboardSequence
        clipboardLock.unlock()
        return AgentClipboardDto(sequence: seq, kind: "none", text: nil, imageBase64: nil, sha256: nil)
    }

    private func recordClipboardText(_ text: String, utf8Data: Data) -> AgentClipboardDto {
        let sha = Self.computeClipboardSha256(kind: "text", payloadBytes: utf8Data)
        let seq = bumpSequenceIfChanged(sha)
        return AgentClipboardDto(sequence: seq, kind: "text", text: text, imageBase64: nil, sha256: sha)
    }

    private func recordClipboardImage(_ pngData: Data) -> AgentClipboardDto {
        let sha = Self.computeClipboardSha256(kind: "image", payloadBytes: pngData)
        let seq = bumpSequenceIfChanged(sha)
        return AgentClipboardDto(
            sequence: seq,
            kind: "image",
            text: nil,
            imageBase64: pngData.base64EncodedString(),
            sha256: sha
        )
    }

    private func bumpSequenceIfChanged(_ sha: String) -> Int64 {
        clipboardLock.lock()
        defer { clipboardLock.unlock() }
        if lastClipboardSha256 != sha {
            clipboardSequence += 1
            lastClipboardSha256 = sha
        }
        return clipboardSequence
    }

    private func recordWrittenHash(_ sha: String) {
        clipboardLock.lock()
        clipboardSequence += 1
        lastClipboardSha256 = sha
        clipboardLock.unlock()
    }

    private func executeLocalLock() -> AgentPowerResultDto {
        let cgRes = commandRunner.run(executablePath: Self.cgSessionPath, arguments: ["-suspend"], timeoutSeconds: 5.0)
        if cgRes.succeeded {
            return AgentPowerResultDto(ok: true, action: "lock", error: nil, message: "已锁定远程主机屏幕。")
        }

        let pmsetRes = commandRunner.run(executablePath: Self.pmsetPath, arguments: ["displaysleepnow"], timeoutSeconds: 5.0)
        if pmsetRes.succeeded {
            return AgentPowerResultDto(ok: true, action: "lock", error: nil, message: "已休眠并锁定远程主机屏幕。")
        }

        let errDetail = !pmsetRes.stderr.isEmpty ? pmsetRes.stderr : cgRes.stderr
        return AgentPowerResultDto(
            ok: false,
            action: "lock",
            error: "LOCK_FAILED",
            message: errDetail.isEmpty ? "锁定屏幕失败。" : "锁定屏幕失败：\(errDetail.trimmingCharacters(in: .whitespacesAndNewlines))"
        )
    }

    private func schedulePowerAction(action: String, shutdownFlag: String, appleScriptVerb: String) {
        _ = cancelPendingPowerTask()

        let delay = powerActionDelaySeconds
        let runner = commandRunner
        let isRootCheck = isRootProvider
        let log = logger

        let task = Task.detached { [weak self] in
            if delay > 0 {
                let nanos = UInt64(delay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
            }
            guard !Task.isCancelled else { return }

            if isRootCheck() {
                let res = runner.run(executablePath: Self.shutdownPath, arguments: [shutdownFlag, "now"], timeoutSeconds: 10.0)
                if !res.succeeded {
                    log?("Power action '\(action)' failed via shutdown: \(res.stderr)")
                }
            } else {
                let script = "tell application \"System Events\" to \(appleScriptVerb)"
                let res = runner.run(executablePath: Self.osascriptPath, arguments: ["-e", script], timeoutSeconds: 10.0)
                if !res.succeeded {
                    let fallback = runner.run(executablePath: Self.shutdownPath, arguments: [shutdownFlag, "now"], timeoutSeconds: 10.0)
                    if !fallback.succeeded {
                        log?("Power action '\(action)' failed: \(res.stderr)")
                    }
                }
            }

            self?.clearPendingPowerReference()
        }

        powerLock.lock()
        pendingPowerTask = task
        pendingPowerAction = action
        powerLock.unlock()
    }

    @discardableResult
    private func cancelPendingPowerTask() -> Bool {
        powerLock.lock()
        let task = pendingPowerTask
        pendingPowerTask = nil
        pendingPowerAction = nil
        powerLock.unlock()

        if let task {
            task.cancel()
            return true
        }
        return false
    }

    private func clearPendingPowerReference() {
        powerLock.lock()
        pendingPowerTask = nil
        pendingPowerAction = nil
        powerLock.unlock()
    }

    private func persistDisplayRestoreState(_ mode: DisplayModeInfo) {
        do {
            let dir = displayRestoreStateURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(mode)
            try data.write(to: displayRestoreStateURL, options: .atomic)
        } catch {
            logger?("Failed to persist display restore state: \(error.localizedDescription)")
        }
    }

    private func loadPersistedDisplayRestoreState() {
        guard FileManager.default.fileExists(atPath: displayRestoreStateURL.path),
              let data = try? Data(contentsOf: displayRestoreStateURL),
              let mode = try? JSONDecoder().decode(DisplayModeInfo.self, from: data) else {
            return
        }
        displayLock.lock()
        originalDisplayMode = mode
        displayOverrideActive = true
        displayLock.unlock()
    }

    private func clearDisplayRestoreState() {
        displayLock.lock()
        displayOverrideActive = false
        originalDisplayMode = nil
        displayLock.unlock()
        try? FileManager.default.removeItem(at: displayRestoreStateURL)
    }

    private func detectActiveConsoleUser() -> String? {
        let res = commandRunner.run(executablePath: Self.statPath, arguments: ["-f%Su", "/dev/console"], timeoutSeconds: 2.0)
        guard res.succeeded else { return nil }
        let user = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty, user != "root", user != "loginwindow", user != "_windowserver" else {
            return nil
        }
        return user
    }

    private func resolveHomeDirectory(forUser username: String) -> URL? {
        guard let pw = getpwnam(username), let dirPtr = pw.pointee.pw_dir else {
            return nil
        }
        let path = String(cString: dirPtr)
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    private func discoverBridgeSocketPath() -> String? {
        if let override = sessionBridgeSocketOverride, !override.isEmpty {
            return FileManager.default.fileExists(atPath: override) ? override : nil
        }

        if let consoleUser = detectActiveConsoleUser(), let pw = getpwnam(consoleUser) {
            let uid = pw.pointee.pw_uid
            let candidate = "/tmp/remotedesk-\(uid)/session-bridge.sock"
            if FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
        }

        if let entries = try? FileManager.default.contentsOfDirectory(atPath: "/tmp") {
            for entry in entries.sorted() where entry.hasPrefix("remotedesk-") && entry != "remotedesk-0" {
                let candidate = "/tmp/\(entry)/session-bridge.sock"
                if FileManager.default.fileExists(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    private func forwardToSessionBridge<T: Decodable>(command: String, payloadJson: String? = nil) async -> T? {
        guard let socketPath = discoverBridgeSocketPath() else { return nil }
        let resp = await ipcClient.send(
            AgentIpcRequest(command: command, payloadJson: payloadJson),
            timeoutSeconds: 5,
            socketPathOverride: socketPath
        )
        guard let json = resp.payloadJson, let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
