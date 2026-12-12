import SwiftUI
import AppKit
import CryptoKit
import Darwin
import RemoteDeskCore

// MARK: - Session Context Records

public struct AgentPeerSessionContext: Sendable {
    public let agentPort: Int
    public let agentAuthKey: String

    public init(agentPort: Int, agentAuthKey: String) {
        self.agentPort = agentPort
        self.agentAuthKey = agentAuthKey
    }
}

public struct RemoteSessionLockContext: Sendable {
    public let localDeviceKey: String
    public let localDeviceName: String
    public let targetDeviceKey: String?
    public let syncServerUrl: String?
    public let syncSessionToken: String?
    public let syncServerCertThumbprint: String?
    public let onSyncedDevicesUpdated: (@Sendable ([SyncedDeviceInfo]) -> Void)?

    public init(
        localDeviceKey: String,
        localDeviceName: String,
        targetDeviceKey: String?,
        syncServerUrl: String?,
        syncSessionToken: String?,
        syncServerCertThumbprint: String?,
        onSyncedDevicesUpdated: (@Sendable ([SyncedDeviceInfo]) -> Void)?
    ) {
        self.localDeviceKey = localDeviceKey
        self.localDeviceName = localDeviceName
        self.targetDeviceKey = targetDeviceKey
        self.syncServerUrl = syncServerUrl
        self.syncSessionToken = syncSessionToken
        self.syncServerCertThumbprint = syncServerCertThumbprint
        self.onSyncedDevicesUpdated = onSyncedDevicesUpdated
    }
}

public enum SessionPopoverKind: Equatable {
    case none
    case quality
    case hotkeys
    case help
}

// MARK: - Session State Controller

@MainActor
public final class RemoteSessionController: ObservableObject {
    private static let maxClipboardTextLength = 1_000_000
    private static let maxClipboardImagePngBytes = 8 * 1024 * 1024

    public let device: DeviceProfile
    public let targetHost: String
    public let linkHint: String
    public let peerContext: AgentPeerSessionContext?
    public let lockContext: RemoteSessionLockContext?
    private let onStreamOptionsChanged: ((StreamOptions) -> Void)?
    private let onSessionPrefsChanged: ((Bool, Bool) -> Void)?
    public var onRequestFullscreenToggle: (() -> Void)?
    public var onRequestWindowClose: (() -> Void)?

    private let sessionId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let peerClient: AgentPeerClient?
    private let syncApiClient: SyncApiClient?
    private var identity: GameStreamIdentity?
    private var gsClient: GameStreamClient?

    @Published public var activeSession: NativeStreamSession?
    @Published public var currentOptions: StreamOptions
    @Published public var draftOptions: StreamOptions
    @Published public var codecCapabilityHint: String

    @Published public var inputMode: ControlInputMode = .officeFreePointer
    @Published public var isPointerLocked: Bool = false
    @Published public var isFullscreen: Bool = false
    @Published public var isCapsuleExpanded: Bool = true
    @Published public var activePopover: SessionPopoverKind = .none

    @Published public var isMuted: Bool = false
    @Published public var isHudVisible: Bool = false
    @Published public var autoMatchResolution: Bool
    @Published public var clipboardSyncEnabled: Bool
    @Published public var privacyEnabled: Bool = false
    @Published public var pendingPowerConfirmAction: String?

    @Published public var statusDotColor: Color = Color(hex: 0xFF9F0A)
    @Published public var showStatusCard: Bool = true
    @Published public var statusCardTitle: String = "正在初始化原生串流引擎…"
    @Published public var statusCardDetail: String = ""
    @Published public var statusCardShowRetry: Bool = false

    @Published public var toastMessage: String?
    @Published public var latestMetrics: StreamMetrics = StreamMetrics()

    public weak var metalView: MetalStreamNSView?

    private var connectionGeneration: Int = 0
    private var connectTask: Task<Void, Never>?
    private var clipboardTimer: Timer?
    private var heartbeatTimer: Timer?
    private var powerConfirmTimer: Timer?
    private var toastTimer: Timer?
    private var capsuleHideTimer: Timer?
    private var isPointerInCapsule: Bool = false
    private var isClosing: Bool = false
    private var displayOverrideApplied: Bool = false
    private var displayApplyAttempted: Bool = false
    private var launchedRemoteStream: Bool = false
    private var firstFrameReceived: Bool = false
    private var syncLockAcquired: Bool = false
    private var peerLockAcquired: Bool = false
    private var clipboardPollInFlight: Bool = false
    private var lastClipboardSha256: String?
    private var lastLocalPasteboardChangeCount: Int = NSPasteboard.general.changeCount
    private var connectWatchdogTask: Task<Void, Never>?
    private var firstFrameWatchdogTask: Task<Void, Never>?
    public private(set) var teardownTask: Task<Void, Never>?

