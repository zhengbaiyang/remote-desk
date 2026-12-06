import SwiftUI
import AppKit
import Metal
import MetalKit
import CoreGraphics
import RemoteDeskCore

// MARK: - Runtime Metal Shader Source (BGRA8Unorm + AMD FidelityFX CAS Sharpening)

private let kMetalCasShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct CasUniforms {
    float sharpness;
    float2 invTextureSize;
    float _pad;
};

vertex VertexOut rd_fullscreen_vertex(uint vid [[vertex_id]]) {
    constexpr float2 positions[4] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2( 1.0,  1.0)
    };
    constexpr float2 uvs[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    VertexOut out;
    out.position = float4(positions[vid], 0.0, 1.0);
    out.texCoord = uvs[vid];
    return out;
}

fragment float4 rd_cas_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> frameTex [[texture(0)]],
    constant CasUniforms& u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float3 e = frameTex.sample(s, in.texCoord).rgb;
    float sharp = clamp(u.sharpness, 0.0, 1.0);
    if (sharp <= 0.001) {
        return float4(e, 1.0);
    }

    float2 d = u.invTextureSize;
    float3 b = frameTex.sample(s, in.texCoord + float2( 0.0, -d.y)).rgb;
    float3 dL = frameTex.sample(s, in.texCoord + float2(-d.x,  0.0)).rgb;
    float3 f = frameTex.sample(s, in.texCoord + float2( d.x,  0.0)).rgb;
    float3 h = frameTex.sample(s, in.texCoord + float2( 0.0,  d.y)).rgb;

    // FidelityFX CAS adaptive contrast sharpening weight
    float3 mn = min(min(min(dL, e), min(f, b)), h);
    float3 mx = max(max(max(dL, e), max(f, b)), h);
    float3 invMx = 1.0 / max(mx, float3(1e-5));
    float3 amp = saturate(min(mn, 1.0 - mx) * invMx);
    amp = sqrt(amp);

    float peak = -1.0 / mix(8.0, 5.0, sharp);
    float3 w = amp * peak;
    float3 rcpWeight = 1.0 / (1.0 + 4.0 * w);
    float3 outColor = saturate((e + (b + dL + f + h) * w) * rcpWeight);
    return float4(outColor, 1.0);
}
"""

private struct CasUniforms {
    var sharpness: Float
    var invTexW: Float
    var invTexH: Float
    var pad: Float = 0
}

// MARK: - Native AppKit MTKView + Full Input Capture + Drag-and-Drop

public final class MetalStreamNSView: MTKView, MTKViewDelegate, NSTextInputClient {
    public weak var session: NativeStreamSession? {
        didSet {
            lastCopiedFrameIndex = 0
            if session == nil {
                hasValidFrame = false
            }
        }
    }

    public var streamWidth: Int = 1920
    public var streamHeight: Int = 1080
    public var sharpeningNormalized: Float = 0.30

    public private(set) var inputMode: ControlInputMode = .officeFreePointer
    public private(set) var isPointerLocked: Bool = false

    public var onInputModeChanged: ((ControlInputMode, Bool) -> Void)?
    public var onToggleFullscreenRequested: (() -> Void)?
    public var onDisconnectRequested: (() -> Void)?
    public var onToggleHelpRequested: (() -> Void)?
    public var onFilesDropped: (([URL]) -> Void)?

    // Metal pipeline objects
    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var videoTexture: MTLTexture?
    private var videoTexWidth: Int = 0
    private var videoTexHeight: Int = 0
    private var stagingBGRA: [UInt8] = []
    private var lastCopiedFrameIndex: UInt64 = 0
    private var hasValidFrame: Bool = false

    // Input & IME state
    private var modifierState = SessionModifierState()
    private var cursorHiddenByLock = false
    private var trackingAreaRef: NSTrackingArea?
    private var markedTextStorage = NSMutableAttributedString()
    private var imeCommittedInCurrentKeyDown = false

    public init(frame frameRect: CGRect) {
        let mtlDevice = MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect, device: mtlDevice)
        configureMetal()
        configureInteraction()
    }

    @available(*, unavailable)
    public required init(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    deinit {
        releasePointerLock(notify: false)
    }

    private func configureMetal() {
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        enableSetNeedsDisplay = false
        isPaused = false
        preferredFramesPerSecond = 120
        delegate = self

        guard let dev = device else { return }
        commandQueue = dev.makeCommandQueue()

        do {
            let library = try dev.makeLibrary(source: kMetalCasShaderSource, options: nil)
            guard let vFn = library.makeFunction(name: "rd_fullscreen_vertex"),
                  let fFn = library.makeFunction(name: "rd_cas_fragment") else {
                return
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vFn
            desc.fragmentFunction = fFn
            desc.colorAttachments[0].pixelFormat = colorPixelFormat
            pipelineState = try dev.makeRenderPipelineState(descriptor: desc)
        } catch {
            pipelineState = nil
        }
    }

    private func configureInteraction() {
        registerForDraggedTypes([.fileURL])
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public func focusSurface() {
        window?.makeFirstResponder(self)
    }

    public func currentPixelSize() -> (width: Int, height: Int) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let w = max(1, Int((bounds.width * scale).rounded()))
        let h = max(1, Int((bounds.height * scale).rounded()))
        return (w, h)
    }

    public func setInputMode(_ mode: ControlInputMode, autoLockIfInside: Bool = false) {
        inputMode = mode
        if mode == .officeFreePointer {
            releasePointerLock(notify: false)
        } else if autoLockIfInside {
            engagePointerLock()
        }
        onInputModeChanged?(inputMode, isPointerLocked)
    }

    public func engagePointerLock() {
        guard inputMode == .gameRelativeLock, !isPointerLocked else { return }
        CGAssociateMouseAndMouseCursorPosition(boolean_t(0))
        if !cursorHiddenByLock {
            NSCursor.hide()
            cursorHiddenByLock = true
        }
        isPointerLocked = true
        onInputModeChanged?(inputMode, isPointerLocked)
    }

    public func releasePointerLock(notify: Bool = true) {
        let wasLocked = isPointerLocked
        if isPointerLocked {
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
            isPointerLocked = false
        }
        if cursorHiddenByLock {
            NSCursor.unhide()
            cursorHiddenByLock = false
        }
        modifierState.reset()
        if notify && wasLocked {
            onInputModeChanged?(inputMode, isPointerLocked)
        }
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        let w = max(1, Int(size.width.rounded()))
        let h = max(1, Int(size.height.rounded()))
        session?.resize(pixelWidth: w, pixelHeight: h)
    }

    public func draw(in view: MTKView) {
        pullLatestFrameIfAvailable()

        guard let drawable = currentDrawable,
              let rpd = currentRenderPassDescriptor,
              let queue = commandQueue,
              let cmdBuf = queue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        if hasValidFrame, let pipeline = pipelineState, let tex = videoTexture {
            let drawW = max(1, Int(drawableSize.width.rounded()))
            let drawH = max(1, Int(drawableSize.height.rounded()))
            let rect = StreamViewportMapper.computeLetterboxRect(
                hostWidth: drawW,
                hostHeight: drawH,
                streamWidth: max(1, videoTexWidth),
                streamHeight: max(1, videoTexHeight)
            )
            encoder.setViewport(MTLViewport(
                originX: Double(rect.offsetX),
                originY: Double(rect.offsetY),
                width: Double(rect.drawWidth),
                height: Double(rect.drawHeight),
                znear: 0.0,
                zfar: 1.0
            ))
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(tex, index: 0)
            var uniforms = CasUniforms(
                sharpness: min(max(sharpeningNormalized, 0.0), 1.0),
                invTexW: 1.0 / Float(max(1, videoTexWidth)),
                invTexH: 1.0 / Float(max(1, videoTexHeight))
            )
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CasUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        encoder.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    private func pullLatestFrameIfAvailable() {
        guard let session, session.isStarted, let dev = device else { return }

        let targetW = max(streamWidth, videoTexWidth > 0 ? videoTexWidth : 1920)
        let targetH = max(streamHeight, videoTexHeight > 0 ? videoTexHeight : 1080)
        let minCap = max(targetW * targetH * 4, 3840 * 2160 * 4)
        if stagingBGRA.count < minCap {
            stagingBGRA = [UInt8](repeating: 0, count: minCap)
        }

        let (copied, info) = stagingBGRA.withUnsafeMutableBufferPointer { buf -> (Int32, VideoFrameInfo) in
            guard let base = buf.baseAddress else { return (0, VideoFrameInfo()) }
            return session.copyLatestFrame(
                lastSeenFrameIndex: lastCopiedFrameIndex,
                destinationBGRA: base,
                capacityBytes: Int32(min(buf.count, Int(Int32.max)))
            )
        }

        guard copied > 0, info.width > 0, info.height > 0, info.frameIndex != lastCopiedFrameIndex else {
            return
        }

        let w = Int(info.width)
        let h = Int(info.height)
        let strideBytes = info.stride > 0 ? Int(info.stride) : (w * 4)
        guard strideBytes * h <= stagingBGRA.count else { return }

        if videoTexture == nil || videoTexWidth != w || videoTexHeight != h {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: w,
                height: h,
                mipmapped: false
            )
            desc.usage = [.shaderRead]
            videoTexture = dev.makeTexture(descriptor: desc)
            videoTexWidth = w
            videoTexHeight = h
            streamWidth = w
            streamHeight = h
        }

        if let tex = videoTexture {
            stagingBGRA.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                tex.replace(
                    region: MTLRegionMake2D(0, 0, w, h),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: strideBytes
                )
            }
            lastCopiedFrameIndex = info.frameIndex
            hasValidFrame = true
        }
    }

    // MARK: - Mouse Input Capture

    private func sendAbsolutePointer(from event: NSEvent) {
        guard let session, session.isStarted else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let hostW = max(1, Int(bounds.width.rounded()))
        let hostH = max(1, Int(bounds.height.rounded()))
        // AppKit origin is bottom-left; stream origin is top-left.
        let clientX = Double(pt.x)
        let clientY = Double(bounds.height - pt.y)
        let refW = max(1, streamWidth)
        let refH = max(1, streamHeight)
        let (sx, sy) = StreamViewportMapper.mapClientToStream(
            clientX: clientX,
            clientY: clientY,
            hostWidth: hostW,
            hostHeight: hostH,
            streamWidth: refW,
            streamHeight: refH
        )
        session.sendMousePosition(x: sx, y: sy, refWidth: Int16(min(refW, Int(Int16.max))), refHeight: Int16(min(refH, Int(Int16.max))))
    }

    private func sendRelativePointer(from event: NSEvent) {
        guard let session, session.isStarted else { return }
        let dx = Int16(clamping: Int(event.deltaX.rounded()))
        let dy = Int16(clamping: Int(event.deltaY.rounded()))
        if dx != 0 || dy != 0 {
            session.sendMouseMove(dx: dx, dy: dy)
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        if isPointerLocked {
            sendRelativePointer(from: event)
        } else {
            sendAbsolutePointer(from: event)
        }
    }

    public override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    public override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    public override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    public override func mouseDown(with event: NSEvent) {
        focusSurface()
        if inputMode == .gameRelativeLock && !isPointerLocked {
            engagePointerLock()
            return
        }
        if !isPointerLocked { sendAbsolutePointer(from: event) }
        session?.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: StreamCoreBridge.btnLeft)
    }

    public override func mouseUp(with event: NSEvent) {
        if !isPointerLocked { sendAbsolutePointer(from: event) }
        session?.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnLeft)
    }

    public override func rightMouseDown(with event: NSEvent) {
        focusSurface()
        if !isPointerLocked { sendAbsolutePointer(from: event) }
        session?.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: StreamCoreBridge.btnRight)
    }

    public override func rightMouseUp(with event: NSEvent) {
        if !isPointerLocked { sendAbsolutePointer(from: event) }
        session?.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnRight)
    }

    public override func otherMouseDown(with event: NSEvent) {
        focusSurface()
        if !isPointerLocked { sendAbsolutePointer(from: event) }
        if let btn = mapOtherMouseButton(event.buttonNumber) {
            session?.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: btn)
        }
    }

    public override func otherMouseUp(with event: NSEvent) {
        if !isPointerLocked { sendAbsolutePointer(from: event) }
        if let btn = mapOtherMouseButton(event.buttonNumber) {
            session?.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: btn)
        }
    }

    private func mapOtherMouseButton(_ buttonNumber: Int) -> Int32? {
        switch buttonNumber {
        case 2: return StreamCoreBridge.btnMiddle
        case 3: return StreamCoreBridge.btnX1
        case 4: return StreamCoreBridge.btnX2
        default: return nil
        }
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let session, session.isStarted else { return }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 4.0 : 120.0
        let dy = Int16(clamping: Int((event.scrollingDeltaY * scale).rounded()))
        let dx = Int16(clamping: Int((-event.scrollingDeltaX * scale).rounded()))
        if dy != 0 { session.sendScrollV(dy) }
        if dx != 0 { session.sendScrollH(dx) }
    }

    // MARK: - Keyboard & IME Capture

    public override func keyDown(with event: NSEvent) {
        let keyCode = CGKeyCode(event.keyCode)
        let cgFlags = Self.cgEventFlags(from: event.modifierFlags)

        if let mapped = MacKeyMapper.mapKeyCode(keyCode) {
            let shortcut = SessionInputPolicy.resolveShortcut(
                vkCode: Int(mapped.vkCode),
                isKeyDown: true,
                ctrlDown: cgFlags.contains(.maskControl),
                altDown: cgFlags.contains(.maskAlternate),
                shiftDown: cgFlags.contains(.maskShift),
                isPointerLocked: isPointerLocked
            )
            if handleShortcut(shortcut) { return }

            if SessionInputPolicy.shouldIgnoreKeyInOfficeMode(vkCode: Int(mapped.vkCode), isPointerLocked: isPointerLocked) {
                return
            }

            // Allow IME composition when no control/command/alt shortcut modifier is pressed
            let hasShortcutModifier = cgFlags.contains(.maskControl) || cgFlags.contains(.maskAlternate) || cgFlags.contains(.maskCommand)
            if !hasShortcutModifier && !isPointerLocked {
                imeCommittedInCurrentKeyDown = false
                interpretKeyEvents([event])
                if imeCommittedInCurrentKeyDown || hasMarkedText() {
                    return
                }
            }

            let mods = MacKeyMapper.moonlightModifiers(from: cgFlags, isExtended: mapped.isExtended)
            session?.sendKeyEvent(vkCode: mapped.moonlightKeyCode, keyAction: StreamCoreBridge.keyDown, modifiers: mods)
        }
    }

    public override func keyUp(with event: NSEvent) {
        let keyCode = CGKeyCode(event.keyCode)
        let cgFlags = Self.cgEventFlags(from: event.modifierFlags)
        guard let mapped = MacKeyMapper.mapKeyCode(keyCode) else { return }
        if SessionInputPolicy.shouldIgnoreKeyInOfficeMode(vkCode: Int(mapped.vkCode), isPointerLocked: isPointerLocked) {
            return
        }
        let mods = MacKeyMapper.moonlightModifiers(from: cgFlags, isExtended: mapped.isExtended)
        session?.sendKeyEvent(vkCode: mapped.moonlightKeyCode, keyAction: StreamCoreBridge.keyUp, modifiers: mods)
    }

    public override func flagsChanged(with event: NSEvent) {
        let keyCode = CGKeyCode(event.keyCode)
        let cgFlags = Self.cgEventFlags(from: event.modifierFlags)
        guard let mapped = MacKeyMapper.mapKeyCode(keyCode),
              let isDown = MacKeyMapper.isModifierPressed(keyCode: keyCode, flags: cgFlags) else {
            return
        }

        modifierState.update(normalizedVk: Int(mapped.vkCode), isDown: isDown)

        if isDown {
            let shortcut = SessionInputPolicy.resolveShortcut(
                vkCode: Int(mapped.vkCode),
                isKeyDown: true,
                ctrlDown: cgFlags.contains(.maskControl),
                altDown: cgFlags.contains(.maskAlternate),
                shiftDown: cgFlags.contains(.maskShift),
                isPointerLocked: isPointerLocked
            )
            if handleShortcut(shortcut) { return }
        }

        if SessionInputPolicy.shouldIgnoreKeyInOfficeMode(vkCode: Int(mapped.vkCode), isPointerLocked: isPointerLocked) {
            return
        }

        let mods = MacKeyMapper.moonlightModifiers(from: cgFlags, isExtended: mapped.isExtended)
        let action: Int8 = isDown ? StreamCoreBridge.keyDown : StreamCoreBridge.keyUp
        session?.sendKeyEvent(vkCode: mapped.moonlightKeyCode, keyAction: action, modifiers: mods)
    }

    private func handleShortcut(_ action: SessionShortcutAction) -> Bool {
        switch action {
        case .none:
            return false
        case .releasePointerLock:
            releasePointerLock(notify: true)
            return true
        case .toggleInputMode:
            let next: ControlInputMode = (inputMode == .officeFreePointer) ? .gameRelativeLock : .officeFreePointer
            setInputMode(next, autoLockIfInside: next == .gameRelativeLock)
            return true
        case .toggleFullscreen:
            onToggleFullscreenRequested?()
            return true
        case .toggleHelpOverlay:
            onToggleHelpRequested?()
            return true
        case .disconnectSession:
            onDisconnectRequested?()
            return true
        }
    }

    private static func cgEventFlags(from flags: NSEvent.ModifierFlags) -> CGEventFlags {
        var out = CGEventFlags()
        if flags.contains(.shift) { out.insert(.maskShift) }
        if flags.contains(.control) { out.insert(.maskControl) }
        if flags.contains(.option) { out.insert(.maskAlternate) }
        if flags.contains(.command) { out.insert(.maskCommand) }
        if flags.contains(.capsLock) { out.insert(.maskAlphaShift) }
        return out
    }

    // MARK: - NSTextInputClient (IME UTF-8 Text)

    public func insertText(_ string: Any, replacementRange: NSRange) {
        let text: String
        if let attr = string as? NSAttributedString {
            text = attr.string
        } else if let str = string as? String {
            text = str
        } else {
            return
        }
        markedTextStorage.setAttributedString(NSAttributedString(string: ""))
        // Only send via UTF-8 text injection for multi-byte / IME characters; pure ASCII falls through to key events
        if text.unicodeScalars.contains(where: { $0.value > 0x7E }) {
            imeCommittedInCurrentKeyDown = true
            session?.sendUtf8Text(text)
        }
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let attr = string as? NSAttributedString {
            markedTextStorage.setAttributedString(attr)
        } else if let str = string as? String {
            markedTextStorage.setAttributedString(NSAttributedString(string: str))
        }
    }

    public func unmarkText() {
        markedTextStorage.setAttributedString(NSAttributedString(string: ""))
    }

    public func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    public func markedRange() -> NSRange {
        markedTextStorage.length > 0 ? NSRange(location: 0, length: markedTextStorage.length) : NSRange(location: NSNotFound, length: 0)
    }
    public func hasMarkedText() -> Bool { markedTextStorage.length > 0 }
    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let win = window else { return .zero }
        return win.convertToScreen(NSRect(x: bounds.midX, y: bounds.midY, width: 1, height: 20))
    }
    public func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    public override func doCommand(by selector: Selector) {
        // Ignore AppKit default editing commands so raw keyDown handles arrows/backspace/enter
    }

    // MARK: - Drag-and-Drop File Upload (NSDraggingDestination)

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let hasFiles = sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return hasFiles ? .copy : []
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else {
            return false
        }
        onFilesDropped?(urls)
        return true
    }
}

// MARK: - SwiftUI Bridge

public struct MetalStreamView: NSViewRepresentable {
    public let session: NativeStreamSession?
    public let streamWidth: Int
    public let streamHeight: Int
    public let sharpeningPercent: Int
    public let onViewCreated: (MetalStreamNSView) -> Void

    public init(
        session: NativeStreamSession?,
        streamWidth: Int,
        streamHeight: Int,
        sharpeningPercent: Int,
        onViewCreated: @escaping (MetalStreamNSView) -> Void
    ) {
        self.session = session
        self.streamWidth = streamWidth
        self.streamHeight = streamHeight
        self.sharpeningPercent = sharpeningPercent
        self.onViewCreated = onViewCreated
    }

    public func makeNSView(context: Context) -> MetalStreamNSView {
        let view = MetalStreamNSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 760))
        view.session = session
        view.streamWidth = streamWidth
        view.streamHeight = streamHeight
        view.sharpeningNormalized = Float(sharpeningPercent) / 100.0
        DispatchQueue.main.async {
            onViewCreated(view)
        }
        return view
    }

    public func updateNSView(_ nsView: MetalStreamNSView, context: Context) {
        if nsView.session !== session {
            nsView.session = session
        }
        if nsView.streamWidth != streamWidth || nsView.streamHeight != streamHeight {
            nsView.streamWidth = streamWidth
            nsView.streamHeight = streamHeight
        }
        nsView.sharpeningNormalized = Float(sharpeningPercent) / 100.0
    }
}
