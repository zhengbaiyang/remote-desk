import Foundation
import Darwin
#if canImport(CoreVideo)
import CoreVideo
#endif

public struct VideoFrameInfo: Equatable, Sendable {
    public var width: Int32
    public var height: Int32
    public var stride: Int32
    public var frameIndex: UInt64

    public init(width: Int32 = 0, height: Int32 = 0, stride: Int32 = 0, frameIndex: UInt64 = 0) {
        self.width = width
        self.height = height
        self.stride = stride
        self.frameIndex = frameIndex
    }
}

public enum StreamCoreError: Error, LocalizedError, Equatable, Sendable {
    case libraryNotFound([String])
    case missingSymbol(String)
    case alreadyStarted
    case startFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .libraryNotFound(let searched):
            #if os(iOS)
            return "未在主程序符号表中找到 RemoteDesk.StreamCore 静态库符号（已探测：\(searched.joined(separator: ", "))）。"
            #else
            return "未找到 libRemoteDesk.StreamCore.dylib 原生串流库（已搜索：\(searched.joined(separator: ", "))）。"
            #endif
        case .missingSymbol(let sym):
            return "原生串流库缺少导出符号：\(sym)。"
        case .alreadyStarted:
            return "串流会话已经处于启动状态。"
        case .startFailed(let rc):
            return "启动原生串流核心失败（错误码 \(rc)）。"
        }
    }
}

/// Dynamic loader (`dlopen`/`dlsym`) for all 16 `rd_*` C ABI symbols exported by `libRemoteDesk.StreamCore.dylib`.
public final class StreamCoreBridge: @unchecked Sendable {
    public static let dylibFileName = "libRemoteDesk.StreamCore.dylib"
    public static let envLibraryPathKey = "REMOTEDESK_STREAMCORE_PATH"

    // Mouse / Key / Hotkey C ABI constants matching `stream_core_api.h`
    public static let btnActionPress: UInt8 = 0x07
    public static let btnActionRelease: UInt8 = 0x08
    public static let btnLeft: Int32 = 0x01
    public static let btnMiddle: Int32 = 0x02
    public static let btnRight: Int32 = 0x03
    public static let btnX1: Int32 = 0x04
    public static let btnX2: Int32 = 0x05

    public static let keyDown: Int8 = 0x03
    public static let keyUp: Int8 = 0x04

    public static let hotkeyCtrlAltDel: Int32 = 1
    public static let hotkeyWin: Int32 = 2
    public static let hotkeyWinD: Int32 = 3
    public static let hotkeyAltTab: Int32 = 4
    public static let hotkeyCtrlShiftEsc: Int32 = 5
    public static let hotkeyWinL: Int32 = 6

    // All 16 exported C symbol names from `stream_core_api.h`
    public static let requiredSymbols: [String] = [
        "rd_stream_query_supported_codecs",
        "rd_stream_start",
        "rd_stream_stop",
        "rd_stream_resize",
        "rd_stream_set_audio_muted",
        "rd_stream_set_sharpening",
        "rd_stream_set_frame_callback",
        "rd_stream_copy_latest_frame",
        "rd_input_mouse_position",
        "rd_input_mouse_move",
        "rd_input_mouse_button",
        "rd_input_scroll_v",
        "rd_input_scroll_h",
        "rd_input_key_event",
        "rd_input_utf8_text",
        "rd_input_send_hotkey",
    ]