    public var currentSessionId: String { sessionId }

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
        return "画质 · \(resTag) \(currentOptions.fps)"
    }

    public init(
        device: DeviceProfile,
        targetHost: String,
        linkHint: String,
        peerContext: AgentPeerSessionContext?,
        lockContext: RemoteSessionLockContext?,
        autoMatchResolution: Bool,
        autoSyncClipboard: Bool,
        onStreamOptionsChanged: ((StreamOptions) -> Void)?,
        onSessionPrefsChanged: ((Bool, Bool) -> Void)?
    ) {
        self.device = device
        self.targetHost = targetHost
        self.linkHint = linkHint.isEmpty ? "直连" : linkHint
        self.peerContext = peerContext
        self.lockContext = lockContext
        self.autoMatchResolution = autoMatchResolution
        self.clipboardSyncEnabled = autoSyncClipboard
        self.onStreamOptionsChanged = onStreamOptionsChanged
        self.onSessionPrefsChanged = onSessionPrefsChanged

        let normalized = StreamOptions.normalize(device.stream)
        self.currentOptions = normalized
        self.draftOptions = normalized
        let mask = StreamCoreBridge.shared.querySupportedCodecs()
        self.codecCapabilityHint = StreamViewportMapper.formatCapabilitySummary(mask)

        self.peerClient = peerContext != nil ? AgentPeerClient() : nil
        if let lc = lockContext,
           let url = lc.syncServerUrl, !url.isEmpty,
           let tok = lc.syncSessionToken, !tok.isEmpty,
           let targetKey = lc.targetDeviceKey, !targetKey.isEmpty {
            self.syncApiClient = SyncApiClient()
        } else {
            self.syncApiClient = nil
        }
    }

    public func start() {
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

    public func cancelActiveConnection() {
        cancelWatchdogs()
        connectTask?.cancel()
        onRequestWindowClose?()
    }

    public func cleanupAndClose() {
        guard !isClosing else { return }
        isClosing = true
        connectTask?.cancel()
        cancelWatchdogs()
        clipboardTimer?.invalidate()
        heartbeatTimer?.invalidate()
        powerConfirmTimer?.invalidate()
        toastTimer?.invalidate()
        capsuleHideTimer?.invalidate()

        metalView?.releasePointerLock(notify: false)
        let sess = activeSession
        activeSession = nil
        metalView?.session = nil

        let restoreNeeded = peerContext != nil && (displayOverrideApplied || displayApplyAttempted || autoMatchResolution)
        let privacyWasOn = privacyEnabled || peerContext != nil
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

        teardownTask = Task.detached {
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
        setConnecting("正在初始化原生串流引擎…", detail: "目标主机 \(targetHost) · \(currentOptions.width)×\(currentOptions.height) @ \(currentOptions.fps)fps")
        armConnectWatchdog(generation: generation)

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
                    setError("该设备当前不可被远控", detail: peerCheck.error ?? "目标设备当前正处于远控会话中。")
                    return
                }
                startSessionHeartbeatTimer()
            }

            if isStale(generation) { return }

            if cancelExisting {
                await gsClient.cancelSession(host: targetHost)
            }

            if isStale(generation) { return }

            if let pCtx = peerContext, let pClient = peerClient, autoMatchResolution {
                displayApplyAttempted = true
                setConnecting("正在匹配远程显示器分辨率…", detail: "\(currentOptions.width)×\(currentOptions.height) @ \(currentOptions.fps)Hz")
                let disp = await pClient.applyDisplayMode(
                    targetHost: targetHost,
                    agentPort: pCtx.agentPort,
                    agentAuthKey: pCtx.agentAuthKey,
                    width: currentOptions.width,
                    height: currentOptions.height,
                    refreshRate: currentOptions.fps,
                    sessionId: sessionId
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
                setError("目标设备正被远控", detail: "目标主机当前已存在活跃远控会话，暂不可被其他设备远控。")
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
                    let hostName = HostNetworkInfoProvider.getLocalNetworkInfo().hostName
                    let pairRes = await orchestrator.nativeAutoPair(
                        gsClient: gsClient,
                        targetHost: targetHost,
                        agentPort: pCtx.agentPort,
                        agentAuthKey: pCtx.agentAuthKey,
                        clientName: hostName,
                        securityPin: nil
                    )
                    if isStale(generation) { return }
                    if pairRes.status == .needSecurityPin || pairRes.status == .invalidSecurityPin {
                        await cleanupAfterConnectFailure(cancelRemoteStream: false)
                        setError("需要输入目标电脑独立安全密码", detail: "请返回设备列表重新点击「一键高刷连接」，输入独立安全密码完成首次验证。")
                        return
                    }
                    if !pairRes.isSuccess {
                        await cleanupAfterConnectFailure(cancelRemoteStream: false)
                        setError("自动配对失败", detail: pairRes.message)
                        return
                    }
                    serverInfo = try await gsClient.getServerInfo(host: targetHost)
                } else {
                    await cleanupAfterConnectFailure(cancelRemoteStream: false)
                    setError("目标主机尚未配对", detail: "请返回设备列表选中该设备并点击「配对设备」。")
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

            let launch: GameStreamLaunchResult
            if shouldResume {
                do {
                    launch = try await gsClient.launchOrResume(
                        host: targetHost,
                        appId: targetApp.id,
                        width: currentOptions.width,
                        height: currentOptions.height,
                        fps: currentOptions.fps,
                        resumeIfRunning: true
                    )
                } catch {
                    if isStale(generation) { return }
                    setConnecting("恢复会话失败，正在重新启动桌面…", detail: "清理残留流后重建连接")
                    await gsClient.cancelSession(host: targetHost)
                    launch = try await gsClient.launchOrResume(
                        host: targetHost,
                        appId: targetApp.id,
                        width: currentOptions.width,
                        height: currentOptions.height,
                        fps: currentOptions.fps,
                        resumeIfRunning: false
                    )
                }
            } else {
                launch = try await gsClient.launchOrResume(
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

            let mask = await Task.detached { StreamCoreBridge.shared.querySupportedCodecs() }.value
            let (nativeCodecId, _, fellBack) = StreamViewportMapper.resolveEffectiveCodec(requested: currentOptions.codec, supportedMask: mask)
            if fellBack {
                showToast("本机不支持所选编码，已自动回退至 H.264")
            }

            let session = NativeStreamSession()
            attachCallbacks(to: session, generation: generation)
            activeSession = session

            let pixelSize: (width: Int, height: Int) = metalView?.currentPixelSize() ?? (width: 1280, height: 760)
            let isRemoteNet = !linkHint.contains("局域网")
            let capturedHost = targetHost
            let capturedInfo = serverInfo
            let capturedOptions = currentOptions

            setConnecting("正在建立加密音视频通道…", detail: "握手 RTSP / ENet 媒体传输流")
            try await Task.detached {
                try session.start(
                    viewportWidth: pixelSize.width,
                    viewportHeight: pixelSize.height,
                    host: capturedHost,
                    serverInfo: capturedInfo,
                    launch: launch,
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

    private func armConnectWatchdog(generation: Int) {
        connectWatchdogTask?.cancel()
        connectWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.handleWatchdogTimeout(
                generation: generation,
                title: "远控连接超时",
                detail: "20 秒内未能建立加密媒体通道，已自动释放远控锁并清理会话，请重试连接。"
            )
        }
    }

    private func armFirstFrameWatchdog(generation: Int) {
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.handleWatchdogTimeout(
                generation: generation,
                title: "等待首帧画面超时",
                detail: "已握手但 10 秒内未收到视频帧，已自动释放远控锁与分辨率设置，请检查 UDP 47998-48010 端口后重试。"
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
        metalView?.setInputMode(.officeFreePointer, autoLockIfInside: false)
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
                _ = await pClient.restoreDisplayMode(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey)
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
                self.metalView?.focusSurface()
                self.showToast(
                    self.inputMode == .gameRelativeLock
                        ? "已进入游戏锁定模式 · 按 Ctrl+Alt 释放光标"
                        : "已连接 · 办公自由模式 · F11 全屏 · Ctrl+Alt+H 查看提示",
                    duration: 4.2
                )
            }
        }

        session.onDisconnected = { [weak self] code, message in
            Task { @MainActor [weak self] in
                guard let self, !self.isStale(generation) else { return }
                await self.cleanupAfterConnectFailure(cancelRemoteStream: false)
                self.metalView?.setInputMode(.officeFreePointer, autoLockIfInside: false)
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
                    self.showToast("当前网络波动较大，建议在「画质」中适当降低码率")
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

    // MARK: - Toolbar Actions

    public func setInputMode(_ mode: ControlInputMode) {
        inputMode = mode
        metalView?.setInputMode(mode, autoLockIfInside: false)
        showToast(mode == .gameRelativeLock ? "游戏锁定模式：点击画面锁定光标，按 Ctrl+Alt 释放" : "已切换为办公自由模式")
    }

    public func togglePopover(_ kind: SessionPopoverKind) {
        if activePopover == kind {
            activePopover = .none
        } else {
            if kind == .quality {
                draftOptions = currentOptions
            }
            activePopover = kind
        }
    }

    public func closePopovers() {
        activePopover = .none
        metalView?.focusSurface()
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
        activePopover = .none
        showToast("正在应用新画质 \(normalized.width)×\(normalized.height) @ \(normalized.fps)fps…")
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

    public func toggleClipboardSync() {
        clipboardSyncEnabled.toggle()
        onSessionPrefsChanged?(autoMatchResolution, clipboardSyncEnabled)
        if clipboardSyncEnabled && hasPeerChannel {
            startClipboardTimer()
            showToast("双向剪贴板同步已开启")
        } else {
            clipboardTimer?.invalidate()
            showToast("双向剪贴板同步已暂停")
        }
    }

    public func togglePrivacyScreen() async {
        guard let pCtx = peerContext, let pClient = peerClient else { return }
        let target = !privacyEnabled
        let res = await pClient.setPrivacyScreen(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey, enabled: target)
        if res.ok {
            privacyEnabled = res.enabled
            showToast(res.enabled ? "已开启远程防窥黑屏" : "已关闭远程防窥黑屏")
        } else {
            showToast(res.message ?? "切换防窥模式失败")
        }
    }

    public func sendHotkey(_ id: Int32, label: String) {
        activeSession?.sendHotkey(id)
        activePopover = .none
        showToast("已发送组合键：\(label)")
    }

    public func triggerPowerAction(_ action: String, label: String) async {
        guard let pCtx = peerContext, let pClient = peerClient else { return }
        if action != "lock" && pendingPowerConfirmAction != action {
            pendingPowerConfirmAction = action
            powerConfirmTimer?.invalidate()
            powerConfirmTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.pendingPowerConfirmAction = nil
                }
            }
            showToast("安全二次确认：请在 4 秒内再次点击「\(label)」执行操作")
            return
        }

        pendingPowerConfirmAction = nil
        powerConfirmTimer?.invalidate()
        activePopover = .none
        let res = await pClient.executePowerAction(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey, action: action)
        showToast(res.message ?? (res.ok ? "已发送电源指令：\(label)" : "执行电源指令失败"))
    }

    public func toggleMute() {
        isMuted.toggle()
        activeSession?.setAudioMuted(isMuted)
        showToast(isMuted ? "已静音" : "已恢复声音")
    }

    public func toggleHud() {
        isHudVisible.toggle()
    }

    public func chooseAndUploadFiles() {
        guard hasPeerChannel else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要发送到远程主机的文件（单文件 ≤ 200 MB）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            uploadFiles(panel.urls)
        }
    }

    public func uploadFiles(_ urls: [URL]) {
        guard let pCtx = peerContext, let pClient = peerClient else {
            showToast("当前会话未启用同账号守护通道，暂不支持文件快传")
            return
        }
        let validFiles = urls.filter { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
        guard !validFiles.isEmpty else { return }

        Task {
            for (idx, fileURL) in validFiles.enumerated() {
                showToast("正在发送 (\(idx + 1)/\(validFiles.count))：\(fileURL.lastPathComponent)…", duration: 6.0)
                let res = await pClient.uploadFile(
                    targetHost: targetHost,
                    agentPort: pCtx.agentPort,
                    agentAuthKey: pCtx.agentAuthKey,
                    localFileURL: fileURL
                )
                if res.ok {
                    showToast("已送达远程下载目录：\(res.fileName ?? fileURL.lastPathComponent)")
                } else {
                    showToast(res.message ?? "发送文件失败：\(fileURL.lastPathComponent)")
                }
            }
        }
    }

    // MARK: - Fullscreen Dynamic Capsule Hover

    public func handleCapsuleHover(_ inside: Bool) {
        isPointerInCapsule = inside
        if inside {
            capsuleHideTimer?.invalidate()
            isCapsuleExpanded = true
        } else if isFullscreen && activePopover == .none {
            scheduleCapsuleAutoHide()
        }
    }

    public func updateFullscreenState(_ fullscreen: Bool) {
        isFullscreen = fullscreen
        if fullscreen {
            isCapsuleExpanded = false
        } else {
            capsuleHideTimer?.invalidate()
            isCapsuleExpanded = true
        }
    }

    private func scheduleCapsuleAutoHide() {
        capsuleHideTimer?.invalidate()
        capsuleHideTimer = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isFullscreen && !self.isPointerInCapsule && self.activePopover == .none {
                    withAnimation(.easeOut(duration: 0.2)) {
                        self.isCapsuleExpanded = false
                    }
                }
            }
        }
    }

    // MARK: - Bidirectional Clipboard Sync (1.2s poll w/ SHA-256 Echo Suppression)

    private func startClipboardTimer() {
        clipboardTimer?.invalidate()
        lastLocalPasteboardChangeCount = NSPasteboard.general.changeCount
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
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

        let pb = NSPasteboard.general
        // 1. Push local changes to remote
        if pb.changeCount != lastLocalPasteboardChangeCount {
            lastLocalPasteboardChangeCount = pb.changeCount
            if let text = pb.string(forType: .string), !text.isEmpty, text.count <= Self.maxClipboardTextLength {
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
            } else if let pngData = extractPasteboardPngData(pb), pngData.count <= Self.maxClipboardImagePngBytes {
                let sha = CryptoHexHelpers.sha256Hex(pngData)
                if sha != lastClipboardSha256 {
                    let res = await pClient.setClipboard(
                        targetHost: targetHost,
                        agentPort: pCtx.agentPort,
                        agentAuthKey: pCtx.agentAuthKey,
                        payload: AgentClipboardSetRequestDto(kind: "image_png", imageBase64: pngData.base64EncodedString())
                    )
                    if res.ok {
                        lastClipboardSha256 = res.sha256 ?? sha
                    }
                }
            }
            return
        }

        // 2. Pull remote changes to local
        let (ok, remoteClip, _) = await pClient.getClipboard(targetHost: targetHost, agentPort: pCtx.agentPort, agentAuthKey: pCtx.agentAuthKey)
        guard ok, let clip = remoteClip, let sha = clip.sha256, !sha.isEmpty, sha != lastClipboardSha256 else { return }

        if clip.kind == "text", let text = clip.text, !text.isEmpty, text.count <= Self.maxClipboardTextLength {
            lastClipboardSha256 = sha
            pb.clearContents()
            pb.setString(text, forType: .string)
            lastLocalPasteboardChangeCount = pb.changeCount
        } else if clip.kind == "image_png", let b64 = clip.imageBase64,
                  let data = Data(base64Encoded: b64), data.count <= Self.maxClipboardImagePngBytes {
            lastClipboardSha256 = sha
            pb.clearContents()
            pb.setData(data, forType: .png)
            lastLocalPasteboardChangeCount = pb.changeCount
        }
    }

    private func extractPasteboardPngData(_ pb: NSPasteboard) -> Data? {
        if let png = pb.data(forType: .png) { return png }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff) {
            return rep.representation(using: .png, properties: [:])
        }
        return nil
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

    private func acquirePeerLock() async -> (ok: Bool, error: String?) {
        guard let pClient = peerClient, let pCtx = peerContext else { return (true, nil) }
        let res = await pClient.claimSession(
            targetHost: targetHost,
            agentPort: pCtx.agentPort,
            agentAuthKey: pCtx.agentAuthKey,
            sessionId: sessionId,
            controllerDeviceKey: lockContext?.localDeviceKey ?? "",
            controllerName: lockContext?.localDeviceName ?? HostNetworkInfoProvider.getLocalNetworkInfo().hostName
        )
        if res.ok {
            peerLockAcquired = !res.unsupported
            return (true, nil)
        }
        if res.error == "NETWORK_ERROR" {
            return (true, nil)
        }
        return (false, res.message)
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
                        controllerName: self.lockContext?.localDeviceName ?? "macOS"
                    )
                }
                let sid = self.sessionId
                let pid = Int32(getpid())
                Task.detached {
                    _ = await AgentIpcClient().trySetControllingState(
                        isControlling: true,
                        ownerPid: pid,
                        leaseTtlSeconds: PeerSessionLeaseTracker.defaultLeaseTtlSeconds,
                        sessionId: sid
                    )
                }
            }
        }
    }

    // MARK: - Status & Toast Helpers

    private func setConnecting(_ title: String, detail: String) {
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

    public func showToast(_ message: String, duration: TimeInterval = 3.2) {
        guard !message.isEmpty else { return }
        toastMessage = message
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: min(max(duration, 1.0), 10.0), repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.toastMessage = nil
            }
        }
    }
}

