import SwiftUI
import UIKit
import RemoteDeskCore

// MARK: - Session Sheet / Popover State

public enum MobileSessionSheetKind: Identifiable, Equatable {
    case quality
    case clipboard
    case help

    public var id: String {
        switch self {
        case .quality: return "quality"
        case .clipboard: return "clipboard"
        case .help: return "help"
        }
    }
}

// MARK: - Mobile Remote Session Controller

@MainActor
public final class MobileRemoteSessionController: ObservableObject {
    private static let maxClipboardTextLength = 1_000_000

    public let device: DeviceProfile
    public let targetHost: String
    public let linkHint: String
    public let usingEasyTierTunnel: Bool
    public let targetVirtualIp: String?
    public let targetSunshinePort: Int
    public let targetAgentPort: Int
    public let peerContext: AgentPeerSessionContext?
    public let lockContext: RemoteSessionLockContext?
    private let onStreamOptionsChanged: ((StreamOptions) -> Void)?
    private let onSessionPrefsChanged: ((Bool, Bool) -> Void)?
    public var onRequestDismiss: (() -> Void)?

    private let sessionId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let peerClient: AgentPeerClient?
    private let syncApiClient: SyncApiClient?
    private var identity: GameStreamIdentity?
    private var gsClient: GameStreamClient?

    @Published public var activeSession: NativeStreamSession?
    @Published public var currentOptions: StreamOptions
    @Published public var draftOptions: StreamOptions
    @Published public var codecCapabilityHint: String

    @Published public var touchMode: IOSTouchMode
    @Published public var trackpadSensitivity: CGFloat
    @Published public var stickyModifiers = IOSStickyModifiers()
    @Published public var isImeKeyboardActive: Bool = false
    @Published public var isHotkeyStripVisible: Bool = false
    @Published public var currentZoomScale: CGFloat = 1.0

    @Published public var isMuted: Bool = false
    @Published public var isHudVisible: Bool
    @Published public var autoMatchResolution: Bool
    @Published public var clipboardSyncEnabled: Bool
    @Published public var privacyEnabled: Bool = false

    @Published public var activeSheet: MobileSessionSheetKind?
    @Published public var pendingPowerAlertAction: (action: String, label: String)?

    @Published public var statusDotColor: Color = Color(hex: 0xFF9F0A)
    @Published public var showStatusCard: Bool = true
    @Published public var statusCardTitle: String = "正在初始化原生串流引擎…"
    @Published public var statusCardDetail: String = ""
    @Published public var statusCardShowRetry: Bool = false

    @Published public var toastMessage: String?
    @Published public var latestMetrics: StreamMetrics = StreamMetrics()

    public weak var metalView: IOSMetalStreamUIView?

    private var connectionGeneration: Int = 0
    private var connectTask: Task<Void, Never>?
    private var clipboardTimer: Timer?
    private var heartbeatTimer: Timer?
    private var toastTimer: Timer?
    private var isClosing: Bool = false
    private var displayOverrideApplied: Bool = false
    private var displayApplyAttempted: Bool = false
    private var launchedRemoteStream: Bool = false
    private var firstFrameReceived: Bool = false
    private var syncLockAcquired: Bool = false
    private var peerLockAcquired: Bool = false
    private var clipboardPollInFlight: Bool = false
    private var lastClipboardSha256: String?
    private var lastLocalPasteboardChangeCount: Int = UIPasteboard.general.changeCount
    private var connectWatchdogTask: Task<Void, Never>?
    private var firstFrameWatchdogTask: Task<Void, Never>?
    private var currentConnectStage: String = "初始化原生串流引擎"
    private var peerChannelReachable: Bool = true

    public var hasPeerChannel: Bool { peerContext != nil }

    public var qualitySummaryLabel: String {
        let resTag: String
        switch (currentOptions.width, currentOptions.height) {
        case (3840, 2160): resTag = "4K"
        case (2560, 1440): resTag = "2K"
        case (2560, 1600): resTag = "2.5K"
        case (1920, 1080): resTag = "1080p"
        case (1280, 720): resTag = "720p"
        default: resTag = "\(currentOptions.width)×\(currentOptions.height)"
        }
        return "\(resTag) \(currentOptions.fps)"
    }

    public init(
        launch: ActiveMobileSessionLaunch,
        initialTouchMode: IOSTouchMode,
        trackpadSensitivity: Double,
        initialHudVisible: Bool,
        autoMatchResolution: Bool,
        autoSyncClipboard: Bool,
        onStreamOptionsChanged: ((StreamOptions) -> Void)?,
        onSessionPrefsChanged: ((Bool, Bool) -> Void)?
    ) {
        self.device = launch.device
        self.targetHost = launch.targetHost
        self.linkHint = launch.linkHint.isEmpty ? "直连" : launch.linkHint
        self.usingEasyTierTunnel = launch.usingEasyTierTunnel
        self.targetVirtualIp = launch.targetVirtualIp
        self.targetSunshinePort = launch.targetSunshinePort
        self.targetAgentPort = launch.targetAgentPort
        self.peerContext = launch.peerContext
        self.lockContext = launch.lockContext
        self.touchMode = initialTouchMode
        self.trackpadSensitivity = CGFloat(trackpadSensitivity)
        self.isHudVisible = initialHudVisible
        self.autoMatchResolution = autoMatchResolution
        self.clipboardSyncEnabled = autoSyncClipboard
        self.onStreamOptionsChanged = onStreamOptionsChanged
        self.onSessionPrefsChanged = onSessionPrefsChanged

        let normalized = StreamOptions.normalize(launch.device.stream)
        self.currentOptions = normalized
        self.draftOptions = normalized
        let mask = StreamCoreBridge.shared.querySupportedCodecs()
        self.codecCapabilityHint = StreamViewportMapper.formatCapabilitySummary(mask)

        self.peerClient = launch.peerContext != nil ? AgentPeerClient() : nil
        if let lc = launch.lockContext,
           let url = lc.syncServerUrl, !url.isEmpty,
           let tok = lc.syncSessionToken, !tok.isEmpty,
           let targetKey = lc.targetDeviceKey, !targetKey.isEmpty {
            self.syncApiClient = SyncApiClient()
        } else {
            self.syncApiClient = nil
        }
    }

    public func start() {
        IOSAudioSessionConfigurator.configureLowLatencyPlayback()
        if hasPeerChannel && clipboardSyncEnabled {
            startClipboardTimer()
        }
        startOrReconnect(cancelExisting: false)
    }

    public func startOrReconnect(cancelExisting: Bool) {
        connectionGeneration += 1
        let gen = connectionGeneration
        connectTask?.cancel()
        cancelWatchdogs()
        firstFrameReceived = false
        launchedRemoteStream = false

        if let old = activeSession {
            activeSession = nil
            metalView?.session = nil
            Task.detached { old.stop() }
        }

        connectTask = Task { [weak self] in
            await self?.runConnectFlow(generation: gen, cancelExisting: cancelExisting)
        }
    }

    public func cancelAndDisconnect() {
        cancelWatchdogs()
        connectTask?.cancel()
        cleanupAndClose()
        onRequestDismiss?()
    }

