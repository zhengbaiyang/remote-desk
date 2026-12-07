import SwiftUI
import UIKit
import Metal
import MetalKit
import CoreGraphics
import CoreVideo
import RemoteDeskCore

// MARK: - Touch Interaction Mode

public enum IOSTouchMode: String, CaseIterable, Identifiable, Sendable {
    case trackpad = "trackpad"
    case directTouch = "directTouch"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .trackpad: return "鼠标模式"
        case .directTouch: return "触控模式"
        }
    }

    public var iconName: String {
        switch self {
        case .trackpad: return "cursorarrow.motionlines"
        case .directTouch: return "hand.tap.fill"
        }
    }
}

// MARK: - Runtime Metal Shader Source (BGRA8Unorm + AMD FidelityFX CAS + Zoom/Pan Quad)

private let kIOSMetalCasShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct VertexUniforms {
    float2 scale;
    float2 offset;
};

struct CasUniforms {
    float sharpness;
    float invTexW;
    float invTexH;
    float isFullRange;
};

vertex VertexOut rd_fullscreen_vertex(
    uint vid [[vertex_id]],
    constant VertexUniforms& vu [[buffer(0)]]
) {
    constexpr float2 corners[4] = {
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
    out.position = float4(vu.offset + corners[vid] * vu.scale, 0.0, 1.0);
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

    float2 d = float2(u.invTexW, u.invTexH);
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

inline float3 rd_nv12_sample_rgb(
    texture2d<float> yTex,
    texture2d<float> uvTex,
    sampler s,
    float2 uv,
    float isFullRange
) {
    float yRaw = yTex.sample(s, uv).r;
    float2 uvRaw = uvTex.sample(s, uv).rg;
    float y;
    float cb;
    float cr;
    if (isFullRange > 0.5) {
        y = yRaw;
        cb = uvRaw.x - 0.5;
        cr = uvRaw.y - 0.5;
    } else {
        y = (yRaw - (16.0 / 255.0)) * (255.0 / 219.0);
        cb = (uvRaw.x - (128.0 / 255.0)) * (255.0 / 224.0);
        cr = (uvRaw.y - (128.0 / 255.0)) * (255.0 / 224.0);
    }
    float r = y + 1.5748 * cr;
    float g = y - 0.187324 * cb - 0.468124 * cr;
    float b = y + 1.8556 * cb;
    return saturate(float3(r, g, b));
}

fragment float4 rd_nv12_cas_fragment(
    VertexOut in [[stage_in]],
    texture2d<float> yTex [[texture(0)]],
    texture2d<float> uvTex [[texture(1)]],
    constant CasUniforms& u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float3 e = rd_nv12_sample_rgb(yTex, uvTex, s, in.texCoord, u.isFullRange);
    float sharp = clamp(u.sharpness, 0.0, 1.0);
    if (sharp <= 0.001) {
        return float4(e, 1.0);
    }

    float2 d = float2(u.invTexW, u.invTexH);
    float3 b = rd_nv12_sample_rgb(yTex, uvTex, s, in.texCoord + float2( 0.0, -d.y), u.isFullRange);
    float3 dL = rd_nv12_sample_rgb(yTex, uvTex, s, in.texCoord + float2(-d.x,  0.0), u.isFullRange);
    float3 f = rd_nv12_sample_rgb(yTex, uvTex, s, in.texCoord + float2( d.x,  0.0), u.isFullRange);
    float3 h = rd_nv12_sample_rgb(yTex, uvTex, s, in.texCoord + float2( 0.0,  d.y), u.isFullRange);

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

private struct IOSVertexUniforms {
    var scaleX: Float
    var scaleY: Float
    var offsetX: Float
    var offsetY: Float
}

private struct IOSCasUniforms {
    var sharpness: Float
    var invTexW: Float
    var invTexH: Float
    var isFullRange: Float
}

// MARK: - Hidden IME Proxy UITextField

private final class RemoteImeTextField: UITextField {
    var onDeleteBackwardEmpty: (() -> Void)?

    override func deleteBackward() {
        let hasMarked = markedTextRange != nil
        let currentText = text ?? ""
        if !hasMarked && currentText.count <= 1 {
            onDeleteBackwardEmpty?()
            text = " "
            return
        }
        super.deleteBackward()
    }
}

// MARK: - Native UIKit MTKView + Touch / Trackpad / IME / Hardware Keyboard

public final class IOSMetalStreamUIView: MTKView, MTKViewDelegate, UIGestureRecognizerDelegate, UITextFieldDelegate {
    public weak var session: NativeStreamSession? {
        didSet {
            lastCopiedFrameIndex = 0
            needsRedraw = true
            if session == nil {
                cancelActiveTouchInteraction(releasingOn: oldValue)
                hasValidFrame = false
                activeYTexture = nil
                activeUvTexture = nil
                activeYCvTex = nil
                activeUvCvTex = nil
                isNv12Frame = false
            }
        }
    }

    public var streamWidth: Int = 1920 {
        didSet { clampVirtualCursor() }
    }
    public var streamHeight: Int = 1080 {
        didSet { clampVirtualCursor() }
    }
    public var sharpeningNormalized: Float = 0.30 {
        didSet { needsRedraw = true }
    }

    public var touchMode: IOSTouchMode = .directTouch {
        didSet {
            if oldValue != touchMode {
                cancelActiveTouchInteraction()
            }
            updateTrackpadGestureEnabledState()
            updateVirtualCursorVisibility()
        }
    }
    public var trackpadSensitivity: CGFloat = 1.25
    public var stickyModifiers: IOSStickyModifiers = IOSStickyModifiers()

    public var onZoomChanged: ((CGFloat) -> Void)?
    public var onImeActiveChanged: ((Bool) -> Void)?
    public var onStickyModifiersConsumed: ((IOSStickyModifiers) -> Void)?

    // Metal pipeline
    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var nv12PipelineState: MTLRenderPipelineState?
    private var textureCache: CVMetalTextureCache?
    private var videoTexture: MTLTexture?
    private var activeYTexture: MTLTexture?
    private var activeUvTexture: MTLTexture?
    private var activeYCvTex: CVMetalTexture?
    private var activeUvCvTex: CVMetalTexture?
    private var activeIsFullRange: Bool = true
    private var isNv12Frame: Bool = false
    private var videoTexWidth: Int = 0
    private var videoTexHeight: Int = 0
    private var stagingBGRA: [UInt8] = []
    private var lastCopiedFrameIndex: UInt64 = 0
    private var hasValidFrame: Bool = false
    private var needsRedraw: Bool = true

    // Viewport zoom & pan
    public private(set) var zoomScale: CGFloat = 1.0
    public private(set) var panOffset: CGSize = .zero
    private var pinchStartScale: CGFloat = 1.0
    private var pinchStartPan: CGSize = .zero
    private var pinchStartLocation: CGPoint = .zero
    private var isPinchZooming: Bool = false

    // Trackpad virtual cursor (in stream pixel coordinates)
    private var virtualCursorStreamPos: CGPoint = CGPoint(x: 960, y: 540)
    private var lastTrackpadPanPoint: CGPoint = .zero
    private var isDoubleTapDragging: Bool = false
    private let virtualCursorLayer = CAShapeLayer()

    // Direct touch state machine & visual feedback
    private enum DirectTouchPhase {
        case idle
        case pending(touch: UITouch, startPoint: CGPoint)
        case dragging(touch: UITouch)
        case rightClickTriggered(touch: UITouch)
        case multiTouchSuppressed
    }

    private var directTouchPhase: DirectTouchPhase = .idle
    private var directLongPressWorkItem: DispatchWorkItem?
    private var activeDirectTouches: Set<UITouch> = []
    private let dragIndicatorLayer = CAShapeLayer()
    private static let directDragThresholdPt: CGFloat = 6.0

    // Gestures
    private var singleTapGR: UITapGestureRecognizer!
    private var twoFingerTapGR: UITapGestureRecognizer!
    private var longPressRightGR: UILongPressGestureRecognizer!
    private var doubleTapDragGR: UILongPressGestureRecognizer!
    private var oneFingerPanGR: UIPanGestureRecognizer!
    private var twoFingerScrollGR: UIPanGestureRecognizer!
    private var threeFingerPanGR: UIPanGestureRecognizer!
    private var pinchGR: UIPinchGestureRecognizer!
    private var lastScrollTranslation: CGPoint = .zero
    private var threeFingerStartPan: CGSize = .zero

    // Software IME keyboard proxy
    private let imeField = RemoteImeTextField(frame: CGRect(x: -20, y: -20, width: 2, height: 2))
    private static let sentinelPrefix = " "
    private var isResettingImeText = false

    public init(frame frameRect: CGRect) {
        let mtlDevice = MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect, device: mtlDevice)
        configureMetal()
        configureVirtualCursorOverlay()
        configureDragIndicatorOverlay()
        configureImeProxy()
        configureGestures()
    }

    deinit {
        directLongPressWorkItem?.cancel()
    }

    @available(*, unavailable)
    public required init(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    public override var canBecomeFirstResponder: Bool { true }

    public override func layoutSubviews() {
        super.layoutSubviews()
        clampPanOffset()
        updateVirtualCursorLayerPosition()
    }

    private func configureMetal() {
        backgroundColor = .black
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        enableSetNeedsDisplay = false
        isPaused = false
        preferredFramesPerSecond = 120
        isMultipleTouchEnabled = true
        delegate = self

        guard let dev = device else { return }
        commandQueue = dev.makeCommandQueue()
        var cache: CVMetalTextureCache?
        if CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache) == kCVReturnSuccess {
            textureCache = cache
        }

        do {
            let library = try dev.makeLibrary(source: kIOSMetalCasShaderSource, options: nil)
            if let vFn = library.makeFunction(name: "rd_fullscreen_vertex"),
               let fFn = library.makeFunction(name: "rd_cas_fragment") {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vFn
                desc.fragmentFunction = fFn
                desc.colorAttachments[0].pixelFormat = colorPixelFormat
                pipelineState = try dev.makeRenderPipelineState(descriptor: desc)
            }
            if let vFn = library.makeFunction(name: "rd_fullscreen_vertex"),
               let nv12Fn = library.makeFunction(name: "rd_nv12_cas_fragment") {
                let nv12Desc = MTLRenderPipelineDescriptor()
                nv12Desc.vertexFunction = vFn
                nv12Desc.fragmentFunction = nv12Fn
                nv12Desc.colorAttachments[0].pixelFormat = colorPixelFormat
                nv12PipelineState = try dev.makeRenderPipelineState(descriptor: nv12Desc)
            }
        } catch {
            pipelineState = nil
            nv12PipelineState = nil
        }
    }

    private func configureVirtualCursorOverlay() {
        let arrow = UIBezierPath()
        arrow.move(to: CGPoint(x: 0, y: 0))
        arrow.addLine(to: CGPoint(x: 0, y: 18))
        arrow.addLine(to: CGPoint(x: 4.5, y: 14))
        arrow.addLine(to: CGPoint(x: 8.2, y: 21))
        arrow.addLine(to: CGPoint(x: 10.6, y: 19.8))
        arrow.addLine(to: CGPoint(x: 7.0, y: 12.8))
        arrow.addLine(to: CGPoint(x: 12.5, y: 12.5))
        arrow.close()

        virtualCursorLayer.path = arrow.cgPath
        virtualCursorLayer.fillColor = UIColor.white.cgColor
        virtualCursorLayer.strokeColor = UIColor.black.cgColor
        virtualCursorLayer.lineWidth = 1.4
        virtualCursorLayer.shadowColor = UIColor.black.cgColor
        virtualCursorLayer.shadowOpacity = 0.45
        virtualCursorLayer.shadowRadius = 2.0
        virtualCursorLayer.shadowOffset = CGSize(width: 0, height: 1)
        virtualCursorLayer.bounds = CGRect(x: 0, y: 0, width: 14, height: 22)
        virtualCursorLayer.anchorPoint = CGPoint(x: 0, y: 0)
        layer.addSublayer(virtualCursorLayer)
        updateVirtualCursorVisibility()
    }

    private func configureDragIndicatorOverlay() {
        let size: CGFloat = 22
        dragIndicatorLayer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        dragIndicatorLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        dragIndicatorLayer.path = UIBezierPath(ovalIn: dragIndicatorLayer.bounds).cgPath
        dragIndicatorLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.22).cgColor
        dragIndicatorLayer.strokeColor = UIColor.white.withAlphaComponent(0.88).cgColor
        dragIndicatorLayer.lineWidth = 1.8
        dragIndicatorLayer.shadowColor = UIColor.black.cgColor
        dragIndicatorLayer.shadowOpacity = 0.35
        dragIndicatorLayer.shadowRadius = 3.0
        dragIndicatorLayer.shadowOffset = .zero
        dragIndicatorLayer.isHidden = true
        layer.addSublayer(dragIndicatorLayer)
    }

    private func configureImeProxy() {
        imeField.alpha = 0.01
        imeField.backgroundColor = .clear
        imeField.textColor = .clear
        imeField.tintColor = .clear
        imeField.autocorrectionType = .default
        imeField.autocapitalizationType = .none
        imeField.spellCheckingType = .no
        imeField.smartQuotesType = .no
        imeField.smartDashesType = .no
        imeField.returnKeyType = .default
        imeField.text = Self.sentinelPrefix
        imeField.delegate = self
        imeField.addTarget(self, action: #selector(imeEditingChanged), for: .editingChanged)
        imeField.addTarget(self, action: #selector(imeEditingDidEnd), for: .editingDidEnd)
        imeField.onDeleteBackwardEmpty = { [weak self] in
            self?.sendBackspaceKey()
        }
        addSubview(imeField)
    }

    private func configureGestures() {
        singleTapGR = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTapGR.numberOfTapsRequired = 1
        singleTapGR.numberOfTouchesRequired = 1
        singleTapGR.delegate = self

        twoFingerTapGR = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        twoFingerTapGR.numberOfTapsRequired = 1
        twoFingerTapGR.numberOfTouchesRequired = 2
        twoFingerTapGR.delegate = self

        longPressRightGR = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPressRightClick(_:)))
        longPressRightGR.numberOfTouchesRequired = 1
        longPressRightGR.numberOfTapsRequired = 0
        longPressRightGR.minimumPressDuration = 0.45
        longPressRightGR.allowableMovement = 14
        longPressRightGR.delegate = self

        doubleTapDragGR = UILongPressGestureRecognizer(target: self, action: #selector(handleDoubleTapAndDrag(_:)))
        doubleTapDragGR.numberOfTouchesRequired = 1
        doubleTapDragGR.numberOfTapsRequired = 1
        doubleTapDragGR.minimumPressDuration = 0.08
        doubleTapDragGR.allowableMovement = 100
        doubleTapDragGR.delegate = self

        oneFingerPanGR = UIPanGestureRecognizer(target: self, action: #selector(handleOneFingerPan(_:)))
        oneFingerPanGR.minimumNumberOfTouches = 1
        oneFingerPanGR.maximumNumberOfTouches = 1
        oneFingerPanGR.delegate = self

        twoFingerScrollGR = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerScroll(_:)))
        twoFingerScrollGR.minimumNumberOfTouches = 2
        twoFingerScrollGR.maximumNumberOfTouches = 2
        twoFingerScrollGR.delegate = self

        threeFingerPanGR = UIPanGestureRecognizer(target: self, action: #selector(handleThreeFingerPan(_:)))
        threeFingerPanGR.minimumNumberOfTouches = 3
        threeFingerPanGR.maximumNumberOfTouches = 3
        threeFingerPanGR.delegate = self

        pinchGR = UIPinchGestureRecognizer(target: self, action: #selector(handlePinchZoom(_:)))
        pinchGR.delegate = self

        addGestureRecognizer(singleTapGR)
        addGestureRecognizer(twoFingerTapGR)
        addGestureRecognizer(longPressRightGR)
        addGestureRecognizer(doubleTapDragGR)
        addGestureRecognizer(oneFingerPanGR)
        addGestureRecognizer(twoFingerScrollGR)
        addGestureRecognizer(threeFingerPanGR)
        addGestureRecognizer(pinchGR)

        updateTrackpadGestureEnabledState()
    }

    private func updateTrackpadGestureEnabledState() {
        let isTrackpad = (touchMode == .trackpad)
        singleTapGR?.isEnabled = isTrackpad
        longPressRightGR?.isEnabled = isTrackpad
        doubleTapDragGR?.isEnabled = isTrackpad
        oneFingerPanGR?.isEnabled = isTrackpad
    }

    // MARK: - Public Controls

    public func currentPixelSize() -> (width: Int, height: Int) {
        let scale = window?.screen.scale ?? UIScreen.main.scale
        let w = max(1, Int((bounds.width * scale).rounded()))
        let h = max(1, Int((bounds.height * scale).rounded()))
        return (w, h)
    }

    public func resetZoom() {
        zoomScale = 1.0
        panOffset = .zero
        needsRedraw = true
        updateVirtualCursorLayerPosition()
        onZoomChanged?(zoomScale)
    }

    public func setImeKeyboardVisible(_ visible: Bool) {
        if visible {
            imeField.text = Self.sentinelPrefix
            imeField.becomeFirstResponder()
            onImeActiveChanged?(true)
        } else {
            imeField.resignFirstResponder()
            becomeFirstResponder()
            onImeActiveChanged?(false)
        }
    }

    public func focusHardwareKeyboard() {
        if !imeField.isFirstResponder {
            becomeFirstResponder()
        }
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        let w = max(1, Int(size.width.rounded()))
        let h = max(1, Int(size.height.rounded()))
        needsRedraw = true
        session?.resize(pixelWidth: w, pixelHeight: h)
        DispatchQueue.main.async { [weak self] in
            self?.updateVirtualCursorLayerPosition()
        }
    }

    public func draw(in view: MTKView) {
        let gotNewFrame = pullLatestFrameIfAvailable()
        if !gotNewFrame && !needsRedraw && hasValidFrame {
            return
        }

        guard let drawable = currentDrawable,
              let rpd = currentRenderPassDescriptor,
              let queue = commandQueue,
              let cmdBuf = queue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        if hasValidFrame, videoTexWidth > 0, videoTexHeight > 0 {
            let activePipeline: MTLRenderPipelineState?
            if isNv12Frame {
                activePipeline = (activeYTexture != nil && activeUvTexture != nil) ? nv12PipelineState : nil
            } else {
                activePipeline = (videoTexture != nil) ? pipelineState : nil
            }

            if let pipeline = activePipeline {
                let drawW = max(1, Int(drawableSize.width.rounded()))
                let drawH = max(1, Int(drawableSize.height.rounded()))
                let rect = StreamViewportMapper.computeLetterboxRect(
                    hostWidth: drawW,
                    hostHeight: drawH,
                    streamWidth: max(1, videoTexWidth),
                    streamHeight: max(1, videoTexHeight)
                )
                encoder.setViewport(MTLViewport(
                    originX: 0,
                    originY: 0,
                    width: Double(drawW),
                    height: Double(drawH),
                    znear: 0.0,
                    zfar: 1.0
                ))
                encoder.setRenderPipelineState(pipeline)

                let scaleFactor = contentScaleFactor > 0 ? contentScaleFactor : UIScreen.main.scale
                let baseScaleX = Float(rect.drawWidth) / Float(drawW)
                let baseScaleY = Float(rect.drawHeight) / Float(drawH)
                let panXNorm = Float(panOffset.width * scaleFactor * 2.0) / Float(drawW)
                let panYNorm = -Float(panOffset.height * scaleFactor * 2.0) / Float(drawH)
                var vUniforms = IOSVertexUniforms(
                    scaleX: baseScaleX * Float(zoomScale),
                    scaleY: baseScaleY * Float(zoomScale),
                    offsetX: panXNorm,
                    offsetY: panYNorm
                )
                encoder.setVertexBytes(&vUniforms, length: MemoryLayout<IOSVertexUniforms>.stride, index: 0)

                if isNv12Frame {
                    encoder.setFragmentTexture(activeYTexture, index: 0)
                    encoder.setFragmentTexture(activeUvTexture, index: 1)
                } else {
                    encoder.setFragmentTexture(videoTexture, index: 0)
                }
                var cUniforms = IOSCasUniforms(
                    sharpness: min(max(sharpeningNormalized, 0.0), 1.0),
                    invTexW: 1.0 / Float(max(1, videoTexWidth)),
                    invTexH: 1.0 / Float(max(1, videoTexHeight)),
                    isFullRange: activeIsFullRange ? 1.0 : 0.0
                )
                encoder.setFragmentBytes(&cUniforms, length: MemoryLayout<IOSCasUniforms>.stride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }

        encoder.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
        needsRedraw = false
    }

    @discardableResult
    private func pullLatestFrameIfAvailable() -> Bool {
        guard let session, session.isStarted, let dev = device else { return false }

        // Fast zero-copy path: bind VideoToolbox CVPixelBuffer directly via CVMetalTextureCache
        if let cache = textureCache,
           let acquired = session.acquireLatestPixelBuffer(after: lastCopiedFrameIndex) {
            let pb = acquired.pixelBuffer
            let info = acquired.info
            let w = CVPixelBufferGetWidth(pb)
            let h = CVPixelBufferGetHeight(pb)
            guard w > 0, h > 0 else { return false }

            let planeCount = CVPixelBufferGetPlaneCount(pb)
            if planeCount >= 2 {
                let yW = CVPixelBufferGetWidthOfPlane(pb, 0)
                let yH = CVPixelBufferGetHeightOfPlane(pb, 0)
                let uvW = CVPixelBufferGetWidthOfPlane(pb, 1)
                let uvH = CVPixelBufferGetHeightOfPlane(pb, 1)
                var yCvTex: CVMetalTexture?
                var uvCvTex: CVMetalTexture?
                let rcY = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    cache,
                    pb,
                    nil,
                    .r8Unorm,
                    yW,
                    yH,
                    0,
                    &yCvTex
                )
                let rcUv = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    cache,
                    pb,
                    nil,
                    .rg8Unorm,
                    uvW,
                    uvH,
                    1,
                    &uvCvTex
                )
                if rcY == kCVReturnSuccess, rcUv == kCVReturnSuccess,
                   let yCv = yCvTex, let uvCv = uvCvTex,
                   let yMtl = CVMetalTextureGetTexture(yCv),
                   let uvMtl = CVMetalTextureGetTexture(uvCv) {
                    activeYCvTex = yCv
                    activeUvCvTex = uvCv
                    activeYTexture = yMtl
                    activeUvTexture = uvMtl
                    videoTexture = nil
                    isNv12Frame = true
                    activeIsFullRange = CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                    updateStreamDimensionsIfNeeded(w: w, h: h)
                    lastCopiedFrameIndex = info.frameIndex
                    hasValidFrame = true
                    needsRedraw = true
                    return true
                }
            } else {
                var bgraCvTex: CVMetalTexture?
                let rc = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    cache,
                    pb,
                    nil,
                    .bgra8Unorm,
                    w,
                    h,
                    0,
                    &bgraCvTex
                )
                if rc == kCVReturnSuccess,
                   let cv = bgraCvTex,
                   let mtl = CVMetalTextureGetTexture(cv) {
                    activeYCvTex = cv
                    activeUvCvTex = nil
                    activeYTexture = nil
                    activeUvTexture = nil
                    videoTexture = mtl
                    isNv12Frame = false
                    updateStreamDimensionsIfNeeded(w: w, h: h)
                    lastCopiedFrameIndex = info.frameIndex
                    hasValidFrame = true
                    needsRedraw = true
                    return true
                }
            }
        }

        // Legacy BGRA copy fallback (only used if zero-copy symbol is unavailable)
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
            return false
        }

        let w = Int(info.width)
        let h = Int(info.height)
        let strideBytes = info.stride > 0 ? Int(info.stride) : (w * 4)
        guard strideBytes * h <= stagingBGRA.count else { return false }

        if videoTexture == nil || isNv12Frame || videoTexWidth != w || videoTexHeight != h {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: w,
                height: h,
                mipmapped: false
            )
            desc.usage = [.shaderRead]
            videoTexture = dev.makeTexture(descriptor: desc)
            isNv12Frame = false
            activeYTexture = nil
            activeUvTexture = nil
            activeYCvTex = nil
            activeUvCvTex = nil
            updateStreamDimensionsIfNeeded(w: w, h: h)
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
            needsRedraw = true
            return true
        }
        return false
    }

    private func updateStreamDimensionsIfNeeded(w: Int, h: Int) {
        if videoTexWidth != w || videoTexHeight != h {
            videoTexWidth = w
            videoTexHeight = h
            streamWidth = w
            streamHeight = h
            DispatchQueue.main.async { [weak self] in
                self?.clampVirtualCursor()
                self?.updateVirtualCursorLayerPosition()
            }
        }
    }

    // MARK: - Coordinate Mapping & Virtual Cursor

    private func effectiveStreamSize() -> (w: Int, h: Int) {
        let w = max(1, videoTexWidth > 0 ? videoTexWidth : streamWidth)
        let h = max(1, videoTexHeight > 0 ? videoTexHeight : streamHeight)
        return (w, h)
    }

    private func unzoomedViewPoint(from point: CGPoint) -> CGPoint {
        let cx = bounds.width * 0.5
        let cy = bounds.height * 0.5
        let ux = (point.x - cx - panOffset.width) / max(zoomScale, 1.0) + cx
        let uy = (point.y - cy - panOffset.height) / max(zoomScale, 1.0) + cy
        return CGPoint(x: ux, y: uy)
    }

    private func mapViewPointToStream(_ point: CGPoint) -> (Int16, Int16) {
        let hostW = max(1, Int(bounds.width.rounded()))
        let hostH = max(1, Int(bounds.height.rounded()))
        let (refW, refH) = effectiveStreamSize()
        let unzoomed = unzoomedViewPoint(from: point)
        return StreamViewportMapper.mapClientToStream(
            clientX: Double(unzoomed.x),
            clientY: Double(unzoomed.y),
            hostWidth: hostW,
            hostHeight: hostH,
            streamWidth: refW,
            streamHeight: refH
        )
    }

    private func streamPointToViewPoint(_ streamPt: CGPoint) -> CGPoint {
        let hostW = max(1, Int(bounds.width.rounded()))
        let hostH = max(1, Int(bounds.height.rounded()))
        let (refW, refH) = effectiveStreamSize()
        let rect = StreamViewportMapper.computeLetterboxRect(
            hostWidth: hostW,
            hostHeight: hostH,
            streamWidth: refW,
            streamHeight: refH
        )
        let baseX = CGFloat(rect.offsetX) + (streamPt.x / CGFloat(refW)) * CGFloat(rect.drawWidth)
        let baseY = CGFloat(rect.offsetY) + (streamPt.y / CGFloat(refH)) * CGFloat(rect.drawHeight)
        let cx = bounds.width * 0.5
        let cy = bounds.height * 0.5
        let zx = (baseX - cx) * zoomScale + cx + panOffset.width
        let zy = (baseY - cy) * zoomScale + cy + panOffset.height
        return CGPoint(x: zx, y: zy)
    }

    private func clampVirtualCursor() {
        let (refW, refH) = effectiveStreamSize()
        virtualCursorStreamPos.x = min(max(virtualCursorStreamPos.x, 0), CGFloat(max(0, refW - 1)))
        virtualCursorStreamPos.y = min(max(virtualCursorStreamPos.y, 0), CGFloat(max(0, refH - 1)))
    }

    private func updateVirtualCursorVisibility() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        virtualCursorLayer.isHidden = (touchMode != .trackpad)
        CATransaction.commit()
        updateVirtualCursorLayerPosition()
    }

    private func updateVirtualCursorLayerPosition() {
        guard touchMode == .trackpad, bounds.width > 0, bounds.height > 0 else { return }
        let pt = streamPointToViewPoint(virtualCursorStreamPos)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        virtualCursorLayer.position = pt
        CATransaction.commit()
    }

    private func sendCurrentVirtualCursorPosition() {
        guard let session, session.isStarted else { return }
        let (refW, refH) = effectiveStreamSize()
        let x = Int16(clamping: Int(virtualCursorStreamPos.x.rounded()))
        let y = Int16(clamping: Int(virtualCursorStreamPos.y.rounded()))
        session.sendMousePosition(
            x: x,
            y: y,
            refWidth: Int16(min(refW, Int(Int16.max))),
            refHeight: Int16(min(refH, Int(Int16.max)))
        )
    }

    private func sendAbsoluteCursorPosition(at viewPoint: CGPoint) {
        guard let session, session.isStarted else { return }
        let (refW, refH) = effectiveStreamSize()
        let (sx, sy) = mapViewPointToStream(viewPoint)
        virtualCursorStreamPos = CGPoint(x: CGFloat(sx), y: CGFloat(sy))
        session.sendMousePosition(
            x: sx,
            y: sy,
            refWidth: Int16(min(refW, Int(Int16.max))),
            refHeight: Int16(min(refH, Int(Int16.max)))
        )
    }

    // MARK: - Gesture Handlers

    @objc private func handleSingleTap(_ gr: UITapGestureRecognizer) {
        focusHardwareKeyboard()
        guard let session, session.isStarted else { return }
        if touchMode == .directTouch {
            sendAbsoluteCursorPosition(at: gr.location(in: self))
        } else {
            sendCurrentVirtualCursorPosition()
        }
        session.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: StreamCoreBridge.btnLeft)
        session.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnLeft)
    }

    @objc private func handleTwoFingerTap(_ gr: UITapGestureRecognizer) {
        focusHardwareKeyboard()
        let loc = gr.location(in: self)
        if touchMode == .directTouch {
            let feedback = UIImpactFeedbackGenerator(style: .light)
            feedback.impactOccurred()
            showTouchRipple(at: loc, isRightClick: true)
        }
        guard let session, session.isStarted else { return }
        if touchMode == .directTouch {
            sendAbsoluteCursorPosition(at: loc)
        } else {
            sendCurrentVirtualCursorPosition()
        }
        session.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: StreamCoreBridge.btnRight)
        session.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnRight)
    }

    @objc private func handleLongPressRightClick(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began else { return }
        focusHardwareKeyboard()
        let feedback = UIImpactFeedbackGenerator(style: .medium)
        feedback.impactOccurred()
        guard let session, session.isStarted else { return }
        if touchMode == .directTouch {
            sendAbsoluteCursorPosition(at: gr.location(in: self))
        } else {
            sendCurrentVirtualCursorPosition()
        }
        session.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: StreamCoreBridge.btnRight)
        session.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnRight)
    }

    @objc private func handleDoubleTapAndDrag(_ gr: UILongPressGestureRecognizer) {
        guard let session, session.isStarted else { return }
        let loc = gr.location(in: self)
        switch gr.state {
        case .began:
            isDoubleTapDragging = true
            lastTrackpadPanPoint = loc
            if touchMode == .directTouch {
                sendAbsoluteCursorPosition(at: loc)
            } else {
                sendCurrentVirtualCursorPosition()
            }
            session.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: StreamCoreBridge.btnLeft)
        case .changed:
            if touchMode == .directTouch {
                sendAbsoluteCursorPosition(at: loc)
            } else {
                let dx = loc.x - lastTrackpadPanPoint.x
                let dy = loc.y - lastTrackpadPanPoint.y
                lastTrackpadPanPoint = loc
                advanceVirtualCursor(deltaX: dx, deltaY: dy)
                sendCurrentVirtualCursorPosition()
            }
        case .ended, .cancelled, .failed:
            isDoubleTapDragging = false
            session.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnLeft)
        default:
            break
        }
    }

    @objc private func handleOneFingerPan(_ gr: UIPanGestureRecognizer) {
        guard !isDoubleTapDragging else { return }
        let loc = gr.location(in: self)
        switch gr.state {
        case .began:
            lastTrackpadPanPoint = loc
        case .changed:
            if touchMode == .trackpad {
                let dx = loc.x - lastTrackpadPanPoint.x
                let dy = loc.y - lastTrackpadPanPoint.y
                lastTrackpadPanPoint = loc
                advanceVirtualCursor(deltaX: dx, deltaY: dy)
                sendCurrentVirtualCursorPosition()
            } else {
                sendAbsoluteCursorPosition(at: loc)
            }
        default:
            break
        }
    }

    private func advanceVirtualCursor(deltaX: CGFloat, deltaY: CGFloat) {
        let (refW, refH) = effectiveStreamSize()
        let hostW = max(1.0, bounds.width)
        let hostH = max(1.0, bounds.height)
        let scaleX = (CGFloat(refW) / hostW) * trackpadSensitivity / max(zoomScale, 1.0)
        let scaleY = (CGFloat(refH) / hostH) * trackpadSensitivity / max(zoomScale, 1.0)
        virtualCursorStreamPos.x += deltaX * scaleX
        virtualCursorStreamPos.y += deltaY * scaleY
        clampVirtualCursor()
        updateVirtualCursorLayerPosition()
    }

    @objc private func handleTwoFingerScroll(_ gr: UIPanGestureRecognizer) {
        guard !isPinchZooming else { return }
        guard let session, session.isStarted else { return }
        let translation = gr.translation(in: self)
        switch gr.state {
        case .began:
            if touchMode == .directTouch {
                sendAbsoluteCursorPosition(at: gr.location(in: self))
            }
            lastScrollTranslation = translation
        case .changed:
            let dx = translation.x - lastScrollTranslation.x
            let dy = translation.y - lastScrollTranslation.y
            lastScrollTranslation = translation
            let scrollV = Int16(clamping: Int((dy * 3.5).rounded()))
            let scrollH = Int16(clamping: Int((-dx * 3.5).rounded()))
            if scrollV != 0 { session.sendScrollV(scrollV) }
            if scrollH != 0 { session.sendScrollH(scrollH) }
        default:
            lastScrollTranslation = .zero
        }
    }

    @objc private func handleThreeFingerPan(_ gr: UIPanGestureRecognizer) {
        guard zoomScale > 1.02 else { return }
        switch gr.state {
        case .began:
            threeFingerStartPan = panOffset
        case .changed:
            let translation = gr.translation(in: self)
            panOffset = CGSize(
                width: threeFingerStartPan.width + translation.x,
                height: threeFingerStartPan.height + translation.y
            )
            clampPanOffset()
            needsRedraw = true
            updateVirtualCursorLayerPosition()
        default:
            break
        }
    }

    @objc private func handlePinchZoom(_ gr: UIPinchGestureRecognizer) {
        let loc = gr.location(in: self)
        switch gr.state {
        case .began:
            pinchStartScale = zoomScale
            pinchStartPan = panOffset
            pinchStartLocation = loc
            isPinchZooming = false
        case .changed:
            if abs(gr.scale - 1.0) > 0.07 || zoomScale > 1.02 {
                isPinchZooming = true
            }
            guard isPinchZooming else { return }
            let newScale = min(max(pinchStartScale * gr.scale, 1.0), 4.0)
            let ratio = newScale / max(pinchStartScale, 1.0)
            let cx = bounds.width * 0.5
            let cy = bounds.height * 0.5
            let anchorDx = pinchStartLocation.x - cx - pinchStartPan.width
            let anchorDy = pinchStartLocation.y - cy - pinchStartPan.height
            let moveDx = loc.x - pinchStartLocation.x
            let moveDy = loc.y - pinchStartLocation.y

            zoomScale = newScale
            panOffset = CGSize(
                width: (loc.x - cx) - anchorDx * ratio + moveDx * 0.25,
                height: (loc.y - cy) - anchorDy * ratio + moveDy * 0.25
            )
            clampPanOffset()
            needsRedraw = true
            updateVirtualCursorLayerPosition()
            onZoomChanged?(zoomScale)
        case .ended, .cancelled:
            isPinchZooming = false
            if zoomScale < 1.04 {
                resetZoom()
            }
        default:
            break
        }
    }

    private func clampPanOffset() {
        if zoomScale <= 1.01 {
            panOffset = .zero
            return
        }
        let maxX = bounds.width * (zoomScale - 1.0) * 0.55
        let maxY = bounds.height * (zoomScale - 1.0) * 0.55
        panOffset.width = min(max(panOffset.width, -maxX), maxX)
        panOffset.height = min(max(panOffset.height, -maxY), maxY)
    }

    // MARK: - Direct Mobile Touch State Machine

    private func showDragIndicator(at point: CGPoint) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dragIndicatorLayer.position = point
        dragIndicatorLayer.isHidden = false
        CATransaction.commit()
    }

    private func hideDragIndicator() {
        guard !dragIndicatorLayer.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dragIndicatorLayer.isHidden = true
        CATransaction.commit()
    }

    private func showTouchRipple(at point: CGPoint, isRightClick: Bool) {
        let diameter: CGFloat = isRightClick ? 40 : 32
        let ripple = CAShapeLayer()
        ripple.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        ripple.position = point
        ripple.path = UIBezierPath(ovalIn: ripple.bounds).cgPath
        let tint: UIColor = isRightClick ? .systemOrange : .white
        ripple.fillColor = tint.withAlphaComponent(isRightClick ? 0.22 : 0.16).cgColor
        ripple.strokeColor = tint.withAlphaComponent(0.88).cgColor
        ripple.lineWidth = isRightClick ? 2.2 : 1.6
        ripple.opacity = 0
        layer.addSublayer(ripple)

        let duration: CFTimeInterval = isRightClick ? 0.30 : 0.22
        let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
        scaleAnim.fromValue = 0.45
        scaleAnim.toValue = isRightClick ? 1.55 : 1.35

        let opacityAnim = CABasicAnimation(keyPath: "opacity")
        opacityAnim.fromValue = 0.95
        opacityAnim.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [scaleAnim, opacityAnim]
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false

        CATransaction.begin()
        CATransaction.setCompletionBlock {
            ripple.removeFromSuperlayer()
        }
        ripple.add(group, forKey: "rd_touch_ripple")
        CATransaction.commit()
    }

    public func cancelActiveTouchInteraction(releasingOn fallbackSession: NativeStreamSession? = nil) {
        directLongPressWorkItem?.cancel()
        directLongPressWorkItem = nil

        var shouldReleaseLeft = false
        if case .dragging = directTouchPhase {
            shouldReleaseLeft = true
        }
        if isDoubleTapDragging {
            isDoubleTapDragging = false
            shouldReleaseLeft = true
        }

        let targetSession = session ?? fallbackSession
        if shouldReleaseLeft, let targetSession, targetSession.isStarted {
            targetSession.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnLeft)
        }

        hideDragIndicator()
        directTouchPhase = .idle
        activeDirectTouches.removeAll()
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard touchMode == .directTouch else { return }

        activeDirectTouches.formUnion(touches)
        activeDirectTouches = activeDirectTouches.filter { $0.phase != .ended && $0.phase != .cancelled }

        if activeDirectTouches.count >= 2 {
            directLongPressWorkItem?.cancel()
            directLongPressWorkItem = nil
            if case .dragging = directTouchPhase {
                if let session, session.isStarted {
                    session.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnLeft)
                }
                hideDragIndicator()
            }
            directTouchPhase = .multiTouchSuppressed
            return
        }

        guard activeDirectTouches.count == 1,
              case .idle = directTouchPhase,
              let t = touches.first else {
            return
        }

        let startPoint = t.location(in: self)
        directLongPressWorkItem?.cancel()
        directTouchPhase = .pending(touch: t, startPoint: startPoint)

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.touchMode == .directTouch else { return }
            guard case .pending(let tracked, let origin) = self.directTouchPhase,
                  tracked === t else {
                return
            }
            self.directTouchPhase = .rightClickTriggered(touch: tracked)
            let feedback = UIImpactFeedbackGenerator(style: .medium)
            feedback.impactOccurred()
            self.showTouchRipple(at: origin, isRightClick: true)
            self.focusHardwareKeyboard()
            if let session = self.session, session.isStarted {
                self.sendAbsoluteCursorPosition(at: origin)
                session.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: StreamCoreBridge.btnRight)
                session.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnRight)
            }
        }
        directLongPressWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: workItem)
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        guard touchMode == .directTouch else { return }

        switch directTouchPhase {
        case .pending(let tracked, let startPoint):
            guard touches.contains(tracked) else { return }
            let loc = tracked.location(in: self)
            let distance = hypot(loc.x - startPoint.x, loc.y - startPoint.y)
            if distance >= Self.directDragThresholdPt {
                directLongPressWorkItem?.cancel()
                directLongPressWorkItem = nil
                directTouchPhase = .dragging(touch: tracked)
                focusHardwareKeyboard()
                if let session, session.isStarted {
                    sendAbsoluteCursorPosition(at: startPoint)
                    session.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: StreamCoreBridge.btnLeft)
                    sendAbsoluteCursorPosition(at: loc)
                }
                showDragIndicator(at: loc)
            }
        case .dragging(let tracked):
            guard touches.contains(tracked) else { return }
            let loc = tracked.location(in: self)
            if let session, session.isStarted {
                sendAbsoluteCursorPosition(at: loc)
            }
            showDragIndicator(at: loc)
        case .idle, .rightClickTriggered, .multiTouchSuppressed:
            break
        }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard touchMode == .directTouch else { return }

        activeDirectTouches.subtract(touches)
        activeDirectTouches = activeDirectTouches.filter { $0.phase != .ended && $0.phase != .cancelled }

        switch directTouchPhase {
        case .pending(let tracked, let startPoint):
            guard touches.contains(tracked) else { return }
            directLongPressWorkItem?.cancel()
            directLongPressWorkItem = nil
            focusHardwareKeyboard()
            if let session, session.isStarted {
                sendAbsoluteCursorPosition(at: startPoint)
                session.sendMouseButton(action: StreamCoreBridge.btnActionPress, button: StreamCoreBridge.btnLeft)
                session.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnLeft)
            }
            showTouchRipple(at: startPoint, isRightClick: false)
            directTouchPhase = .idle
        case .dragging(let tracked):
            guard touches.contains(tracked) else { return }
            let loc = tracked.location(in: self)
            if let session, session.isStarted {
                sendAbsoluteCursorPosition(at: loc)
                session.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnLeft)
            }
            hideDragIndicator()
            directTouchPhase = .idle
        case .rightClickTriggered(let tracked):
            if touches.contains(tracked) || activeDirectTouches.isEmpty {
                directTouchPhase = .idle
            }
        case .multiTouchSuppressed:
            if activeDirectTouches.isEmpty {
                directTouchPhase = .idle
            }
        case .idle:
            break
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        guard touchMode == .directTouch else { return }

        activeDirectTouches.subtract(touches)
        activeDirectTouches = activeDirectTouches.filter { $0.phase != .ended && $0.phase != .cancelled }

        directLongPressWorkItem?.cancel()
        directLongPressWorkItem = nil

        if case .dragging = directTouchPhase {
            if let session, session.isStarted {
                session.sendMouseButton(action: StreamCoreBridge.btnActionRelease, button: StreamCoreBridge.btnLeft)
            }
            hideDragIndicator()
        }
        directTouchPhase = .idle
    }

    // MARK: - UIGestureRecognizerDelegate

    public override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if touchMode == .directTouch {
            if gestureRecognizer === singleTapGR ||
               gestureRecognizer === longPressRightGR ||
               gestureRecognizer === doubleTapDragGR ||
               gestureRecognizer === oneFingerPanGR {
                return false
            }
        }
        if gestureRecognizer === threeFingerPanGR {
            return zoomScale > 1.02
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if (gestureRecognizer == twoFingerScrollGR && otherGestureRecognizer == pinchGR) ||
           (gestureRecognizer == pinchGR && otherGestureRecognizer == twoFingerScrollGR) ||
           (gestureRecognizer == oneFingerPanGR && otherGestureRecognizer == doubleTapDragGR) ||
           (gestureRecognizer == doubleTapDragGR && otherGestureRecognizer == oneFingerPanGR) {
            return true
        }
        return false
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer == singleTapGR && otherGestureRecognizer == twoFingerTapGR {
            return true
        }
        return false
    }

    // MARK: - Hardware Keyboard (UIKey)

    public override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key, let mapped = IOSKeyMapper.mapKey(key) {
                let mods = IOSKeyMapper.moonlightModifiers(from: key.modifierFlags, isExtended: mapped.isExtended)
                session?.sendKeyEvent(vkCode: mapped.moonlightKeyCode, keyAction: StreamCoreBridge.keyDown, modifiers: mods)
                handled = true
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    public override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key, let mapped = IOSKeyMapper.mapKey(key) {
                let mods = IOSKeyMapper.moonlightModifiers(from: key.modifierFlags, isExtended: mapped.isExtended)
                session?.sendKeyEvent(vkCode: mapped.moonlightKeyCode, keyAction: StreamCoreBridge.keyUp, modifiers: mods)
                handled = true
            }
        }
        if !handled {
            super.pressesEnded(presses, with: event)
        }
    }

    public override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        pressesEnded(presses, with: event)
    }

    // MARK: - Software IME Proxy Handlers

    @objc private func imeEditingChanged() {
        guard !isResettingImeText else { return }
        guard imeField.markedTextRange == nil else { return }
        let raw = imeField.text ?? ""
        let committed: String
        if raw.hasPrefix(Self.sentinelPrefix) {
            committed = String(raw.dropFirst(Self.sentinelPrefix.count))
        } else {
            committed = raw
        }

        isResettingImeText = true
        imeField.text = Self.sentinelPrefix
        isResettingImeText = false

        guard !committed.isEmpty else { return }
        var sticky = stickyModifiers
        IOSKeyMapper.sendTextWithStickyModifiers(session: session, text: committed, sticky: &sticky)
        if sticky != stickyModifiers {
            stickyModifiers = sticky
            onStickyModifiersConsumed?(sticky)
        }
    }

    @objc private func imeEditingDidEnd() {
        onImeActiveChanged?(false)
    }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        var sticky = stickyModifiers
        IOSKeyMapper.sendVirtualKeyWithStickyModifiers(session: session, vkCode: 0x0D, isExtended: false, sticky: &sticky)
        if sticky != stickyModifiers {
            stickyModifiers = sticky
            onStickyModifiersConsumed?(sticky)
        }
        return false
    }

    private func sendBackspaceKey() {
        var sticky = stickyModifiers
        IOSKeyMapper.sendVirtualKeyWithStickyModifiers(session: session, vkCode: 0x08, isExtended: false, sticky: &sticky)
        if sticky != stickyModifiers {
            stickyModifiers = sticky
            onStickyModifiersConsumed?(sticky)
        }
    }
}