    // C function pointer typedefs
    public typealias FnQuerySupportedCodecs = @convention(c) () -> UInt32
    public typealias FnStreamStart = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> Int32
    public typealias FnStreamStop = @convention(c) () -> Void
    public typealias FnStreamResize = @convention(c) (Int32, Int32) -> Void
    public typealias FnStreamSetAudioMuted = @convention(c) (Int32) -> Void
    public typealias FnStreamSetSharpening = @convention(c) (Int32) -> Void
    public typealias FnStreamSetFrameCallback = @convention(c) (UnsafeMutableRawPointer?) -> Void
    public typealias FnStreamCopyLatestFrame = @convention(c) (UInt64, UnsafeMutablePointer<UInt8>?, Int32, UnsafeMutableRawPointer?) -> Int32
    public typealias FnStreamAcquireLatestPixelBuffer = @convention(c) (UInt64, UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafeMutableRawPointer?) -> Int32
    public typealias FnInputMousePosition = @convention(c) (Int16, Int16, Int16, Int16) -> Int32
    public typealias FnInputMouseMove = @convention(c) (Int16, Int16) -> Int32
    public typealias FnInputMouseButton = @convention(c) (UInt8, Int32) -> Int32
    public typealias FnInputScrollV = @convention(c) (Int16) -> Int32
    public typealias FnInputScrollH = @convention(c) (Int16) -> Int32
    public typealias FnInputKeyEvent = @convention(c) (Int16, CChar, CChar) -> Int32
    public typealias FnInputUtf8Text = @convention(c) (UnsafePointer<CChar>?, UInt32) -> Int32
    public typealias FnInputSendHotkey = @convention(c) (Int32) -> Int32

    public static let shared = StreamCoreBridge()

    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var loadedPath: String?

    private var fnQuerySupportedCodecs: FnQuerySupportedCodecs?
    private var fnStreamStart: FnStreamStart?
    private var fnStreamStop: FnStreamStop?
    private var fnStreamResize: FnStreamResize?
    private var fnStreamSetAudioMuted: FnStreamSetAudioMuted?
    private var fnStreamSetSharpening: FnStreamSetSharpening?
    private var fnStreamSetFrameCallback: FnStreamSetFrameCallback?
    private var fnStreamCopyLatestFrame: FnStreamCopyLatestFrame?
    private var fnStreamAcquireLatestPixelBuffer: FnStreamAcquireLatestPixelBuffer?
    private var fnInputMousePosition: FnInputMousePosition?
    private var fnInputMouseMove: FnInputMouseMove?
    private var fnInputMouseButton: FnInputMouseButton?
    private var fnInputScrollV: FnInputScrollV?
    private var fnInputScrollH: FnInputScrollH?
    private var fnInputKeyEvent: FnInputKeyEvent?
    private var fnInputUtf8Text: FnInputUtf8Text?
    private var fnInputSendHotkey: FnInputSendHotkey?

    public init() {}

    public static func candidateLibraryPaths(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        executableURL: URL? = Bundle.main.executableURL,
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    ) -> [String] {
        #if os(iOS)
        _ = environment
        _ = executableURL
        _ = currentDirectoryURL
        return []
        #else
        var candidates: [String] = []
        var seen = Set<String>()

        func add(_ path: String) {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seen.insert(trimmed).inserted {
                candidates.append(trimmed)
            }
        }

        if let envPath = environment[envLibraryPathKey], !envPath.isEmpty {
            add(envPath)
        }

        if let exeURL = executableURL {
            let exeDir = exeURL.deletingLastPathComponent()
            let frameworksDylib = exeDir
                .appendingPathComponent("../Frameworks/\(dylibFileName)")
                .standardizedFileURL.path
            add(frameworksDylib)
            add(exeDir.appendingPathComponent(dylibFileName).standardizedFileURL.path)
        }

        // Walk up from current directory looking for `native/out/macos-universal/libRemoteDesk.StreamCore.dylib`
        var dir = currentDirectoryURL.standardizedFileURL
        for _ in 0..<5 {
            add(dir.appendingPathComponent("native/out/macos-universal/\(dylibFileName)").standardizedFileURL.path)
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }

        add("@rpath/\(dylibFileName)")
        add(dylibFileName)
        return candidates
        #endif
    }