    public func cleanupAndClose() {
        guard !isClosing else { return }
        isClosing = true
        connectTask?.cancel()
        cancelWatchdogs()
        clipboardTimer?.invalidate()
        heartbeatTimer?.invalidate()
        toastTimer?.invalidate()

        let sess = activeSession
        activeSession = nil
        metalView?.session = nil

        let restoreNeeded = peerContext != nil && (displayOverrideApplied || displayApplyAttempted || autoMatchResolution)
        let privacyWasOn = privacyEnabled
        let hadSync = syncLockAcquired
        let hadPeer = peerLockAcquired
        let cancelRemote = launchedRemoteStream
        syncLockAcquired = false
        peerLockAcquired = false
        displayOverrideApplied = false
        displayApplyAttempted = false
        launchedRemoteStream = false
        privacyEnabled = false

        let pClient = peerClient
        let pCtx = peerContext
        let sClient = syncApiClient
        let lCtx = lockContext
        let gClient = gsClient
        let host = targetHost
        let sid = sessionId

        Task.detached {
            sess?.stop()
            if cancelRemote, let gClient {
                await gClient.cancelSession(host: host)
            }
            if privacyWasOn, let pClient, let pCtx {
                _ = await pClient.setPrivacyScreen(targetHost: host, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey, enabled: false)
            }
            if restoreNeeded, let pClient, let pCtx {
                _ = await pClient.restoreDisplayMode(targetHost: host, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey)
            }
            if hadPeer, let pClient, let pCtx {
                await pClient.releaseSession(targetHost: host, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey, sessionId: sid)
            }
            if hadSync, let sClient, let lCtx, let url = lCtx.syncServerUrl, let tok = lCtx.syncSessionToken {
                _ = try? await sClient.releaseRemoteSession(
                    serverUrl: url,
                    sessionToken: tok,
                    sessionId: sid,
                    controllerDeviceKey: lCtx.localDeviceKey,
                    expectedThumbprint: lCtx.syncServerCertThumbprint
                )
            }
        }
    }

    // MARK: - Connection Pipeline

    private func runConnectFlow(generation: Int, cancelExisting: Bool) async {
        peerChannelReachable = true
        setConnecting("正在初始化原生串流引擎…", detail: "目标主机 \(diagnosticRouteSummary) · \(currentOptions.width)×\(currentOptions.height) @ \(currentOptions.fps)fps")
        armConnectWatchdog(generation: generation, timeoutSeconds: 25, phaseLabel: "控制通道握手")

        do {
            if identity == nil {
                identity = try GameStreamIdentity.loadOrCreate()
            }
            if gsClient == nil, let id = identity {
                gsClient = GameStreamClient(identity: id)
            }
            guard let gsClient else {
                cancelWatchdogs()
                return
            }

            if !cancelExisting || (!syncLockAcquired && !peerLockAcquired) {
                setConnecting("正在锁定远控独占会话…", detail: "核验 \(device.name) 当前未被其他设备远控")
                let syncCheck = await acquireSyncLock()
                if !syncCheck.ok {
                    await cleanupAfterConnectFailure(cancelRemoteStream: false)
                    setError("该设备当前不可被远控", detail: syncCheck.error ?? "目标设备正处于远控会话中。")
                    return
                }
                let peerCheck = await acquirePeerLock()
                if !peerCheck.ok {
                    await cleanupAfterConnectFailure(cancelRemoteStream: false)
                    setError("该设备当前不可被远控", detail: peerCheck.error ?? "目标设备正处于远控会话中。")
                    return
                }
                if peerCheck.unreachable {
                    peerChannelReachable = false
                }
                startSessionHeartbeatTimer()
            }

            if isStale(generation) { return }

            if cancelExisting {
                setConnecting("正在取消残留会话…", detail: "向 \(diagnosticRouteSummary) 发送 /cancel")
                await gsClient.cancelSession(host: targetHost)
            }

            if isStale(generation) { return }

            if let pCtx = peerContext, let pClient = peerClient, autoMatchResolution, peerChannelReachable {
                displayApplyAttempted = true
                setConnecting("正在匹配远程显示器分辨率…", detail: "\(currentOptions.width)×\(currentOptions.height) @ \(currentOptions.fps)Hz")
                let disp = await pClient.applyDisplayMode(
                    targetHost: targetHost,
                    agentPort: pCtx.agentPort,
                    agentAuthKey: pCtx.agentAuthKey,
                    width: currentOptions.width,
                    height: currentOptions.height,
                    refreshRate: currentOptions.fps,
                    sessionId: sessionId,
                    timeoutOverride: 4.0
                )
                if disp.ok && (disp.changed || disp.original != nil) {
                    displayOverrideApplied = true
                }
                if disp.ok && disp.changed {
                    if let msg = disp.message, !msg.isEmpty { showToast(msg) }
                    try? await Task.sleep(nanoseconds: 350_000_000)
                }
            }

            if isStale(generation) { return }

            setConnecting("正在探测 \(device.name)…", detail: "查询主机信息 (\(targetHost):47984/47989)")
            var serverInfo = try await gsClient.getServerInfo(host: targetHost)

            if isStale(generation) { return }

            if peerContext == nil && !syncLockAcquired && !cancelExisting && serverInfo.currentGameId != 0 {
                await cleanupAfterConnectFailure(cancelRemoteStream: false)
                setError("目标设备正被远控", detail: "目标主机当前已存在活跃远控会话。")
                return
            }

            if serverInfo.currentGameId != 0 && !cancelExisting && (peerContext != nil || syncLockAcquired) {
                setConnecting("正在清理残留串流会话…", detail: "重置 \(device.name) 上次未正常结束的 Sunshine 会话")
                await gsClient.cancelSession(host: targetHost)
                serverInfo = try await gsClient.getServerInfo(host: targetHost)
            }

            if isStale(generation) { return }

            if serverInfo.pairStatus != 1 {
                if let pCtx = peerContext, let pClient = peerClient {
                    setConnecting("正在自动完成 \(device.name) 安全配对…", detail: "同账号零 PIN 静默授权中")
                    let orchestrator = AutoPairOrchestrator(peerClient: pClient)
                    let clientName = lockContext?.localDeviceName ?? UIDevice.current.name
                    let pairRes = await orchestrator.nativeAutoPair(
                        gsClient: gsClient,
                        targetHost: targetHost,
                        agentPort: pCtx.agentPort,
                        agentAuthKey: pCtx.agentAuthKey,
                        clientName: clientName,
                        securityPin: nil
                    )
                    if isStale(generation) { return }
                    if !pairRes.isSuccess {
                        await cleanupAfterConnectFailure(cancelRemoteStream: false)
                        setError("自动配对失败", detail: pairRes.message)
                        return
                    }
                    serverInfo = try await gsClient.getServerInfo(host: targetHost)
                } else {
                    await cleanupAfterConnectFailure(cancelRemoteStream: false)
                    setError("目标主机尚未配对", detail: "请返回设备列表点击「配对」完成首次 PIN 配对。")
                    return
                }
            }

            if isStale(generation) { return }

            setConnecting("正在获取远程桌面会话…", detail: "读取 Sunshine 应用列表")
            let apps = try await gsClient.getAppList(host: targetHost)
            let targetApp = apps.first(where: { $0.title.caseInsensitiveCompare(device.streamAppName) == .orderedSame })
                ?? apps.first(where: { $0.title.caseInsensitiveCompare("Desktop") == .orderedSame })
                ?? apps.first

            guard let targetApp else {
                await cleanupAfterConnectFailure(cancelRemoteStream: false)
                setError("未找到可串流的应用", detail: "请检查目标电脑 Sunshine 配置，确保包含「Desktop」应用。")
                return
            }

            let shouldResume = (serverInfo.currentGameId == targetApp.id)
            setConnecting(
                shouldResume ? "正在恢复 \(targetApp.title)" : "正在启动 \(targetApp.title)",
                detail: "\(currentOptions.width)×\(currentOptions.height) @ \(currentOptions.fps)fps · \(currentOptions.bitrateMbps) Mbps"
            )

            let rawLaunch: GameStreamLaunchResult
            if shouldResume {
                do {
                    rawLaunch = try await gsClient.launchOrResume(
                        host: targetHost,
                        appId: targetApp.id,
                        width: currentOptions.width,
                        height: currentOptions.height,
                        fps: currentOptions.fps,
                        resumeIfRunning: true
                    )
                } catch {
                    if isStale(generation) { return }
                    await gsClient.cancelSession(host: targetHost)
                    rawLaunch = try await gsClient.launchOrResume(
                        host: targetHost,
                        appId: targetApp.id,
                        width: currentOptions.width,
                        height: currentOptions.height,
                        fps: currentOptions.fps,
                        resumeIfRunning: false
                    )
                }
            } else {
                rawLaunch = try await gsClient.launchOrResume(
                    host: targetHost,
                    appId: targetApp.id,
                    width: currentOptions.width,
                    height: currentOptions.height,
                    fps: currentOptions.fps,
                    resumeIfRunning: false
                )
            }
            launchedRemoteStream = true

            if isStale(generation) { return }

            // Rewrite rtsp_session_url host to 127.0.0.1 when connecting over EasyTier no-tun tunnel.
            // If Sunshine returned a non-default RTSP port, hot-patch EasyTier port_forward in-place.
            let effectiveLaunch: GameStreamLaunchResult
            if usingEasyTierTunnel {
                if let rtspPort = RtspUrlRewriter.extractPort(rawLaunch.sessionUrl),
                   rtspPort != EasyTierNoTunConfigBuilder.defaultRtspPort,
                   let virtualIp = targetVirtualIp, !virtualIp.isEmpty {
                    let sPort = targetSunshinePort
                    let aPort = targetAgentPort
                    try? await Task.detached(priority: .utility) {
                        try EasyTierFfiBridge.shared.reconfigure(
                            forTargetVirtualIp: virtualIp,
                            sunshinePort: sPort,
                            agentPort: aPort,
                            extraRtspPort: rtspPort
                        )
                    }.value
                }
                let rewrittenUrl = RtspUrlRewriter.rewriteHost(rawLaunch.sessionUrl, to: "127.0.0.1")
                effectiveLaunch = GameStreamLaunchResult(
                    sessionUrl: rewrittenUrl,
                    remoteInputAesKey: rawLaunch.remoteInputAesKey,
                    remoteInputAesIv: rawLaunch.remoteInputAesIv
                )
            } else {
                effectiveLaunch = rawLaunch
            }

            let mask = await Task.detached { StreamCoreBridge.shared.querySupportedCodecs() }.value
            let (nativeCodecId, _, fellBack) = StreamViewportMapper.resolveEffectiveCodec(requested: currentOptions.codec, supportedMask: mask)
            if fellBack {
                showToast("本机不支持所选编码，已自动回退至 H.264")
            }

            let session = NativeStreamSession()
            attachCallbacks(to: session, generation: generation)
            activeSession = session

            let pixelSize = metalView?.currentPixelSize() ?? (width: 1920, height: 1080)
            let isRemoteNet = usingEasyTierTunnel || !linkHint.contains("局域网")
            let capturedHost = targetHost
            let capturedInfo = serverInfo
            let capturedOptions = currentOptions

            // Give StreamCore (RTSP + ENet + UDP streams) its own fresh 25s media-handshake budget
            // independent of earlier HTTP pre-flight / pairing / resolution calls.
            armConnectWatchdog(generation: generation, timeoutSeconds: 25, phaseLabel: "加密媒体通道建立")
            setConnecting("正在建立加密音视频通道…", detail: "握手 RTSP / ENet 媒体传输流 (\(diagnosticRouteSummary))")
            try await Task.detached {
                try session.start(
                    viewportWidth: pixelSize.width,
                    viewportHeight: pixelSize.height,
                    host: capturedHost,
                    serverInfo: capturedInfo,
                    launch: effectiveLaunch,
                    options: capturedOptions,
                    effectiveCodecNativeId: nativeCodecId,
                    isRemoteNetwork: isRemoteNet
                )
            }.value

            if isStale(generation) {
                Task.detached { session.stop() }
                return
            }

            session.setAudioMuted(isMuted)
            session.setSharpening(currentOptions.sharpeningPercent)
            metalView?.session = session
        } catch is CancellationError {
            return
        } catch {
            if !isStale(generation) {
                await cleanupAfterConnectFailure(cancelRemoteStream: launchedRemoteStream)
                setError("远控连接失败", detail: error.localizedDescription)
            }
        }
    }