// MARK: - Remote Session NSWindowController

@MainActor
public final class RemoteSessionWindowController: NSWindowController, NSWindowDelegate {
    private let controller: RemoteSessionController
    private let onClosed: (() -> Void)?

    public init(
        device: DeviceProfile,
        targetHost: String,
        linkHint: String,
        peerContext: AgentPeerSessionContext? = nil,
        lockContext: RemoteSessionLockContext? = nil,
        autoMatchResolution: Bool = false,
        autoSyncClipboard: Bool = true,
        onStreamOptionsChanged: ((StreamOptions) -> Void)? = nil,
        onSessionPrefsChanged: ((Bool, Bool) -> Void)? = nil,
        onClosed: (() -> Void)? = nil
    ) {
        self.controller = RemoteSessionController(
            device: device,
            targetHost: targetHost,
            linkHint: linkHint,
            peerContext: peerContext,
            lockContext: lockContext,
            autoMatchResolution: autoMatchResolution,
            autoSyncClipboard: autoSyncClipboard,
            onStreamOptionsChanged: onStreamOptionsChanged,
            onSessionPrefsChanged: onSessionPrefsChanged
        )
        self.onClosed = onClosed

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "RemoteDesk · \(device.name) (\(targetHost))"
        win.minSize = NSSize(width: 800, height: 520)
        win.backgroundColor = .black
        win.collectionBehavior.insert(.fullScreenPrimary)
        win.center()

        super.init(window: win)
        win.delegate = self

        let rootView = RemoteSessionOverlayView(controller: controller)
        win.contentView = NSHostingView(rootView: rootView)

        controller.onRequestFullscreenToggle = { [weak self] in
            self?.window?.toggleFullScreen(nil)
        }
        controller.onRequestWindowClose = { [weak self] in
            self?.window?.close()
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    public var sessionId: String { controller.currentSessionId }
    public var teardownTask: Task<Void, Never>? { controller.teardownTask }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        controller.start()
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        controller.metalView?.releasePointerLock(notify: true)
        controller.updateFullscreenState(true)
        controller.showToast("已进入全屏模式 · 鼠标移至顶部唤出控制栏 · F11 退出")
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        controller.metalView?.releasePointerLock(notify: true)
        controller.updateFullscreenState(false)
    }

    public func windowDidResignKey(_ notification: Notification) {
        controller.metalView?.releasePointerLock(notify: true)
    }

    public func windowWillClose(_ notification: Notification) {
        controller.cleanupAndClose()
        onClosed?()
    }
}

// MARK: - Remote Session SwiftUI Overlay Stack (Dynamic Capsule + Popovers + Click-Through Telemetry HUD)

private struct RemoteSessionOverlayView: View {
    @ObservedObject var controller: RemoteSessionController