    public var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return handle != nil
    }

    public var currentLoadedPath: String? {
        lock.lock()
        defer { lock.unlock() }
        return loadedPath
    }

    public func isAvailable() -> Bool {
        (try? ensureLoaded()) != nil
    }

    public func ensureLoaded(explicitPath: String? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        if handle != nil { return }

        #if os(iOS)
        _ = explicitPath
        // On iOS, StreamCore is statically linked into the main executable (-Wl,-force_load).
        // Never search for .dylib files; resolve exported rd_* C symbols from main binary / RTLD_DEFAULT.
        var candidateHandles: [(ptr: UnsafeMutableRawPointer, label: String, shouldClose: Bool)] = []
        if let mainHandle = dlopen(nil, RTLD_NOW) {
            candidateHandles.append((mainHandle, "dlopen(nil)", true))
        }
        if let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2) {
            candidateHandles.append((rtldDefault, "RTLD_DEFAULT", false))
        }

        var lastError: Error?
        var probedLabels: [String] = []
        for candidate in candidateHandles {
            probedLabels.append(candidate.label)
            do {
                try resolveAllSymbols(from: candidate.ptr)
                handle = candidate.ptr
                loadedPath = candidate.label
                return
            } catch {
                if candidate.shouldClose {
                    dlclose(candidate.ptr)
                }
                lastError = error
            }
        }
        throw lastError ?? StreamCoreError.libraryNotFound(probedLabels)
        #else
        var candidates = Self.candidateLibraryPaths()
        if let explicitPath, !explicitPath.isEmpty {
            candidates.insert(explicitPath, at: 0)
        }

        var loadedHandle: UnsafeMutableRawPointer?
        var chosenPath: String?

        for path in candidates {
            if path.hasPrefix("/") && !FileManager.default.fileExists(atPath: path) {
                continue
            }
            if let h = dlopen(path, RTLD_NOW | RTLD_LOCAL) {
                loadedHandle = h
                chosenPath = path
                break
            }
        }

        guard let h = loadedHandle else {
            throw StreamCoreError.libraryNotFound(candidates)
        }

        do {
            try resolveAllSymbols(from: h)
        } catch {
            dlclose(h)
            throw error
        }

        handle = h
        loadedPath = chosenPath
        #endif
    }

    private func resolveAllSymbols(from h: UnsafeMutableRawPointer) throws {
        fnQuerySupportedCodecs = try resolveSymbol(h, "rd_stream_query_supported_codecs", as: FnQuerySupportedCodecs.self)
        fnStreamStart = try resolveSymbol(h, "rd_stream_start", as: FnStreamStart.self)
        fnStreamStop = try resolveSymbol(h, "rd_stream_stop", as: FnStreamStop.self)
        fnStreamResize = try resolveSymbol(h, "rd_stream_resize", as: FnStreamResize.self)
        fnStreamSetAudioMuted = try resolveSymbol(h, "rd_stream_set_audio_muted", as: FnStreamSetAudioMuted.self)
        fnStreamSetSharpening = try resolveSymbol(h, "rd_stream_set_sharpening", as: FnStreamSetSharpening.self)
        fnStreamSetFrameCallback = try resolveSymbol(h, "rd_stream_set_frame_callback", as: FnStreamSetFrameCallback.self)
        fnStreamCopyLatestFrame = try resolveSymbol(h, "rd_stream_copy_latest_frame", as: FnStreamCopyLatestFrame.self)
        fnStreamAcquireLatestPixelBuffer = try? resolveSymbol(h, "rd_stream_acquire_latest_pixel_buffer", as: FnStreamAcquireLatestPixelBuffer.self)
        fnInputMousePosition = try resolveSymbol(h, "rd_input_mouse_position", as: FnInputMousePosition.self)
        fnInputMouseMove = try resolveSymbol(h, "rd_input_mouse_move", as: FnInputMouseMove.self)
        fnInputMouseButton = try resolveSymbol(h, "rd_input_mouse_button", as: FnInputMouseButton.self)
        fnInputScrollV = try resolveSymbol(h, "rd_input_scroll_v", as: FnInputScrollV.self)
        fnInputScrollH = try resolveSymbol(h, "rd_input_scroll_h", as: FnInputScrollH.self)
        fnInputKeyEvent = try resolveSymbol(h, "rd_input_key_event", as: FnInputKeyEvent.self)
        fnInputUtf8Text = try resolveSymbol(h, "rd_input_utf8_text", as: FnInputUtf8Text.self)
        fnInputSendHotkey = try resolveSymbol(h, "rd_input_send_hotkey", as: FnInputSendHotkey.self)
    }

    private func resolveSymbol<T>(_ handle: UnsafeMutableRawPointer, _ name: String, as type: T.Type) throws -> T {
        guard let sym = dlsym(handle, name) else {
            throw StreamCoreError.missingSymbol(name)
        }
        return unsafeBitCast(sym, to: T.self)
    }

    // MARK: - Low-Level C ABI Wrappers

    public func querySupportedCodecs() -> UInt32 {
        guard (try? ensureLoaded()) != nil, let fn = fnQuerySupportedCodecs else {
            return StreamViewportMapper.codecMaskH264
        }
        return fn()
    }

    public func streamStart(configBuffer: UnsafeRawPointer, callbacksBuffer: UnsafeRawPointer) throws -> Int32 {
        try ensureLoaded()
        guard let fn = fnStreamStart else { throw StreamCoreError.missingSymbol("rd_stream_start") }
        return fn(configBuffer, callbacksBuffer)
    }

    public func streamStop() {
        guard isLoaded, let fn = fnStreamStop else { return }
        fn()
    }

    public func streamResize(width: Int32, height: Int32) {
        guard isLoaded, let fn = fnStreamResize, width > 0, height > 0 else { return }
        fn(width, height)
    }

    public func streamSetAudioMuted(_ muted: Bool) {
        guard isLoaded, let fn = fnStreamSetAudioMuted else { return }
        fn(muted ? 1 : 0)
    }

    public func streamSetSharpening(_ percent: Int32) {
        guard isLoaded, let fn = fnStreamSetSharpening else { return }
        let clamped = min(max(percent, Int32(StreamOptions.minSharpeningPercent)), Int32(StreamOptions.maxSharpeningPercent))
        fn(clamped)
    }

    public func streamSetFrameCallback(_ callback: UnsafeMutableRawPointer?) {
        guard isLoaded, let fn = fnStreamSetFrameCallback else { return }
        fn(callback)
    }

    public func streamCopyLatestFrame(
        lastSeenFrameIndex: UInt64,
        destinationBGRA: UnsafeMutablePointer<UInt8>,
        capacityBytes: Int32
    ) -> (copied: Int32, info: VideoFrameInfo) {
        guard isLoaded, let fn = fnStreamCopyLatestFrame else {
            return (0, VideoFrameInfo())
        }
        let infoBuf = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.videoFrameInfoSize, alignment: 8)
        defer { infoBuf.deallocate() }
        infoBuf.initializeMemory(as: UInt8.self, repeating: 0)

        let rc = fn(lastSeenFrameIndex, destinationBGRA, capacityBytes, infoBuf.baseAddress)
        let info = Self.unpackVideoFrameInfo(infoBuf.baseAddress!)
        return (rc, info)
    }

    #if canImport(CoreVideo)
    public func streamAcquireLatestPixelBuffer(lastSeenFrameIndex: UInt64) -> (pixelBuffer: CVPixelBuffer, info: VideoFrameInfo)? {
        guard isLoaded, let fn = fnStreamAcquireLatestPixelBuffer else {
            return nil
        }
        let infoBuf = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.videoFrameInfoSize, alignment: 8)
        defer { infoBuf.deallocate() }
        infoBuf.initializeMemory(as: UInt8.self, repeating: 0)

        var rawPtr: UnsafeMutableRawPointer?
        let rc = fn(lastSeenFrameIndex, &rawPtr, infoBuf.baseAddress)
        let info = Self.unpackVideoFrameInfo(infoBuf.baseAddress!)
        guard rc > 0, let rawPtr else {
            return nil
        }
        let pixelBuffer = Unmanaged<CVPixelBuffer>.fromOpaque(rawPtr).takeRetainedValue()
        return (pixelBuffer, info)
    }
    #endif

    @discardableResult
    public func sendMousePosition(x: Int16, y: Int16, refWidth: Int16, refHeight: Int16) -> Int32 {
        guard isLoaded, let fn = fnInputMousePosition else { return -1 }
        return fn(x, y, refWidth, refHeight)
    }

    @discardableResult
    public func sendMouseMove(dx: Int16, dy: Int16) -> Int32 {
        guard isLoaded, let fn = fnInputMouseMove else { return -1 }
        return fn(dx, dy)
    }

    @discardableResult
    public func sendMouseButton(action: UInt8, button: Int32) -> Int32 {
        guard isLoaded, let fn = fnInputMouseButton else { return -1 }
        return fn(action, button)
    }

    @discardableResult
    public func sendScrollV(_ highResDelta: Int16) -> Int32 {
        guard isLoaded, let fn = fnInputScrollV else { return -1 }
        return fn(highResDelta)
    }

    @discardableResult
    public func sendScrollH(_ highResDelta: Int16) -> Int32 {
        guard isLoaded, let fn = fnInputScrollH else { return -1 }
        return fn(highResDelta)
    }

    @discardableResult
    public func sendKeyEvent(vkCode: Int16, keyAction: Int8, modifiers: Int8) -> Int32 {
        guard isLoaded, let fn = fnInputKeyEvent else { return -1 }
        return fn(vkCode, keyAction, modifiers)
    }

    @discardableResult
    public func sendUtf8Text(_ text: String) -> Int32 {
        guard isLoaded, let fn = fnInputUtf8Text, !text.isEmpty else { return 0 }
        let utf8 = Array(text.utf8)
        return utf8.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: CChar.self).baseAddress
            return fn(ptr, UInt32(utf8.count))
        }
    }

    @discardableResult
    public func sendHotkey(_ hotkeyId: Int32) -> Int32 {
        guard isLoaded, let fn = fnInputSendHotkey else { return -1 }
        return fn(hotkeyId)
    }

    // MARK: - ABI-Guaranteed C Struct Packing/Unpacking (LP64 arm64 & x86_64)

    public static let streamConfigSize = 128
    public static let streamStatsSize = 80
    public static let streamCallbacksSize = 40
    public static let videoFrameInfoSize = 24

    public static func unpackStreamMetrics(_ ptr: UnsafeRawPointer) -> StreamMetrics {
        StreamMetrics(
            receivedFps: ptr.load(fromByteOffset: 0, as: Double.self),
            renderedFps: ptr.load(fromByteOffset: 8, as: Double.self),
            decodeTimeMs: ptr.load(fromByteOffset: 16, as: Double.self),
            rttMs: ptr.load(fromByteOffset: 24, as: UInt32.self),
            rttVarianceMs: ptr.load(fromByteOffset: 28, as: UInt32.self),
            bitrateKbps: ptr.load(fromByteOffset: 32, as: UInt32.self),
            droppedFrames: ptr.load(fromByteOffset: 36, as: UInt32.self),
            videoWidth: Int(ptr.load(fromByteOffset: 40, as: Int32.self)),
            videoHeight: Int(ptr.load(fromByteOffset: 44, as: Int32.self)),
            activeCodec: Int(ptr.load(fromByteOffset: 48, as: Int32.self)),
            hwAccelerated: ptr.load(fromByteOffset: 52, as: Int32.self) != 0,
            activeBitDepth: Int(ptr.load(fromByteOffset: 56, as: Int32.self)),
            activeChroma444: ptr.load(fromByteOffset: 60, as: Int32.self) != 0,
            activeFullRange: ptr.load(fromByteOffset: 64, as: Int32.self) != 0,
            activeHdr: ptr.load(fromByteOffset: 68, as: Int32.self) != 0,
            rendererShader: ptr.load(fromByteOffset: 72, as: Int32.self) != 0
        )
    }

    public static func unpackVideoFrameInfo(_ ptr: UnsafeRawPointer) -> VideoFrameInfo {
        VideoFrameInfo(
            width: ptr.load(fromByteOffset: 0, as: Int32.self),
            height: ptr.load(fromByteOffset: 4, as: Int32.self),
            stride: ptr.load(fromByteOffset: 8, as: Int32.self),
            frameIndex: ptr.load(fromByteOffset: 16, as: UInt64.self)
        )
    }
}