    private var diagnosticRouteSummary: String {
        if usingEasyTierTunnel, let vip = targetVirtualIp, !vip.isEmpty {
            return "\(targetHost) → \(vip) (\(linkHint))"
        }
        return "\(targetHost) (\(linkHint))"
    }

    private func armConnectWatchdog(generation: Int, timeoutSeconds: Int = 25, phaseLabel: String = "加密媒体通道建立") {
        connectWatchdogTask?.cancel()
        connectWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            guard let self else { return }
            let stage = self.currentConnectStage
            let route = self.diagnosticRouteSummary
            await self.handleWatchdogTimeout(
                generation: generation,
                title: "远控连接超时",
                detail: "\(timeoutSeconds) 秒内未能完成\(phaseLabel)（卡在：\(stage)，路径：\(route)），已自动释放远控锁并清理会话，请重试连接。"
            )
        }
    }

    private func armFirstFrameWatchdog(generation: Int) {
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            guard let self else { return }
            let route = self.diagnosticRouteSummary
            await self.handleWatchdogTimeout(
                generation: generation,
                title: "等待首帧画面超时",
                detail: "已握手但 12 秒内未收到视频帧（路径：\(route)），已自动释放远控锁，请检查 UDP 47998-48010 端口后重试。"
            )
        }
    }

    private func cancelWatchdogs() {
        connectWatchdogTask?.cancel()
        connectWatchdogTask = nil
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = nil
    }

    private func handleWatchdogTimeout(generation: Int, title: String, detail: String) async {
        guard !isStale(generation), !firstFrameReceived else { return }
        connectionGeneration += 1
        connectTask?.cancel()
        cancelWatchdogs()
        let old = activeSession
        activeSession = nil
        metalView?.session = nil
        Task.detached { old?.stop() }
        await cleanupAfterConnectFailure(cancelRemoteStream: launchedRemoteStream)
        setError(title, detail: detail)
    }

    private func cleanupAfterConnectFailure(cancelRemoteStream: Bool) async {
        cancelWatchdogs()
        heartbeatTimer?.invalidate()
        let old = activeSession
        activeSession = nil
        metalView?.session = nil
        if let old {
            Task.detached { old.stop() }
        }
        if cancelRemoteStream, let gsClient {
            launchedRemoteStream = false
            await gsClient.cancelSession(host: targetHost)
        }
        if let pClient = peerClient, let pCtx = peerContext {
            if privacyEnabled {
                privacyEnabled = false
                _ = await pClient.setPrivacyScreen(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey, enabled: false)
            }
            if displayOverrideApplied || displayApplyAttempted {
                displayOverrideApplied = false
                displayApplyAttempted = false
                _ = await pClient.restoreDisplayMode(
                    targetHost: targetHost,
                    agentPort: pCtx.agentPort,
                    agentAuthKey: pCtx.agentAuthKey,
                    timeoutOverride: 3.0
                )
            }
        }
        await releasePeerLock()
        await releaseSyncLock()
    }

    private func attachCallbacks(to session: NativeStreamSession, generation: Int) {
        session.onStageChanged = { [weak self] stage, name in
            Task { @MainActor [weak self] in
                guard let self, !self.isStale(generation) else { return }
                self.setConnecting("正在连接 \(self.device.name)", detail: "握手阶段 \(stage)：\(name)")
            }
        }

        session.onConnected = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isStale(generation) else { return }
                self.connectWatchdogTask?.cancel()
                self.connectWatchdogTask = nil
                self.armFirstFrameWatchdog(generation: generation)
                self.statusDotColor = Color(hex: 0x30D158)
                self.showStatusCard = false
                self.metalView?.focusHardwareKeyboard()
                self.showToast("已连接 · \(self.touchMode.displayName)模式 · 拖动悬浮胶囊可切换控制")
            }
        }

        session.onDisconnected = { [weak self] code, message in
            Task { @MainActor [weak self] in
                guard let self, !self.isStale(generation) else { return }
                await self.cleanupAfterConnectFailure(cancelRemoteStream: false)
                self.statusDotColor = Color(hex: 0xFF453A)
                let title = code == 0 ? "远控会话已结束" : "远控连接已断开 (\(code))"
                self.setError(title, detail: message)
            }
        }

        session.onConnectionQualityChanged = { [weak self] isPoor in
            Task { @MainActor [weak self] in
                guard let self, !self.isStale(generation) else { return }
                self.statusDotColor = isPoor ? Color(hex: 0xFF9F0A) : Color(hex: 0x30D158)
                if isPoor {
                    self.showToast("网络波动较大，建议在「画质」中降低码率")
                }
            }
        }

        session.onStatsUpdated = { [weak self] metrics in
            Task { @MainActor [weak self] in
                guard let self, !self.isStale(generation) else { return }
                self.latestMetrics = metrics
                if !self.firstFrameReceived && (metrics.renderedFps > 0 || metrics.receivedFps > 0) {
                    self.firstFrameReceived = true
                    self.cancelWatchdogs()
                }
                let poor = metrics.rttMs > 120 || metrics.droppedFrames > 20
                self.statusDotColor = poor ? Color(hex: 0xFF9F0A) : Color(hex: 0x30D158)
            }
        }
    }

    private func isStale(_ generation: Int) -> Bool {
        isClosing || generation != connectionGeneration
    }

    // MARK: - Quick Controls Actions

    public func toggleTouchMode() {
        touchMode = (touchMode == .trackpad) ? .directTouch : .trackpad
        showToast("已切换至「\(touchMode.displayName)」模式")
    }

    public func toggleImeKeyboard() {
        isImeKeyboardActive.toggle()
        metalView?.setImeKeyboardVisible(isImeKeyboardActive)
    }

    public func toggleHotkeyStrip() {
        isHotkeyStripVisible.toggle()
    }

    public func toggleStickyCtrl() { stickyModifiers.ctrl.toggle() }
    public func toggleStickyAlt() { stickyModifiers.alt.toggle() }
    public func toggleStickyShift() { stickyModifiers.shift.toggle() }
    public func toggleStickyWin() { stickyModifiers.win.toggle() }

    public func sendVirtualKey(vkCode: Int16, isExtended: Bool = false) {
        IOSKeyMapper.sendVirtualKeyWithStickyModifiers(
            session: activeSession,
            vkCode: vkCode,
            isExtended: isExtended,
            sticky: &stickyModifiers
        )
    }

    public func sendHotkey(_ id: Int32, label: String) {
        activeSession?.sendHotkey(id)
        showToast("已发送组合键：\(label)")
    }

    public func toggleMute() {
        isMuted.toggle()
        activeSession?.setAudioMuted(isMuted)
        showToast(isMuted ? "已静音" : "已恢复声音")
    }

    public func toggleHud() {
        isHudVisible.toggle()
    }

    public func applyLiveSharpening(_ percent: Int) {
        let clamped = min(max(percent, 0), 100)
        draftOptions.sharpeningPercent = clamped
        currentOptions.sharpeningPercent = clamped
        activeSession?.setSharpening(clamped)
        metalView?.sharpeningNormalized = Float(clamped) / 100.0
        onStreamOptionsChanged?(currentOptions)
    }

    public func applyDraftQualityAndReconnect() {
        let normalized = StreamOptions.normalize(draftOptions)
        currentOptions = normalized
        onStreamOptionsChanged?(normalized)
        activeSheet = nil
        showToast("正在应用画质 \(normalized.width)×\(normalized.height) @ \(normalized.fps)fps…")
        startOrReconnect(cancelExisting: true)
    }

    public func restoreRemoteResolution() async {
        guard let pCtx = peerContext, let pClient = peerClient else { return }
        let res = await pClient.restoreDisplayMode(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey)
        if res.ok {
            displayOverrideApplied = false
            showToast(res.message ?? "已恢复远程显示器原分辨率")
        } else {
            showToast(res.message ?? "恢复远程分辨率失败")
        }
    }

    public func setAutoMatchResolution(_ enabled: Bool) {
        autoMatchResolution = enabled
        onSessionPrefsChanged?(autoMatchResolution, clipboardSyncEnabled)
    }

    public func togglePrivacyScreen() async {
        guard let pCtx = peerContext, let pClient = peerClient else { return }
        let target = !privacyEnabled
        let res = await pClient.setPrivacyScreen(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey, enabled: target)
        if res.ok {
            privacyEnabled = res.enabled
            showToast(res.enabled ? "已开启远程防窥黑屏" : "已关闭远程防窥黑屏")
        } else {
            showToast(res.message ?? "切换防窥黑屏失败")
        }
    }

    public func requestPowerAction(_ action: String, label: String) {
        if action == "lock" {
            Task { await executeConfirmedPowerAction(action: action, label: label) }
        } else {
            pendingPowerAlertAction = (action, label)
        }
    }

    public func executeConfirmedPowerAction(action: String, label: String) async {
        guard let pCtx = peerContext, let pClient = peerClient else { return }
        let res = await pClient.executePowerAction(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey, action: action)
        showToast(res.message ?? (res.ok ? "已发送电源指令：\(label)" : "执行电源指令失败"))
    }

    // MARK: - Bidirectional Text Clipboard Sync (UIPasteboard w/ Echo Suppression)

    public func toggleClipboardAutoSync() {
        clipboardSyncEnabled.toggle()
        onSessionPrefsChanged?(autoMatchResolution, clipboardSyncEnabled)
        if clipboardSyncEnabled && hasPeerChannel {
            startClipboardTimer()
            showToast("自动双向剪贴板同步已开启")
        } else {
            clipboardTimer?.invalidate()
            showToast("自动剪贴板同步已暂停")
        }
    }

    public func pushClipboardToRemote() async {
        guard let pCtx = peerContext, let pClient = peerClient else {
            showToast("当前会话未启用守护通道，无法推送剪贴板")
            return
        }
        guard let text = UIPasteboard.general.string, !text.isEmpty, text.count <= Self.maxClipboardTextLength else {
            showToast("本机剪贴板暂无文本内容")
            return
        }
        let sha = CryptoHexHelpers.sha256Hex(Data(text.utf8))
        let res = await pClient.setClipboard(
            targetHost: targetHost,
            agentPort: pCtx.agentPort,
            agentAuthKey: pCtx.agentAuthKey,
            payload: AgentClipboardSetRequestDto(kind: "text", text: text)
        )
        if res.ok {
            lastClipboardSha256 = res.sha256 ?? sha
            lastLocalPasteboardChangeCount = UIPasteboard.general.changeCount
            showToast("已推送本机剪贴板文本至远程主机")
        } else {
            showToast(res.message ?? "推送剪贴板失败")
        }
    }

    public func pullClipboardFromRemote() async {
        guard let pCtx = peerContext, let pClient = peerClient else {
            showToast("当前会话未启用守护通道，无法拉取剪贴板")
            return
        }
        let (ok, remoteClip, err) = await pClient.getClipboard(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey)
        guard ok, let clip = remoteClip else {
            showToast(err ?? "读取远程剪贴板失败")
            return
        }
        guard clip.kind == "text", let text = clip.text, !text.isEmpty, text.count <= Self.maxClipboardTextLength else {
            showToast("远程主机剪贴板暂无文本内容")
            return
        }
        let sha = clip.sha256 ?? CryptoHexHelpers.sha256Hex(Data(text.utf8))
        lastClipboardSha256 = sha
        UIPasteboard.general.string = text
        lastLocalPasteboardChangeCount = UIPasteboard.general.changeCount
        showToast("已拉取远程文本至本机剪贴板")
    }

    private func startClipboardTimer() {
        clipboardTimer?.invalidate()
        lastLocalPasteboardChangeCount = UIPasteboard.general.changeCount
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.clipboardSyncTick()
            }
        }
    }

    private func clipboardSyncTick() async {
        guard clipboardSyncEnabled, !isClosing, !clipboardPollInFlight,
              let pCtx = peerContext, let pClient = peerClient else { return }
        clipboardPollInFlight = true
        defer { clipboardPollInFlight = false }

        let pb = UIPasteboard.general
        if pb.changeCount != lastLocalPasteboardChangeCount {
            lastLocalPasteboardChangeCount = pb.changeCount
            if pb.hasStrings, let text = pb.string, !text.isEmpty, text.count <= Self.maxClipboardTextLength {
                let sha = CryptoHexHelpers.sha256Hex(Data(text.utf8))
                if sha != lastClipboardSha256 {
                    let res = await pClient.setClipboard(
                        targetHost: targetHost,
                        agentPort: pCtx.agentPort,
                        agentAuthKey: pCtx.agentAuthKey,
                        payload: AgentClipboardSetRequestDto(kind: "text", text: text)
                    )
                    if res.ok {
                        lastClipboardSha256 = res.sha256 ?? sha
                    }
                }
            }
            return
        }

        let (ok, remoteClip, _) = await pClient.getClipboard(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey)
        guard ok, let clip = remoteClip,
              clip.kind == "text",
              let text = clip.text, !text.isEmpty, text.count <= Self.maxClipboardTextLength else {
            return
        }
        let sha = clip.sha256 ?? CryptoHexHelpers.sha256Hex(Data(text.utf8))
        guard sha != lastClipboardSha256 else { return }
        lastClipboardSha256 = sha
        pb.string = text
        lastLocalPasteboardChangeCount = pb.changeCount
    }

    // MARK: - Exclusive Session Lease Heartbeats

    private func acquireSyncLock() async -> (ok: Bool, error: String?) {
        guard let sClient = syncApiClient, let lCtx = lockContext,
              let url = lCtx.syncServerUrl, let tok = lCtx.syncSessionToken, let targetKey = lCtx.targetDeviceKey else {
            return (true, nil)
        }
        do {
            let res = try await sClient.acquireRemoteSession(
                serverUrl: url,
                sessionToken: tok,
                sessionId: sessionId,
                controllerDeviceKey: lCtx.localDeviceKey,
                targetDeviceKey: targetKey,
                expectedThumbprint: lCtx.syncServerCertThumbprint
            )
            if let devs = res.devices { lCtx.onSyncedDevicesUpdated?(devs) }
            if res.ok {
                syncLockAcquired = !res.unsupportedByServer
                return (true, nil)
            }
            return (false, res.message)
        } catch {
            return (true, nil)
        }
    }

    private func releaseSyncLock() async {
        guard syncLockAcquired, let sClient = syncApiClient, let lCtx = lockContext,
              let url = lCtx.syncServerUrl, let tok = lCtx.syncSessionToken else { return }
        syncLockAcquired = false
        _ = try? await sClient.releaseRemoteSession(
            serverUrl: url,
            sessionToken: tok,
            sessionId: sessionId,
            controllerDeviceKey: lCtx.localDeviceKey,
            expectedThumbprint: lCtx.syncServerCertThumbprint
        )
    }

    private func acquirePeerLock() async -> (ok: Bool, error: String?, unreachable: Bool) {
        guard let pClient = peerClient, let pCtx = peerContext else { return (true, nil, false) }
        let res = await pClient.claimSession(
            targetHost: targetHost,
            agentPort: pCtx.agentPort,
            agentAuthKey: pCtx.agentAuthKey,
            sessionId: sessionId,
            controllerDeviceKey: lockContext?.localDeviceKey ?? "",
            controllerName: lockContext?.localDeviceName ?? UIDevice.current.name,
            timeoutOverride: 4.0
        )
        if res.ok {
            peerLockAcquired = !res.unsupported
            return (true, nil, false)
        }
        if res.error == "NETWORK_ERROR" {
            return (true, nil, true)
        }
        return (false, res.message, false)
    }

    private func releasePeerLock() async {
        guard peerLockAcquired, let pClient = peerClient, let pCtx = peerContext else { return }
        peerLockAcquired = false
        await pClient.releaseSession(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey, sessionId: sessionId)
    }

    private func startSessionHeartbeatTimer() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isClosing else { return }
                if self.syncLockAcquired, let sClient = self.syncApiClient, let lCtx = self.lockContext,
                   let url = lCtx.syncServerUrl, let tok = lCtx.syncSessionToken, let targetKey = lCtx.targetDeviceKey {
                    let res = try? await sClient.heartbeatRemoteSession(
                        serverUrl: url,
                        sessionToken: tok,
                        sessionId: self.sessionId,
                        controllerDeviceKey: lCtx.localDeviceKey,
                        targetDeviceKey: targetKey,
                        expectedThumbprint: lCtx.syncServerCertThumbprint
                    )
                    if let devs = res?.devices { lCtx.onSyncedDevicesUpdated?(devs) }
                }
                if self.peerLockAcquired, let pClient = self.peerClient, let pCtx = self.peerContext {
                    _ = await pClient.claimSession(
                        targetHost: self.targetHost,
                        agentPort: pCtx.agentPort,
                        agentAuthKey: pCtx.agentAuthKey,
                        sessionId: self.sessionId,
                        controllerDeviceKey: self.lockContext?.localDeviceKey ?? "",
                        controllerName: self.lockContext?.localDeviceName ?? UIDevice.current.name
                    )
                }
            }
        }
    }

    // MARK: - Status & Toast

    private func setConnecting(_ title: String, detail: String) {
        currentConnectStage = detail.isEmpty ? title : "\(title) · \(detail)"
        statusDotColor = Color(hex: 0xFF9F0A)
        statusCardTitle = title
        statusCardDetail = detail
        statusCardShowRetry = false
        showStatusCard = true
    }

    private func setError(_ title: String, detail: String) {
        statusDotColor = Color(hex: 0xFF453A)
        statusCardTitle = title
        statusCardDetail = detail
        statusCardShowRetry = true
        showStatusCard = true
    }

    public func showToast(_ message: String, duration: TimeInterval = 3.0) {
        guard !message.isEmpty else { return }
        toastMessage = message
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: min(max(duration, 1.0), 8.0), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.toastMessage = nil
            }
        }
    }
}