    private static let resolutions: [(label: String, w: Int, h: Int)] = [
        ("1280 × 720", 1280, 720),
        ("1920 × 1080", 1920, 1080),
        ("2560 × 1440", 2560, 1440),
        ("2560 × 1600", 2560, 1600),
        ("3840 × 2160", 3840, 2160),
    ]
    private static let fpsList: [Int] = [30, 60, 90, 120, 144, 240]

    var body: some View {
        ZStack {
            // Native Metal Video Canvas
            MetalStreamView(
                session: controller.activeSession,
                streamWidth: controller.currentOptions.width,
                streamHeight: controller.currentOptions.height,
                sharpeningPercent: controller.currentOptions.sharpeningPercent
            ) { mtlView in
                controller.metalView = mtlView
                mtlView.onInputModeChanged = { [weak controller] mode, locked in
                    Task { @MainActor in
                        controller?.inputMode = mode
                        controller?.isPointerLocked = locked
                    }
                }
                mtlView.onToggleFullscreenRequested = { [weak controller] in
                    Task { @MainActor in controller?.onRequestFullscreenToggle?() }
                }
                mtlView.onDisconnectRequested = { [weak controller] in
                    Task { @MainActor in controller?.onRequestWindowClose?() }
                }
                mtlView.onToggleHelpRequested = { [weak controller] in
                    Task { @MainActor in controller?.togglePopover(.help) }
                }
                mtlView.onFilesDropped = { [weak controller] urls in
                    Task { @MainActor in controller?.uploadFiles(urls) }
                }
            }
            .ignoresSafeArea()

            // Top-Edge Fullscreen Pull Tab or Floating Dynamic Capsule
            VStack(spacing: 8) {
                if controller.isFullscreen && !controller.isCapsuleExpanded {
                    fullscreenPullTab
                } else {
                    dynamicCapsuleToolbar
                }

                if controller.isPointerLocked {
                    pointerLockHintBanner
                }

                // Active Popover Cards
                switch controller.activePopover {
                case .quality:
                    qualityPopoverCard
                case .hotkeys:
                    hotkeysAndPowerPopoverCard
                case .help:
                    helpOverlayCard
                case .none:
                    EmptyView()
                }

                Spacer()
            }
            .padding(.top, controller.isFullscreen && !controller.isCapsuleExpanded ? 4 : 10)
            .animation(.easeOut(duration: 0.18), value: controller.isCapsuleExpanded)
            .animation(.easeOut(duration: 0.16), value: controller.activePopover)

            // Top-Right Click-Through Telemetry Performance HUD
            if controller.isHudVisible {
                VStack {
                    HStack {
                        Spacer()
                        telemetryHudCard
                    }
                    Spacer()
                }
                .padding(.top, 60)
                .padding(.trailing, 16)
                .allowsHitTesting(false)
            }

            // Center Connecting / Error Status Card
            if controller.showStatusCard {
                centerStatusCard
            }

            // Bottom Floating Toast Banner
            if let toast = controller.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color(hex: 0xF5F5F7))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(hex: 0x1C1C1E).opacity(0.92))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                        )
                        .padding(.bottom, 22)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Fullscreen Pull Tab