/// High-level session controller wrapping `StreamCoreBridge` with Swift closure callbacks
/// for `RemoteDeskApp`'s Metal video renderer and input pipeline.
public final class NativeStreamSession: @unchecked Sendable {
    private static let activeLock = NSLock()
    private static weak var activeSession: NativeStreamSession?

    public let bridge: StreamCoreBridge
    private let stateLock = NSLock()
    private var started = false

    public var onStageChanged: (@Sendable (Int32, String) -> Void)?
    public var onConnected: (@Sendable () -> Void)?
    public var onDisconnected: (@Sendable (Int32, String) -> Void)?
    public var onConnectionQualityChanged: (@Sendable (Bool) -> Void)?
    public var onStatsUpdated: (@Sendable (StreamMetrics) -> Void)?
    public var onFrameReady: (@Sendable (VideoFrameInfo) -> Void)?

    public init(bridge: StreamCoreBridge = .shared) {
        self.bridge = bridge
    }

    deinit {
        stop()
    }

    public var isStarted: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return started
    }

    public func start(
        viewportWidth: Int,
        viewportHeight: Int,
        host: String,
        serverInfo: GameStreamServerInfo,
        launch: GameStreamLaunchResult,
        options: StreamOptions,
        effectiveCodecNativeId: Int,
        isRemoteNetwork: Bool
    ) throws {
        try bridge.ensureLoaded()

        stateLock.lock()
        if started {
            stateLock.unlock()
            throw StreamCoreError.alreadyStarted
        }
        started = true
        stateLock.unlock()

        Self.activeLock.lock()
        Self.activeSession = self
        Self.activeLock.unlock()

        let frameCb: @convention(c) (UnsafeRawPointer?) -> Void = { infoPtr in
            guard let infoPtr else { return }
            let info = StreamCoreBridge.unpackVideoFrameInfo(infoPtr)
            NativeStreamSession.withActive { $0.onFrameReady?(info) }
        }
        bridge.streamSetFrameCallback(unsafeBitCast(frameCb, to: UnsafeMutableRawPointer.self))

        let stageCb: @convention(c) (Int32, UnsafePointer<CChar>?) -> Void = { stage, namePtr in
            let name = namePtr.map { String(cString: $0) } ?? "Stage \(stage)"
            NativeStreamSession.withActive { $0.onStageChanged?(stage, name) }
        }
        let connectedCb: @convention(c) () -> Void = {
            NativeStreamSession.withActive { $0.onConnected?() }
        }
        let disconnectedCb: @convention(c) (Int32, UnsafePointer<CChar>?) -> Void = { code, msgPtr in
            let msg = msgPtr.map { String(cString: $0) } ?? "连接已断开"
            NativeStreamSession.withActive { $0.onDisconnected?(code, msg) }
        }
        let connStatusCb: @convention(c) (Int32) -> Void = { isPoor in
            NativeStreamSession.withActive { $0.onConnectionQualityChanged?(isPoor != 0) }
        }
        let statsCb: @convention(c) (UnsafeRawPointer?) -> Void = { statsPtr in
            guard let statsPtr else { return }
            let metrics = StreamCoreBridge.unpackStreamMetrics(statsPtr)
            NativeStreamSession.withActive { $0.onStatsUpdated?(metrics) }
        }

        let callbacksBuf = UnsafeMutableRawBufferPointer.allocate(byteCount: StreamCoreBridge.streamCallbacksSize, alignment: 8)
        defer { callbacksBuf.deallocate() }
        callbacksBuf.initializeMemory(as: UInt8.self, repeating: 0)
        callbacksBuf.storeBytes(of: unsafeBitCast(stageCb, to: UnsafeRawPointer.self), toByteOffset: 0, as: UnsafeRawPointer.self)
        callbacksBuf.storeBytes(of: unsafeBitCast(connectedCb, to: UnsafeRawPointer.self), toByteOffset: 8, as: UnsafeRawPointer.self)
        callbacksBuf.storeBytes(of: unsafeBitCast(disconnectedCb, to: UnsafeRawPointer.self), toByteOffset: 16, as: UnsafeRawPointer.self)
        callbacksBuf.storeBytes(of: unsafeBitCast(connStatusCb, to: UnsafeRawPointer.self), toByteOffset: 24, as: UnsafeRawPointer.self)
        callbacksBuf.storeBytes(of: unsafeBitCast(statsCb, to: UnsafeRawPointer.self), toByteOffset: 32, as: UnsafeRawPointer.self)

        let configBuf = UnsafeMutableRawBufferPointer.allocate(byteCount: StreamCoreBridge.streamConfigSize, alignment: 8)
        defer { configBuf.deallocate() }
        configBuf.initializeMemory(as: UInt8.self, repeating: 0)

        let rc: Int32 = host.withCString { hostPtr in
            serverInfo.appVersion.withCString { appVerPtr in
                serverInfo.gfeVersion.withCString { gfeVerPtr in
                    launch.sessionUrl.withCString { rtspPtr in
                        configBuf.storeBytes(of: Int32(max(1, viewportWidth)), toByteOffset: 8, as: Int32.self)
                        configBuf.storeBytes(of: Int32(max(1, viewportHeight)), toByteOffset: 12, as: Int32.self)
                        configBuf.storeBytes(of: hostPtr, toByteOffset: 16, as: UnsafePointer<CChar>.self)
                        configBuf.storeBytes(of: appVerPtr, toByteOffset: 24, as: UnsafePointer<CChar>.self)
                        configBuf.storeBytes(of: gfeVerPtr, toByteOffset: 32, as: UnsafePointer<CChar>.self)
                        configBuf.storeBytes(of: rtspPtr, toByteOffset: 40, as: UnsafePointer<CChar>.self)
                        configBuf.storeBytes(of: Int32(options.width), toByteOffset: 48, as: Int32.self)
                        configBuf.storeBytes(of: Int32(options.height), toByteOffset: 52, as: Int32.self)
                        configBuf.storeBytes(of: Int32(options.fps), toByteOffset: 56, as: Int32.self)
                        configBuf.storeBytes(of: Int32(options.bitrateKbps), toByteOffset: 60, as: Int32.self)
                        configBuf.storeBytes(of: Int32(serverInfo.serverCodecModeSupport), toByteOffset: 64, as: Int32.self)
                        configBuf.storeBytes(of: Int32(effectiveCodecNativeId), toByteOffset: 68, as: Int32.self)
                        configBuf.storeBytes(of: Int32(options.hardwareDecoding ? 1 : 0), toByteOffset: 72, as: Int32.self)
                        configBuf.storeBytes(of: Int32(isRemoteNetwork ? 1 : 0), toByteOffset: 76, as: Int32.self)

                        for i in 0..<min(16, launch.remoteInputAesKey.count) {
                            configBuf[80 + i] = launch.remoteInputAesKey[launch.remoteInputAesKey.startIndex.advanced(by: i)]
                        }
                        for i in 0..<min(16, launch.remoteInputAesIv.count) {
                            configBuf[96 + i] = launch.remoteInputAesIv[launch.remoteInputAesIv.startIndex.advanced(by: i)]
                        }

                        configBuf.storeBytes(of: Int32(options.fullColorRange ? 1 : 0), toByteOffset: 112, as: Int32.self)
                        configBuf.storeBytes(of: Int32(options.enable10Bit ? 1 : 0), toByteOffset: 116, as: Int32.self)
                        configBuf.storeBytes(of: Int32(options.enableYuv444 ? 1 : 0), toByteOffset: 120, as: Int32.self)
                        let sharp = min(max(options.sharpeningPercent, StreamOptions.minSharpeningPercent), StreamOptions.maxSharpeningPercent)
                        configBuf.storeBytes(of: Int32(sharp), toByteOffset: 124, as: Int32.self)

                        return (try? bridge.streamStart(configBuffer: configBuf.baseAddress!, callbacksBuffer: callbacksBuf.baseAddress!)) ?? -1
                    }
                }
            }
        }

        if rc != 0 {
            bridge.streamSetFrameCallback(nil)
            stateLock.lock()
            started = false
            stateLock.unlock()
            throw StreamCoreError.startFailed(rc)
        }
    }

    public func stop() {
        stateLock.lock()
        guard started else {
            stateLock.unlock()
            return
        }
        started = false
        stateLock.unlock()

        bridge.streamSetFrameCallback(nil)
        bridge.streamStop()

        Self.activeLock.lock()
        if Self.activeSession === self {
            Self.activeSession = nil
        }
        Self.activeLock.unlock()
    }

    public func copyLatestFrame(
        lastSeenFrameIndex: UInt64,
        destinationBGRA: UnsafeMutablePointer<UInt8>,
        capacityBytes: Int32
    ) -> (copied: Int32, info: VideoFrameInfo) {
        guard isStarted else { return (0, VideoFrameInfo()) }
        return bridge.streamCopyLatestFrame(
            lastSeenFrameIndex: lastSeenFrameIndex,
            destinationBGRA: destinationBGRA,
            capacityBytes: capacityBytes
        )
    }

    #if canImport(CoreVideo)
    public func acquireLatestPixelBuffer(after lastSeenFrameIndex: UInt64) -> (pixelBuffer: CVPixelBuffer, info: VideoFrameInfo)? {
        guard isStarted else { return nil }
        return bridge.streamAcquireLatestPixelBuffer(lastSeenFrameIndex: lastSeenFrameIndex)
    }
    #endif

    public func resize(pixelWidth: Int, pixelHeight: Int) {
        bridge.streamResize(width: Int32(pixelWidth), height: Int32(pixelHeight))
    }

    public func setAudioMuted(_ muted: Bool) {
        bridge.streamSetAudioMuted(muted)
    }

    public func setSharpening(_ percent: Int) {
        bridge.streamSetSharpening(Int32(percent))
    }

    public func sendMousePosition(x: Int16, y: Int16, refWidth: Int16, refHeight: Int16) {
        guard isStarted else { return }
        bridge.sendMousePosition(x: x, y: y, refWidth: refWidth, refHeight: refHeight)
    }

    public func sendMouseMove(dx: Int16, dy: Int16) {
        guard isStarted else { return }
        bridge.sendMouseMove(dx: dx, dy: dy)
    }

    public func sendMouseButton(action: UInt8, button: Int32) {
        guard isStarted else { return }
        bridge.sendMouseButton(action: action, button: button)
    }

    public func sendScrollV(_ delta: Int16) {
        guard isStarted else { return }
        bridge.sendScrollV(delta)
    }

    public func sendScrollH(_ delta: Int16) {
        guard isStarted else { return }
        bridge.sendScrollH(delta)
    }

    public func sendKeyEvent(vkCode: Int16, keyAction: Int8, modifiers: Int8) {
        guard isStarted else { return }
        bridge.sendKeyEvent(vkCode: vkCode, keyAction: keyAction, modifiers: modifiers)
    }

    public func sendUtf8Text(_ text: String) {
        guard isStarted else { return }
        bridge.sendUtf8Text(text)
    }

    public func sendHotkey(_ hotkeyId: Int32) {
        guard isStarted else { return }
        bridge.sendHotkey(hotkeyId)
    }

    private static func withActive(_ body: (NativeStreamSession) -> Void) {
        activeLock.lock()
        let session = activeSession
        activeLock.unlock()
        if let session {
            body(session)
        }
    }
}