// MARK: - SwiftUI Bridge

public struct IOSMetalStreamView: UIViewRepresentable {
    public let session: NativeStreamSession?
    public let streamWidth: Int
    public let streamHeight: Int
    public let sharpeningPercent: Int
    public let touchMode: IOSTouchMode
    public let stickyModifiers: IOSStickyModifiers
    public let onViewCreated: (IOSMetalStreamUIView) -> Void

    public init(
        session: NativeStreamSession?,
        streamWidth: Int,
        streamHeight: Int,
        sharpeningPercent: Int,
        touchMode: IOSTouchMode,
        stickyModifiers: IOSStickyModifiers,
        onViewCreated: @escaping (IOSMetalStreamUIView) -> Void
    ) {
        self.session = session
        self.streamWidth = streamWidth
        self.streamHeight = streamHeight
        self.sharpeningPercent = sharpeningPercent
        self.touchMode = touchMode
        self.stickyModifiers = stickyModifiers
        self.onViewCreated = onViewCreated
    }

    public func makeUIView(context: Context) -> IOSMetalStreamUIView {
        let view = IOSMetalStreamUIView(frame: .zero)
        view.session = session
        view.streamWidth = streamWidth
        view.streamHeight = streamHeight
        view.sharpeningNormalized = Float(sharpeningPercent) / 100.0
        view.touchMode = touchMode
        view.stickyModifiers = stickyModifiers
        DispatchQueue.main.async {
            onViewCreated(view)
        }
        return view
    }

    public func updateUIView(_ uiView: IOSMetalStreamUIView, context: Context) {
        if uiView.session !== session {
            uiView.session = session
        }
        if uiView.streamWidth != streamWidth || uiView.streamHeight != streamHeight {
            uiView.streamWidth = streamWidth
            uiView.streamHeight = streamHeight
        }
        uiView.sharpeningNormalized = Float(sharpeningPercent) / 100.0
        if uiView.touchMode != touchMode {
            uiView.touchMode = touchMode
        }
        if uiView.stickyModifiers != stickyModifiers {
            uiView.stickyModifiers = stickyModifiers
        }
    }
}