// MARK: - Fullscreen Remote Session SwiftUI View

public struct RemoteSessionView: View {
    @ObservedObject private var orientation = OrientationManager.shared
    @StateObject private var controller: MobileRemoteSessionController
    @Environment(\.dismiss) private var dismiss

    private let preferLandscapeOnStart: Bool

    // Dynamic Capsule floating pill state
    @Namespace private var sessionGlassNamespace
    @State private var isCapsuleExpanded: Bool = false
    @State private var isCapsuleDimmed: Bool = false
    @State private var capsuleNormalizedPos: CGPoint = CGPoint(x: 0.5, y: 0.08)
    @State private var capsuleDragOffset: CGSize = .zero
    @State private var dimTimer: Timer?

    public init(
        launch: ActiveMobileSessionLaunch,
        initialTouchMode: IOSTouchMode,
        trackpadSensitivity: Double,
        initialHudVisible: Bool,
        preferLandscape: Bool,
        autoMatchResolution: Bool,
        autoSyncClipboard: Bool,
        onStreamOptionsChanged: ((StreamOptions) -> Void)?,
        onSessionPrefsChanged: ((Bool, Bool) -> Void)?
    ) {
        self.preferLandscapeOnStart = preferLandscape
        _controller = StateObject(wrappedValue: MobileRemoteSessionController(
            launch: launch,
            initialTouchMode: initialTouchMode,
            trackpadSensitivity: trackpadSensitivity,
            initialHudVisible: initialHudVisible,
            autoMatchResolution: autoMatchResolution,
            autoSyncClipboard: autoSyncClipboard,
            onStreamOptionsChanged: onStreamOptionsChanged,
            onSessionPrefsChanged: onSessionPrefsChanged
        ))
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                IOSMetalStreamView(
                    session: controller.activeSession,
                    streamWidth: controller.currentOptions.width,
                    streamHeight: controller.currentOptions.height,
                    sharpeningPercent: controller.currentOptions.sharpeningPercent,
                    touchMode: controller.touchMode,
                    stickyModifiers: controller.stickyModifiers
                ) { mtlView in
                    controller.metalView = mtlView
                    mtlView.trackpadSensitivity = controller.trackpadSensitivity
                    mtlView.onZoomChanged = { [weak controller] scale in
                        Task { @MainActor in controller?.currentZoomScale = scale }
                    }
                    mtlView.onImeActiveChanged = { [weak controller] active in
                        Task { @MainActor in controller?.isImeKeyboardActive = active }
                    }
                    mtlView.onStickyModifiersConsumed = { [weak controller] updated in
                        Task { @MainActor in controller?.stickyModifiers = updated }
                    }
                }
                .ignoresSafeArea()

                // Click-through Telemetry HUD (clamped to safe area)
                if controller.isHudVisible {
                    VStack {
                        HStack {
                            Spacer()
                            telemetryHudCard
                        }
                        Spacer()
                    }
                    .padding(.top, max(geo.safeAreaInsets.top, 6) + 6)
                    .padding(.trailing, max(geo.safeAreaInsets.trailing, 10) + 4)
                    .opacity(isCapsuleExpanded ? 0.10 : 0.92)
                    .animation(.easeOut(duration: 0.16), value: isCapsuleExpanded)
                    .allowsHitTesting(false)
                }

                // Collapsible Virtual Hotkey Strip (docked above bottom safe area)
                if controller.isHotkeyStripVisible {
                    VStack {
                        Spacer()
                        virtualHotkeyStrip
                            .padding(.horizontal, max(max(geo.safeAreaInsets.leading, geo.safeAreaInsets.trailing), 12))
                            .padding(.bottom, max(geo.safeAreaInsets.bottom, 10) + 6)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // Draggable Edge-Snapping Auto-Translucent Dynamic Capsule / Top Control Dock
                floatingDynamicCapsule(in: geo)

                // Connecting / Error Status Card
                if controller.showStatusCard {
                    centerStatusCard
                }

                // Bottom Toast Banner
                if let toast = controller.toastMessage {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .rdLiquidGlass(in: Capsule(style: .continuous))
                            .padding(.bottom, (controller.isHotkeyStripVisible ? 68 : 20) + geo.safeAreaInsets.bottom)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
        }
        .statusBarHidden(true)
        .preferredColorScheme(.dark)
        .onAppear {
            orientation.enterRemoteSession(preferPortrait: !preferLandscapeOnStart)
            controller.onRequestDismiss = {
                dismiss()
            }
            controller.start()
            armDimTimer()
        }
        .onDisappear {
            dimTimer?.invalidate()
            controller.cleanupAndClose()
            orientation.exitRemoteSession()
        }
        .sheet(item: $controller.activeSheet) { sheet in
            switch sheet {
            case .quality:
                IOSQualitySheet(controller: controller)
            case .clipboard:
                IOSClipboardSheet(controller: controller)
            case .help:
                IOSHelpSheet()
            }
        }
        .alert(
            "确认执行远程电源指令",
            isPresented: Binding(
                get: { controller.pendingPowerAlertAction != nil },
                set: { if !$0 { controller.pendingPowerAlertAction = nil } }
            )
        ) {
            if let pending = controller.pendingPowerAlertAction {
                Button("确认\(pending.label)", role: .destructive) {
                    let act = pending.action
                    let lbl = pending.label
                    controller.pendingPowerAlertAction = nil
                    Task { await controller.executeConfirmedPowerAction(action: act, label: lbl) }
                }
                Button("取消", role: .cancel) {
                    controller.pendingPowerAlertAction = nil
                }
            }
        } message: {
            if let pending = controller.pendingPowerAlertAction {
                Text("确定要对远程主机「\(controller.device.name)」执行「\(pending.label)」吗？")
            }
        }
    }

    // MARK: - Draggable Edge-Snapping Dynamic Capsule & Safe-Area Top Dock

    @ViewBuilder
    private func floatingDynamicCapsule(in geo: GeometryProxy) -> some View {
        let size = geo.size
        let safeTop = max(geo.safeAreaInsets.top + 22, 28)
        let safeBottom = max(size.height - max(geo.safeAreaInsets.bottom, 16) - 28, safeTop + 40)
        let safeMarginX = max(max(geo.safeAreaInsets.leading, geo.safeAreaInsets.trailing) + 78, 86)
        let baseX = min(max(capsuleNormalizedPos.x * size.width, safeMarginX), max(safeMarginX, size.width - safeMarginX))
        let baseY = min(max(capsuleNormalizedPos.y * size.height, safeTop), safeBottom)

        RDGlassContainer(spacing: 12) {
            if isCapsuleExpanded {
                let sideMargin = max(max(geo.safeAreaInsets.leading, geo.safeAreaInsets.trailing), 12)
                let dockMaxWidth = min(560.0, max(280.0, size.width - sideMargin * 2))

                ZStack(alignment: .top) {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                isCapsuleExpanded = false
                            }
                            armDimTimer()
                        }

                    VStack(spacing: 0) {
                        expandedCapsulePanel(maxWidth: dockMaxWidth)
                            .rdGlassEffectID("sessionDock", in: sessionGlassNamespace)
                            .padding(.top, max(geo.safeAreaInsets.top, 6) + 8)
                            .padding(.horizontal, sideMargin)
                        Spacer(minLength: 0)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            } else {
                collapsedCapsulePill
                    .rdGlassEffectID("sessionDock", in: sessionGlassNamespace)
                    .opacity(isCapsuleDimmed ? 0.52 : 0.98)
                    .position(x: baseX + capsuleDragOffset.width, y: baseY + capsuleDragOffset.height)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                wakeCapsule()
                                capsuleDragOffset = value.translation
                            }
                            .onEnded { value in
                                let finalX = baseX + value.translation.width
                                let finalY = baseY + value.translation.height
                                let snapped = snapToNearestEdge(
                                    point: CGPoint(x: finalX, y: finalY),
                                    size: size,
                                    safeTop: safeTop,
                                    safeBottom: safeBottom,
                                    marginX: safeMarginX
                                )
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                    capsuleNormalizedPos = CGPoint(
                                        x: snapped.x / max(size.width, 1),
                                        y: snapped.y / max(size.height, 1)
                                    )
                                    capsuleDragOffset = .zero
                                }
                                armDimTimer()
                            }
                    )
                    .animation(.easeInOut(duration: 0.25), value: isCapsuleDimmed)
            }
        }
    }

    private var collapsedCapsulePill: some View {
        Button {
            wakeCapsule()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                isCapsuleExpanded = true
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(controller.statusDotColor)
                    .frame(width: 8, height: 8)

                Text(controller.device.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if controller.latestMetrics.rttMs > 0 {
                    Text("\(controller.latestMetrics.rttMs)ms")
                        .font(.caption2.weight(.medium).monospaced())
                        .foregroundStyle(.white.opacity(0.82))
                }

                Image(systemName: "chevron.down.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.85))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .rdLiquidGlass(in: Capsule(style: .continuous), interactive: true)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func expandedCapsulePanel(maxWidth: CGFloat) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(controller.statusDotColor)
                    .frame(width: 8, height: 8)

                Text(controller.device.name)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(controller.linkHint)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button {
                    controller.cancelAndDisconnect()
                } label: {
                    Label("断开", systemImage: "xmark.circle.fill")
                }
                .buttonStyle(RDSessionControlButtonStyle(tone: .danger, horizontalPadding: 10, verticalPadding: 5))

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        isCapsuleExpanded = false
                    }
                    armDimTimer()
                } label: {
                    Image(systemName: "chevron.up.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.85))
                }
                .buttonStyle(.plain)
            }

            // Row 1: Input, Orientation, Keyboard, Hotkeys, Quality
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button {
                        controller.toggleTouchMode()
                    } label: {
                        Label(controller.touchMode.displayName, systemImage: controller.touchMode.iconName)
                    }
                    .buttonStyle(RDSessionControlButtonStyle(tone: .active))

                    Button {
                        orientation.toggleSessionPortraitMode()
                    } label: {
                        Label(orientation.isPortraitSessionMode ? "切横屏" : "切竖屏", systemImage: "rotate.right")
                    }
                    .buttonStyle(RDSessionControlButtonStyle())

                    Button {
                        controller.toggleImeKeyboard()
                    } label: {
                        Label("键盘", systemImage: "keyboard")
                    }
                    .buttonStyle(RDSessionControlButtonStyle(tone: controller.isImeKeyboardActive ? .active : .normal))

                    Button {
                        withAnimation(.easeOut(duration: 0.18)) {
                            controller.toggleHotkeyStrip()
                        }
                    } label: {
                        Label("快捷键", systemImage: "command")
                    }
                    .buttonStyle(RDSessionControlButtonStyle(tone: controller.isHotkeyStripVisible ? .active : .normal))

                    Button {
                        controller.draftOptions = controller.currentOptions
                        controller.activeSheet = .quality
                    } label: {
                        Label(controller.qualitySummaryLabel, systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(RDSessionControlButtonStyle())

                    if controller.currentZoomScale > 1.03 {
                        Button {
                            controller.metalView?.resetZoom()
                        } label: {
                            Text(String(format: "重置 %.1fx", controller.currentZoomScale))
                        }
                        .buttonStyle(RDSessionControlButtonStyle(tone: .warning))
                    }
                }
            }

            // Row 2: Sound, HUD, Clipboard, Privacy, Power, Help
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button {
                        controller.toggleMute()
                    } label: {
                        Label(controller.isMuted ? "静音" : "声音", systemImage: controller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }
                    .buttonStyle(RDSessionControlButtonStyle(tone: controller.isMuted ? .warning : .normal))

                    Button {
                        controller.toggleHud()
                    } label: {
                        Label("HUD", systemImage: "speedometer")
                    }
                    .buttonStyle(RDSessionControlButtonStyle(tone: controller.isHudVisible ? .active : .normal))

                    Button {
                        controller.activeSheet = .clipboard
                    } label: {
                        Label("剪贴板", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(RDSessionControlButtonStyle(tone: controller.clipboardSyncEnabled && controller.hasPeerChannel ? .active : .normal))
                    .disabled(!controller.hasPeerChannel)

                    Button {
                        Task { await controller.togglePrivacyScreen() }
                    } label: {
                        Label("防窥", systemImage: controller.privacyEnabled ? "eye.slash.fill" : "eye")
                    }
                    .buttonStyle(RDSessionControlButtonStyle(tone: controller.privacyEnabled ? .warning : .normal))
                    .disabled(!controller.hasPeerChannel)

                    Menu {
                        Button {
                            controller.requestPowerAction("lock", label: "锁定远程屏幕")
                        } label: {
                            Label("锁定远程屏幕", systemImage: "lock.fill")
                        }
                        Button(role: .destructive) {
                            controller.requestPowerAction("restart", label: "重启远程电脑")
                        } label: {
                            Label("重启远程电脑", systemImage: "arrow.triangle.2.circlepath")
                        }
                        Button(role: .destructive) {
                            controller.requestPowerAction("shutdown", label: "关闭远程电脑")
                        } label: {
                            Label("关闭远程电脑", systemImage: "power")
                        }
                    } label: {
                        Label("电源", systemImage: "power")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.14), in: Capsule(style: .continuous))
                    }
                    .disabled(!controller.hasPeerChannel)

                    Button {
                        controller.activeSheet = .help
                    } label: {
                        Image(systemName: "questionmark.circle")
                    }
                    .buttonStyle(RDSessionControlButtonStyle())
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: maxWidth)
        .rdLiquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func snapToNearestEdge(point: CGPoint, size: CGSize, safeTop: CGFloat, safeBottom: CGFloat, marginX: CGFloat) -> CGPoint {
        let clampedX = min(max(point.x, marginX), max(marginX, size.width - marginX))
        let clampedY = min(max(point.y, safeTop), safeBottom)

        let distTop = abs(clampedY - safeTop)
        let distBottom = abs(safeBottom - clampedY)
        let distLeft = abs(clampedX - marginX)
        let distRight = abs((size.width - marginX) - clampedX)
        let minDist = min(distTop, distBottom, distLeft, distRight)

        if minDist == distTop { return CGPoint(x: clampedX, y: safeTop) }
        if minDist == distBottom { return CGPoint(x: clampedX, y: safeBottom) }
        if minDist == distLeft { return CGPoint(x: marginX, y: clampedY) }
        return CGPoint(x: max(marginX, size.width - marginX), y: clampedY)
    }

    private func wakeCapsule() {
        isCapsuleDimmed = false
        dimTimer?.invalidate()
    }

    private func armDimTimer() {
        dimTimer?.invalidate()
        dimTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { _ in
            Task { @MainActor in
                if !isCapsuleExpanded {
                    isCapsuleDimmed = true
                }
            }
        }
    }

    // MARK: - Collapsible Virtual Hotkey Strip

    private var virtualHotkeyStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                hotkeyKeyBtn("Esc") { controller.sendVirtualKey(vkCode: 0x1B) }
                hotkeyKeyBtn("Tab") { controller.sendVirtualKey(vkCode: 0x09) }
                hotkeyStickyBtn("Ctrl", active: controller.stickyModifiers.ctrl) { controller.toggleStickyCtrl() }
                hotkeyStickyBtn("Alt", active: controller.stickyModifiers.alt) { controller.toggleStickyAlt() }
                hotkeyStickyBtn("Shift", active: controller.stickyModifiers.shift) { controller.toggleStickyShift() }
                hotkeyStickyBtn("Win", active: controller.stickyModifiers.win) { controller.toggleStickyWin() }
                hotkeyKeyBtn("Del") { controller.sendVirtualKey(vkCode: 0x2E, isExtended: true) }

                Divider().frame(height: 18).overlay(Color.white.opacity(0.25))

                hotkeyKeyBtn("Ctrl+Alt+Del") { controller.sendHotkey(StreamCoreBridge.hotkeyCtrlAltDel, label: "Ctrl+Alt+Del") }
                hotkeyKeyBtn("Alt+Tab") { controller.sendHotkey(StreamCoreBridge.hotkeyAltTab, label: "Alt+Tab") }
                hotkeyKeyBtn("Win+D") { controller.sendHotkey(StreamCoreBridge.hotkeyWinD, label: "Win+D") }
                hotkeyKeyBtn("任务管理器") { controller.sendHotkey(StreamCoreBridge.hotkeyCtrlShiftEsc, label: "Ctrl+Shift+Esc") }
                hotkeyKeyBtn("Win+L") { controller.sendHotkey(StreamCoreBridge.hotkeyWinL, label: "Win+L") }

                Divider().frame(height: 18).overlay(Color.white.opacity(0.25))

                ForEach(1...12, id: \.self) { fn in
                    hotkeyKeyBtn("F\(fn)") {
                        controller.sendVirtualKey(vkCode: Int16(0x70 + fn - 1))
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .rdLiquidGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func hotkeyKeyBtn(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(RDSessionControlButtonStyle(horizontalPadding: 9, verticalPadding: 6))
    }

    @ViewBuilder
    private func hotkeyStickyBtn(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(RDSessionControlButtonStyle(tone: active ? .active : .normal, horizontalPadding: 9, verticalPadding: 6))
    }

    // MARK: - Telemetry HUD

    private var telemetryHudCard: some View {
        let m = controller.latestMetrics
        let mbps = m.bitrateKbps > 0 ? Double(m.bitrateKbps) / 1000.0 : Double(controller.currentOptions.bitrateMbps)
        let resText = (m.videoWidth > 0 && m.videoHeight > 0)
            ? "\(m.videoWidth)×\(m.videoHeight)"
            : "\(controller.currentOptions.width)×\(controller.currentOptions.height)"

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle()
                    .fill(controller.statusDotColor)
                    .frame(width: 5.5, height: 5.5)
                Text("\(controller.linkHint) · \(resText) · \(m.codecDisplayName)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
            }
            Text(String(format: "FPS %.1f (收 %.1f) · 丢帧 %u", m.renderedFps, m.receivedFps, m.droppedFrames))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(hex: 0x52E57B))
            Text(String(format: "解码 %.1fms · RTT %@ · %.1f Mbps", m.decodeTimeMs, m.rttMs > 0 ? "\(m.rttMs)ms" : "--", mbps))
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.84))
        }
        .shadow(color: Color.black.opacity(0.75), radius: 1.5, x: 0, y: 0.5)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .rdLiquidGlassClear(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Center Connecting / Error Card

    private var centerStatusCard: some View {
        VStack(spacing: 12) {
            if !controller.statusCardShowRetry {
                ProgressView()
                    .controlSize(.large)
                    .tint(Color(uiColor: .systemBlue))
            }
            Text(controller.statusCardTitle)
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            if !controller.statusCardDetail.isEmpty {
                Text(controller.statusCardDetail)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: 10) {
                if controller.statusCardShowRetry {
                    Button("重试连接") {
                        controller.startOrReconnect(cancelExisting: false)
                    }
                    .buttonStyle(RDSessionControlButtonStyle(tone: .active, horizontalPadding: 14, verticalPadding: 8))
                }
                Button(controller.statusCardShowRetry ? "退出" : "取消连接") {
                    controller.cancelAndDisconnect()
                }
                .buttonStyle(RDSessionControlButtonStyle(horizontalPadding: 14, verticalPadding: 8))
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .frame(maxWidth: 380)
        .rdLiquidGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(24)
    }
}

// MARK: - Session Quality Sheet

private struct IOSQualitySheet: View {
    @ObservedObject var controller: MobileRemoteSessionController
    @Environment(\.dismiss) private var dismiss

    private static let resolutions: [(label: String, w: Int, h: Int)] = [
        ("1280 × 720", 1280, 720),
        ("1920 × 1080", 1920, 1080),
        ("2560 × 1440", 2560, 1440),
        ("2560 × 1600", 2560, 1600),
        ("3840 × 2160", 3840, 2160),
    ]
    private static let fpsList: [Int] = [30, 60, 90, 120]

    var body: some View {
        NavigationStack {
            Form {
                Section("预设画质") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        RDGlassContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                presetBtn("1080p60") {
                                    var o = StreamOptions.fromPreset(.custom)
                                    o.width = 1920; o.height = 1080; o.fps = 60; o.bitrateMbps = 22
                                    controller.draftOptions = o
                                }
                                presetBtn("1080p120") { controller.draftOptions = StreamOptions.fromPreset(.ultra120) }
                                presetBtn("2K60") { controller.draftOptions = StreamOptions.fromPreset(.high2K) }
                                presetBtn("省流") { controller.draftOptions = StreamOptions.fromPreset(.saver) }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    Text(controller.codecCapabilityHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("视频参数（应用后自动重连）") {
                    Picker("分辨率", selection: Binding(
                        get: { "\(controller.draftOptions.width)x\(controller.draftOptions.height)" },
                        set: { raw in
                            let p = raw.split(separator: "x").compactMap { Int($0) }
                            if p.count == 2 {
                                controller.draftOptions.width = p[0]
                                controller.draftOptions.height = p[1]
                                controller.draftOptions.preset = .custom
                            }
                        }
                    )) {
                        ForEach(Self.resolutions, id: \.label) { r in
                            Text(r.label).tag("\(r.w)x\(r.h)")
                        }
                    }

                    Picker("帧率", selection: $controller.draftOptions.fps) {
                        ForEach(Self.fpsList, id: \.self) { f in Text("\(f) FPS").tag(f) }
                    }

                    Picker("编码", selection: $controller.draftOptions.codec) {
                        Text("自动").tag(VideoCodecPreference.auto)
                        Text("H.264").tag(VideoCodecPreference.h264)
                        Text("HEVC").tag(VideoCodecPreference.h265)
                        Text("AV1").tag(VideoCodecPreference.av1)
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("码率")
                            Spacer()
                            Text("\(controller.draftOptions.bitrateMbps) Mbps")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(controller.draftOptions.bitrateMbps) },
                                set: { controller.draftOptions.bitrateMbps = Int($0.rounded()) }
                            ),
                            in: 2...150,
                            step: 1
                        )
                    }
                }

                Section("实时 GPU CAS 锐化（立即生效）") {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("锐化强度")
                            Spacer()
                            Text("\(controller.draftOptions.sharpeningPercent)%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(controller.draftOptions.sharpeningPercent) },
                                set: { controller.applyLiveSharpening(Int($0.rounded())) }
                            ),
                            in: 0...100,
                            step: 1
                        )
                    }
                }

                Section("高级选项") {
                    Toggle("硬件解码 (VideoToolbox)", isOn: $controller.draftOptions.hardwareDecoding)
                    Toggle("Full Range (0-255)", isOn: $controller.draftOptions.fullColorRange)
                    Toggle("10-bit 色彩", isOn: $controller.draftOptions.enable10Bit)
                    Toggle("YUV 4:4:4", isOn: $controller.draftOptions.enableYuv444)
                    Toggle("自动匹配远程分辨率", isOn: Binding(
                        get: { controller.autoMatchResolution },
                        set: { controller.setAutoMatchResolution($0) }
                    ))
                    .disabled(!controller.hasPeerChannel)

                    if controller.hasPeerChannel {
                        Button("恢复远程主机原分辨率") {
                            Task { await controller.restoreRemoteResolution() }
                        }
                    }
                }
            }
            .navigationTitle("实时画质与编码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用并重连") {
                        controller.applyDraftQualityAndReconnect()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    @ViewBuilder
    private func presetBtn(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(.medium))
            .rdGlassButton()
            .controlSize(.small)
    }
}

// MARK: - Session Clipboard Sheet

private struct IOSClipboardSheet: View {
    @ObservedObject var controller: MobileRemoteSessionController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("双向文本同步") {
                    Toggle("自动同步剪贴板（防回声去重）", isOn: Binding(
                        get: { controller.clipboardSyncEnabled },
                        set: { _ in controller.toggleClipboardAutoSync() }
                    ))
                }

                Section("手动触发") {
                    Button {
                        Task {
                            await controller.pushClipboardToRemote()
                            dismiss()
                        }
                    } label: {
                        Label("推送本机剪贴板到远程主机", systemImage: "arrow.up.doc")
                    }

                    Button {
                        Task {
                            await controller.pullClipboardFromRemote()
                            dismiss()
                        }
                    } label: {
                        Label("拉取远程剪贴板到本机", systemImage: "arrow.down.doc")
                    }
                }
            }
            .navigationTitle("剪贴板同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Touch Gesture Help Sheet

private struct IOSHelpSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("触控模式（默认）") {
                    Label("单指轻触 / 双击：目标位置左键单击 / 双击", systemImage: "hand.tap")
                    Label("单指直接按住拖动：立即左键拖拽 / 框选多选 / 拖移窗口", systemImage: "hand.draw")
                    Label("单指原地长按 / 双指轻触：鼠标右键菜单", systemImage: "hand.point.up.left")
                    Label("双指上下 / 左右滑动：在手指位置滚轮滚动", systemImage: "scroll")
                    Label("双指捏合 / 三指拖动：局部缩放与平移画面", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                Section("鼠标模式") {
                    Label("单指滑动：相对移动虚拟光标", systemImage: "cursorarrow.motionlines")
                    Label("单指轻触：左键点击；双击后按住拖动：左键拖拽", systemImage: "hand.tap")
                    Label("双指轻触 / 单指长按：鼠标右键；双指滑动：滚轮滚动", systemImage: "hand.point.up.left")
                }
                Section("键盘与悬浮胶囊") {
                    Label("拖动悬浮胶囊可吸附停靠到屏幕边缘", systemImage: "capsule")
                    Label("支持蓝牙/妙控外接键盘硬件按键直通", systemImage: "keyboard")
                    Label("点击「键盘」可调出系统输入法发送中文/英文", systemImage: "textformat")
                }
            }
            .navigationTitle("操作手势指南")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