    private var fullscreenPullTab: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(controller.statusDotColor)
                .frame(width: 7, height: 7)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.white.opacity(0.5))
                .frame(width: 26, height: 3)
            Text("展开控制栏")
                .font(.system(size: 11))
                .foregroundStyle(Color(hex: 0x98989D))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(Color(hex: 0x1C1C1E).opacity(0.88))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .padding(.horizontal, 40)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                controller.handleCapsuleHover(true)
            }
        }
    }

    // MARK: - Floating Glass Dynamic Capsule

    private var dynamicCapsuleToolbar: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(controller.statusDotColor)
                .frame(width: 8, height: 8)
                .padding(.leading, 2)

            Text(controller.device.name)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color(hex: 0xF5F5F7))
                .lineLimit(1)

            Text(controller.linkHint)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color(hex: 0xD1D1D6))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.12)))

            // Mode Segmented Pill (办公自由 / 游戏锁定)
            HStack(spacing: 2) {
                Button("办公自由") {
                    controller.setInputMode(.officeFreePointer)
                }
                .buttonStyle(RDCapsuleGlassButtonStyle(
                    tone: controller.inputMode == .officeFreePointer ? .active : .normal,
                    horizontalPadding: 8,
                    verticalPadding: 4
                ))
                .help("默认不锁鼠，光标可自由移出画面 (Ctrl+Alt+G)")

                Button("游戏锁定") {
                    controller.setInputMode(.gameRelativeLock)
                }
                .buttonStyle(RDCapsuleGlassButtonStyle(
                    tone: controller.inputMode == .gameRelativeLock ? .active : .normal,
                    horizontalPadding: 8,
                    verticalPadding: 4
                ))
                .help("点击画面后锁定光标；按 Ctrl+Alt 释放 (Ctrl+Alt+G)")
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.08)))

            Button(controller.qualitySummaryLabel) {
                controller.togglePopover(.quality)
            }
            .buttonStyle(RDCapsuleGlassButtonStyle(tone: controller.activePopover == .quality ? .active : .normal))

            Button("传文件") {
                controller.chooseAndUploadFiles()
            }
            .buttonStyle(RDCapsuleGlassButtonStyle())
            .disabled(!controller.hasPeerChannel)

            Button("剪贴板") {
                controller.toggleClipboardSync()
            }
            .buttonStyle(RDCapsuleGlassButtonStyle(tone: controller.clipboardSyncEnabled && controller.hasPeerChannel ? .active : .normal))
            .disabled(!controller.hasPeerChannel)

            Button("防窥") {
                Task { await controller.togglePrivacyScreen() }
            }
            .buttonStyle(RDCapsuleGlassButtonStyle(tone: controller.privacyEnabled ? .warning : .normal))
            .disabled(!controller.hasPeerChannel)

            Button("热键/电源") {
                controller.togglePopover(.hotkeys)
            }
            .buttonStyle(RDCapsuleGlassButtonStyle(tone: controller.activePopover == .hotkeys ? .active : .normal))

            Button(controller.isMuted ? "已静音" : "声音") {
                controller.toggleMute()
            }
            .buttonStyle(RDCapsuleGlassButtonStyle(tone: controller.isMuted ? .warning : .normal))

            Button("仪表盘") {
                controller.toggleHud()
            }
            .buttonStyle(RDCapsuleGlassButtonStyle(tone: controller.isHudVisible ? .active : .normal))

            Button(controller.isFullscreen ? "退出全屏" : "全屏") {
                controller.onRequestFullscreenToggle?()
            }
            .buttonStyle(RDCapsuleGlassButtonStyle())
            .help("F11 / Ctrl+Alt+F")

            Button("提示") {
                controller.togglePopover(.help)
            }
            .buttonStyle(RDCapsuleGlassButtonStyle(tone: controller.activePopover == .help ? .active : .normal))
            .help("Ctrl+Alt+H")

            Button("断开") {
                controller.onRequestWindowClose?()
            }
            .buttonStyle(RDCapsuleGlassButtonStyle(tone: .danger))
            .help("Ctrl+Alt+Shift+Q")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blendingMode: .withinWindow, state: .active)
                Color(hex: 0x1C1C1E).opacity(0.68)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.45), radius: 14, x: 0, y: 6)
        .onHover { hovering in
            controller.handleCapsuleHover(hovering)
        }
    }

    // MARK: - Pointer Lock Hint Banner

    private var pointerLockHintBanner: some View {
        HStack(spacing: 7) {
            Circle().fill(Color(hex: 0x0A84FF)).frame(width: 7, height: 7)
            Text("已锁定鼠标 · 按 Ctrl+Alt 释放 · Ctrl+Alt+Shift+Q 断开")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color(hex: 0xF5F5F7))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color(hex: 0x1C1C1E).opacity(0.88)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .allowsHitTesting(false)
    }

    // MARK: - Click-Through Telemetry HUD

    private var telemetryHudCard: some View {
        let m = controller.latestMetrics
        let mbps = m.bitrateKbps > 0 ? Double(m.bitrateKbps) / 1000.0 : Double(controller.currentOptions.bitrateMbps)
        let resText = (m.videoWidth > 0 && m.videoHeight > 0)
            ? "\(m.videoWidth)×\(m.videoHeight)"
            : "\(controller.currentOptions.width)×\(controller.currentOptions.height)"

        return VStack(alignment: .leading, spacing: 4) {
            Text("性能仪表盘 · \(controller.linkHint) · \(resText)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color(hex: 0xF5F5F7))
            Text(String(format: "FPS: %.1f (收帧 %.1f) · 丢帧 %u", m.renderedFps, m.receivedFps, m.droppedFrames))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(hex: 0x30D158))
            Text(String(format: "Decode: %.1f ms", m.decodeTimeMs))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color(hex: 0xD1D1D6))
            Text(String(format: "RTT: %@ · Bitrate: %.1f Mbps", m.rttMs > 0 ? "\(m.rttMs) ms" : "--", mbps))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Color(hex: 0xD1D1D6))
            Text("\(m.codecDisplayName) · \(m.qualitySummaryTag)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(hex: 0x98989D))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minWidth: 235, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(hex: 0x1C1C1E).opacity(0.86))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
    }

    // MARK: - Quality Hot-Switch Popover

    private var qualityPopoverCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("实时画质与编码热切换")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(Color(hex: 0xF5F5F7))
                Spacer()
                Button("关闭") { controller.closePopovers() }
                    .buttonStyle(RDCapsuleGlassButtonStyle(horizontalPadding: 8, verticalPadding: 3))
            }

            Text(controller.codecCapabilityHint)
                .font(.system(size: 11))
                .foregroundStyle(Color(hex: 0x98989D))

            // Quick Presets
            HStack(spacing: 6) {
                quickPresetBtn("1080p 120") { controller.draftOptions = StreamOptions.fromPreset(.ultra120) }
                quickPresetBtn("2K 60") { controller.draftOptions = StreamOptions.fromPreset(.high2K) }
                quickPresetBtn("4K 60") {
                    var o = StreamOptions.fromPreset(.custom)
                    o.width = 3840; o.height = 2160; o.fps = 60; o.bitrateMbps = 65; o.codec = .h265
                    controller.draftOptions = o
                }
                quickPresetBtn("省流") { controller.draftOptions = StreamOptions.fromPreset(.saver) }
            }

            // Pickers
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("分辨率").font(.system(size: 11)).foregroundStyle(Color(hex: 0x98989D))
                    Picker("", selection: Binding(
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
                    }.labelsHidden()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("帧率").font(.system(size: 11)).foregroundStyle(Color(hex: 0x98989D))
                    Picker("", selection: $controller.draftOptions.fps) {
                        ForEach(Self.fpsList, id: \.self) { f in Text("\(f) FPS").tag(f) }
                    }.labelsHidden()
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("编码").font(.system(size: 11)).foregroundStyle(Color(hex: 0x98989D))
                    Picker("", selection: $controller.draftOptions.codec) {
                        Text("自动").tag(VideoCodecPreference.auto)
                        Text("HEVC").tag(VideoCodecPreference.h265)
                        Text("H.264").tag(VideoCodecPreference.h264)
                        Text("AV1").tag(VideoCodecPreference.av1)
                    }.labelsHidden()
                }
            }

            // Bitrate Slider
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("码率").font(.system(size: 11.5)).foregroundStyle(Color(hex: 0x98989D))
                    Spacer()
                    Text("\(controller.draftOptions.bitrateMbps) Mbps")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: 0xF5F5F7))
                }
                Slider(
                    value: Binding(
                        get: { Double(controller.draftOptions.bitrateMbps) },
                        set: { controller.draftOptions.bitrateMbps = Int($0.rounded()) }
                    ),
                    in: 2...150,
                    step: 1
                )
                .tint(Color(hex: 0x0A84FF))
            }

            // Real-Time GPU CAS Sharpening Slider
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("GPU CAS 锐化（实时生效）").font(.system(size: 11.5)).foregroundStyle(Color(hex: 0x98989D))
                    Spacer()
                    Text("\(controller.draftOptions.sharpeningPercent)%")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: 0xF5F5F7))
                }
                Slider(
                    value: Binding(
                        get: { Double(controller.draftOptions.sharpeningPercent) },
                        set: { controller.applyLiveSharpening(Int($0.rounded())) }
                    ),
                    in: 0...100,
                    step: 1
                )
                .tint(Color(hex: 0x0A84FF))
            }

            // Toggles
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 14) {
                    Toggle("硬件解码", isOn: $controller.draftOptions.hardwareDecoding)
                    Toggle("Full Range", isOn: $controller.draftOptions.fullColorRange)
                    Toggle("10-bit", isOn: $controller.draftOptions.enable10Bit)
                    Toggle("YUV 4:4:4", isOn: $controller.draftOptions.enableYuv444)
                }
                Toggle("自动匹配远程分辨率", isOn: Binding(
                    get: { controller.autoMatchResolution },
                    set: { controller.setAutoMatchResolution($0) }
                ))
                .disabled(!controller.hasPeerChannel)
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 11.5))
            .foregroundStyle(Color(hex: 0xF5F5F7))

            HStack {
                Button("恢复远程原分辨率") {
                    Task { await controller.restoreRemoteResolution() }
                }
                .buttonStyle(RDCapsuleGlassButtonStyle())
                .disabled(!controller.hasPeerChannel)

                Spacer()

                Button("应用并重连") {
                    controller.applyDraftQualityAndReconnect()
                }
                .buttonStyle(RDCapsuleGlassButtonStyle(tone: .active, horizontalPadding: 14, verticalPadding: 7))
            }
        }
        .padding(18)
        .frame(width: 450)
        .background(popoverGlassBackground)
    }

    @ViewBuilder
    private func quickPresetBtn(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(RDCapsuleGlassButtonStyle(horizontalPadding: 10, verticalPadding: 5))
    }

    // MARK: - Hotkeys & Remote Power Popover

    private var hotkeysAndPowerPopoverCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("远程组合键与电源控制")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color(hex: 0xF5F5F7))
                Spacer()
                Button("关闭") { controller.closePopovers() }
                    .buttonStyle(RDCapsuleGlassButtonStyle(horizontalPadding: 8, verticalPadding: 3))
            }

            Text("发送 Windows 系统组合键")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(hex: 0x98989D))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                hotkeyBtn("Ctrl+Alt+Del", id: StreamCoreBridge.hotkeyCtrlAltDel)
                hotkeyBtn("Win", id: StreamCoreBridge.hotkeyWin)
                hotkeyBtn("Win+D (桌面)", id: StreamCoreBridge.hotkeyWinD)
                hotkeyBtn("Alt+Tab", id: StreamCoreBridge.hotkeyAltTab)
                hotkeyBtn("任务管理器", id: StreamCoreBridge.hotkeyCtrlShiftEsc)
                hotkeyBtn("Win+L (锁屏)", id: StreamCoreBridge.hotkeyWinL)
            }

            Divider().overlay(Color.white.opacity(0.14))

            Text("远程电源控制（需同账号守护服务）")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(hex: 0x98989D))

            VStack(spacing: 6) {
                Button {
                    Task { await controller.triggerPowerAction("lock", label: "锁定远程屏幕") }
                } label: {
                    Text("锁定远程屏幕").frame(maxWidth: .infinity)
                }
                .buttonStyle(RDCapsuleGlassButtonStyle(verticalPadding: 7))
                .disabled(!controller.hasPeerChannel)

                Button {
                    Task { await controller.triggerPowerAction("restart", label: "重启远程电脑") }
                } label: {
                    Text(controller.pendingPowerConfirmAction == "restart" ? "再次点击确认重启（4秒内）" : "重启远程电脑")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(RDCapsuleGlassButtonStyle(
                    tone: controller.pendingPowerConfirmAction == "restart" ? .warning : .normal,
                    verticalPadding: 7
                ))
                .disabled(!controller.hasPeerChannel)

                Button {
                    Task { await controller.triggerPowerAction("shutdown", label: "关闭远程电脑") }
                } label: {
                    Text(controller.pendingPowerConfirmAction == "shutdown" ? "再次点击确认关机（4秒内）" : "关闭远程电脑")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(RDCapsuleGlassButtonStyle(
                    tone: .danger,
                    verticalPadding: 7
                ))
                .disabled(!controller.hasPeerChannel)
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(popoverGlassBackground)
    }

    @ViewBuilder
    private func hotkeyBtn(_ title: String, id: Int32) -> some View {
        Button {
            controller.sendHotkey(id, label: title)
        } label: {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(RDCapsuleGlassButtonStyle(verticalPadding: 6))
    }

    // MARK: - Help Overlay Card

    private var helpOverlayCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("快捷键与操作指南")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color(hex: 0xF5F5F7))
                Spacer()
                Button("关闭") { controller.closePopovers() }
                    .buttonStyle(RDCapsuleGlassButtonStyle(horizontalPadding: 8, verticalPadding: 3))
            }
            Group {
                Text("• F11 / Ctrl+Alt+F：进入或退出全屏模式")
                Text("• Ctrl+Alt+G：切换「办公自由 / 游戏锁定」控制模式")
                Text("• Ctrl+Alt：游戏锁定模式下立即释放鼠标光标")
                Text("• Ctrl+Alt+H：显示或隐藏本操作提示卡片")
                Text("• Ctrl+Alt+Shift+Q：立即断开并关闭远控窗口")
                Text("• 直接将本地文件拖入画面可快传至远程下载目录")
            }
            .font(.system(size: 12))
            .foregroundStyle(Color(hex: 0xD1D1D6))
        }
        .padding(16)
        .frame(width: 390)
        .background(popoverGlassBackground)
    }

    // MARK: - Center Connecting / Error Status Card

    private var centerStatusCard: some View {
        VStack(spacing: 12) {
            if !controller.statusCardShowRetry {
                ProgressView()
                    .controlSize(.regular)
                    .tint(Color(hex: 0x0A84FF))
            }
            Text(controller.statusCardTitle)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Color(hex: 0xF5F5F7))
                .multilineTextAlignment(.center)
            if !controller.statusCardDetail.isEmpty {
                Text(controller.statusCardDetail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(hex: 0x98989D))
                    .multilineTextAlignment(.center)
            }
            if controller.statusCardShowRetry {
                HStack(spacing: 10) {
                    Button("重试连接") {
                        controller.startOrReconnect(cancelExisting: false)
                    }
                    .buttonStyle(RDCapsuleGlassButtonStyle(tone: .active, horizontalPadding: 14, verticalPadding: 7))

                    Button("关闭窗口") {
                        controller.onRequestWindowClose?()
                    }
                    .buttonStyle(RDCapsuleGlassButtonStyle(horizontalPadding: 14, verticalPadding: 7))
                }
                .padding(.top, 2)
            } else {
                Button("取消连接") {
                    controller.cancelActiveConnection()
                }
                .buttonStyle(RDCapsuleGlassButtonStyle(horizontalPadding: 14, verticalPadding: 6))
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 22)
        .frame(maxWidth: 460)
        .background(popoverGlassBackground)
    }

    private var popoverGlassBackground: some View {
        ZStack {
            VisualEffectView(material: .hudWindow, blendingMode: .withinWindow, state: .active)
            Color(hex: 0x1C1C1E).opacity(0.82)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.5), radius: 18, x: 0, y: 8)
    }
}
