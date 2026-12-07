import Foundation
import Darwin
import RemoteDeskCore

public enum AgentRunMode: String, Codable, Equatable, Sendable {
    case daemon = "daemon"
    case systemService = "system-service"
    case sessionBridge = "session-bridge"
}

// MARK: - Aqua Session Bridge Server (--session-bridge / LaunchAgent)

/// Runs inside the logged-in macOS Aqua GUI session (`com.remotedesk.useragent`) to execute
/// desktop-scoped operations (NSPasteboard clipboard, CoreGraphics display modes, NSWindow privacy
/// curtain, CGSession screen lock, and user Downloads path) on behalf of the root LaunchDaemon.
public final class MacSessionBridgeServer: @unchecked Sendable {
    public let socketPath: String
    private let hostOps: any HostSystemOperationsProtocol
    private let logger: (@Sendable (String) -> Void)?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let lock = NSLock()
    private var server: AgentIpcServer?

    public var isListening: Bool {
        lock.lock()
        defer { lock.unlock() }
        return server != nil
    }

    public init(
        socketPathOverride: String? = nil,
        hostOps: (any HostSystemOperationsProtocol)? = nil,
        logger: (@Sendable (String) -> Void)? = nil
    ) {
        if let override = socketPathOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            self.socketPath = URL(fileURLWithPath: override).standardizedFileURL.path
        } else {
            self.socketPath = AgentIpcConstants.getSessionBridgeSocketPath()
        }
        self.hostOps = hostOps ?? MacHostSystemOperations(isSystemService: false, logger: logger)
        self.logger = logger
    }

    deinit {
        stopSync()
    }

    public func start() throws {
        lock.lock()
        if server != nil {
            lock.unlock()
            return
        }

        let ipcServer = AgentIpcServer(socketPath: socketPath) { [weak self] request in
            guard let self else {
                return AgentIpcResponse(ok: false, error: "会话桥接服务正在关闭。")
            }
            return await self.handleRequest(request)
        }
        try ipcServer.start(socketPermissions: 0o600)
        server = ipcServer
        lock.unlock()

        logger?("MacSessionBridgeServer listening on \(socketPath).")
    }

    public func stop() async {
        let activeServer: AgentIpcServer? = lock.withLock {
            let s = server
            server = nil
            return s
        }

        activeServer?.stop()
        await hostOps.cleanupOnStop()
        logger?("MacSessionBridgeServer stopped.")
    }

    private func stopSync() {
        lock.lock()
        let activeServer = server
        server = nil
        lock.unlock()
        activeServer?.stop()
    }

    public func handleRequest(_ req: AgentIpcRequest) async -> AgentIpcResponse {
        switch req.command {
        case "ping":
            return AgentIpcResponse(ok: true, payloadJson: "\"pong\"")

        case "clipboard_get":
            let dto = await hostOps.getClipboard()
            return encodeOk(dto)

        case "clipboard_set":
            guard let json = req.payloadJson,
                  let data = json.data(using: .utf8),
                  let payload = try? decoder.decode(AgentClipboardSetRequestDto.self, from: data) else {
                return AgentIpcResponse(ok: false, error: "剪贴板载荷 JSON 无效。")
            }
            let res = await hostOps.setClipboard(payload)
            return encodeResult(ok: res.ok, value: res, error: res.message)

        case "get_upload_dir":
            let dir = await hostOps.resolveUploadDirectory()
            return encodeOk(dir.path)

        case "display_get":
            let state = await hostOps.getDisplayState()
            return encodeOk(state)

        case "display_apply":
            guard let json = req.payloadJson,
                  let data = json.data(using: .utf8),
                  let payload = try? decoder.decode(AgentDisplayApplyRequestDto.self, from: data) else {
                return AgentIpcResponse(ok: false, error: "显示器参数 JSON 无效。")
            }
            let res = await hostOps.applyDisplayMode(payload)
            return encodeResult(ok: res.ok, value: res, error: res.message)

        case "display_restore":
            let res = await hostOps.restoreDisplayMode()
            return encodeResult(ok: res.ok, value: res, error: res.message)

        case "privacy_set":
            guard let json = req.payloadJson,
                  let data = json.data(using: .utf8),
                  let payload = try? decoder.decode(AgentPrivacyRequestDto.self, from: data) else {
                return AgentIpcResponse(ok: false, error: "防窥开关参数 JSON 无效。")
            }
            let res = await hostOps.setPrivacyScreen(enabled: payload.enabled)
            return encodeResult(ok: res.ok, value: res, error: res.message)

        case "power_lock":
            let res = await hostOps.executePowerAction("lock")
            return encodeResult(ok: res.ok, value: res, error: res.message)

        default:
            return AgentIpcResponse(ok: false, error: "未知会话桥接命令：\(req.command)")
        }
    }

    private func encodeOk<T: Encodable>(_ value: T) -> AgentIpcResponse {
        guard let data = try? encoder.encode(value),
              let json = String(data: data, encoding: .utf8) else {
            return AgentIpcResponse(ok: false, error: "序列化会话桥接响应失败。")
        }
        return AgentIpcResponse(ok: true, payloadJson: json, error: nil)
    }

    private func encodeResult<T: Encodable>(ok: Bool, value: T, error: String?) -> AgentIpcResponse {
        let json = (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) }
        return AgentIpcResponse(ok: ok, payloadJson: json, error: ok ? nil : error)
    }
}

// MARK: - macOS Agent Daemon Runtime

/// Full macOS host daemon runtime wiring `SettingsStore`, `SyncApiClient` (25s checkin loop),
/// `AgentPeerServer` (TCP 47999), `AgentIpcServer` (Unix socket), `EasyTierManager`,
/// `SunshineManager`, and `MacHostSystemOperations`.
public final class AgentRuntime: @unchecked Sendable {
    public static let defaultHeartbeatIntervalSeconds: TimeInterval = 25.0

    public let isSystemService: Bool
    public let ipcSocketPath: String
    public let configURL: URL
    public let logURL: URL

    private let settingsStore: SettingsStore
    private let syncClient: SyncApiClient
    private let hostOps: any HostSystemOperationsProtocol
    private let sessionTracker: PeerSessionLeaseTracker
    private let peerBindHost: String
    private let peerPortOverride: Int?
    private let heartbeatIntervalSeconds: TimeInterval
    private let manageExternalProcesses: Bool
    private let secretKeyDirectoryOverride: URL?
    private let onStopRequested: (@Sendable () -> Void)?

    private let stateLock = NSLock()
    private var config: AgentConfigDocument = AgentConfigDocument()
    private var peerServer: AgentPeerServer?
    private var ipcServer: AgentIpcServer?
    private var heartbeatTask: Task<Void, Never>?
    private var verifyCredsTask: Task<Void, Never>?
    private var sessionWatchdogTask: Task<Void, Never>?
    private let sessionCleanupCoordinator = SessionCleanupCoordinator()
    private var isStarted = false
    private var lastAppliedEasyTierFingerprint: String?
    private var lastSunshineStartDate: Date = .distantPast
    private var sunshineConsecutiveRestarts = 0
    private var sunshineCredsVerified = false
    private var lastCheckinUtc: Int64?
    private var lastError: String?

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public var peerBoundPort: Int {
        stateLock.lock()
        let port = peerServer?.boundPort ?? 0
        stateLock.unlock()
        return port
    }

    public var currentConfig: AgentConfigDocument {
        stateLock.lock()
        defer { stateLock.unlock() }
        return config
    }

    public init(
        isSystemService: Bool = false,
        socketPathOverride: String? = nil,
        configPathOverride: String? = nil,
        logPathOverride: String? = nil,
        sessionBridgeSocketOverride: String? = nil,
        settingsStore: SettingsStore? = nil,
        syncClient: SyncApiClient = SyncApiClient(),
        hostOps: (any HostSystemOperationsProtocol)? = nil,
        sessionTracker: PeerSessionLeaseTracker = PeerSessionLeaseTracker(),
        peerBindHost: String = "0.0.0.0",
        peerPortOverride: Int? = nil,
        heartbeatIntervalSeconds: TimeInterval = AgentRuntime.defaultHeartbeatIntervalSeconds,
        manageExternalProcesses: Bool = true,
        secretKeyDirectoryOverride: URL? = nil,
        onStopRequested: (@Sendable () -> Void)? = nil
    ) {
        self.isSystemService = isSystemService
        if let override = socketPathOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            self.ipcSocketPath = URL(fileURLWithPath: override).standardizedFileURL.path
        } else {
            self.ipcSocketPath = AgentIpcConstants.getAgentSocketPath(isSystemService: isSystemService)
        }
        if let cfgOverride = configPathOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !cfgOverride.isEmpty {
            self.configURL = URL(fileURLWithPath: cfgOverride).standardizedFileURL
        } else {
            self.configURL = AgentIpcConstants.getAgentConfigPath(isSystemService: isSystemService)
        }
        if let logOverride = logPathOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !logOverride.isEmpty {
            self.logURL = URL(fileURLWithPath: logOverride).standardizedFileURL
        } else {
            self.logURL = AgentIpcConstants.getAgentLogPath(isSystemService: isSystemService)
        }

        self.settingsStore = settingsStore ?? SettingsStore()
        self.syncClient = syncClient
        self.sessionTracker = sessionTracker
        self.peerBindHost = peerBindHost
        self.peerPortOverride = peerPortOverride
        self.heartbeatIntervalSeconds = max(0.2, heartbeatIntervalSeconds)
        self.manageExternalProcesses = manageExternalProcesses
        self.secretKeyDirectoryOverride = secretKeyDirectoryOverride
        self.onStopRequested = onStopRequested

        if let hostOps {
            self.hostOps = hostOps
        } else {
            let logTarget = self.logURL
            self.hostOps = MacHostSystemOperations(
                isSystemService: isSystemService,
                sessionBridgeSocketOverride: sessionBridgeSocketOverride,
                logger: { msg in
                    Self.appendLog(msg, to: logTarget)
                }
            )
        }
    }

    deinit {
        stopSyncBestEffort()
    }

    // MARK: - Lifecycle

    public func start() async throws {
        let alreadyStarted: Bool = stateLock.withLock {
            if isStarted { return true }
            isStarted = true
            return false
        }
        if alreadyStarted { return }

        try FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        log("AgentRuntime starting (systemService=\(isSystemService), socket=\(ipcSocketPath), config=\(configURL.path)).")

        loadConfigFromDiskOrSettings()

        if manageExternalProcesses {
            await reconcileManagedProcesses(forceRestartEasyTier: false)
        }

        startPeerServer()
        try startIpcServer()

        if manageExternalProcesses {
            let verifyTask = Task<Void, Never>.detached { [weak self] in
                await self?.ensureSunshineCredentialsVerified()
            }
            stateLock.withLock {
                verifyCredsTask = verifyTask
            }
        }

        let hbTask = Task<Void, Never>.detached { [weak self] in
            await self?.runHeartbeatLoop()
        }
        let wdTask = Task<Void, Never>.detached { [weak self] in
            await self?.runSessionWatchdogLoop()
        }
        stateLock.withLock {
            heartbeatTask = hbTask
            sessionWatchdogTask = wdTask
        }
    }

    public func stop() async {
        log("AgentRuntime stopping...")

        let (hbTask, vcTask, wdTask, activePeer, activeIpc) = stateLock.withLock { () -> (Task<Void, Never>?, Task<Void, Never>?, Task<Void, Never>?, AgentPeerServer?, AgentIpcServer?) in
            isStarted = false
            let hb = heartbeatTask
            let vc = verifyCredsTask
            let wd = sessionWatchdogTask
            let peer = peerServer
            let ipc = ipcServer
            heartbeatTask = nil
            verifyCredsTask = nil
            sessionWatchdogTask = nil
            peerServer = nil
            ipcServer = nil
            return (hb, vc, wd, peer, ipc)
        }

        hbTask?.cancel()
        vcTask?.cancel()
        wdTask?.cancel()
        activePeer?.stop()
        activeIpc?.stop()

        await hostOps.cleanupOnStop()

        if manageExternalProcesses {
            _ = EasyTierManager.stopMesh()
            let cfg = currentConfig
            if let sunshineExe = resolveSunshineExe(cfg), SunshineManager.isManagedSunshinePath(sunshineExe) {
                _ = SunshineManager.stopSunshineHost()
            }
        }

        log("AgentRuntime stopped.")
    }

    private func stopSyncBestEffort() {
        stateLock.lock()
        isStarted = false
        heartbeatTask?.cancel()
        verifyCredsTask?.cancel()
        sessionWatchdogTask?.cancel()
        heartbeatTask = nil
        verifyCredsTask = nil
        sessionWatchdogTask = nil
        let activePeer = peerServer
        let activeIpc = ipcServer
        peerServer = nil
        ipcServer = nil
        stateLock.unlock()

        activePeer?.stop()
        activeIpc?.stop()
    }

    // MARK: - IPC Command Handling

    public func executeIpcCommand(_ request: AgentIpcRequest) async -> AgentIpcResponse {
        guard let cmd = AgentIpcCommand(rawValue: request.command) else {
            return AgentIpcResponse(ok: false, error: "未知命令：\(request.command)")
        }

        switch cmd {
        case .getStatus:
            let status = await queryRuntimeStatus()
            return encodeOk(status)

        case .applyConfig:
            guard let json = request.payloadJson,
                  let data = json.data(using: .utf8),
                  let payload = try? decoder.decode(AgentApplyConfigPayload.self, from: data) else {
                return AgentIpcResponse(ok: false, error: "配置载荷 JSON 无效或缺失。")
            }
            do {
                try await applyConfigPayload(payload)
            } catch {
                return AgentIpcResponse(ok: false, error: "应用配置失败：\(error.localizedDescription)")
            }
            let status = await queryRuntimeStatus()
            return encodeOk(status)

        case .startEasyTier:
            var cfg = currentConfig
            guard var et = cfg.easyTier else {
                return AgentIpcResponse(ok: false, error: "尚未同步或填写 EasyTier 组网配置。")
            }
            et.enabled = true
            cfg.easyTier = et
            updateAndSaveConfig(cfg)
            if manageExternalProcesses {
                await reconcileEasyTier(forceRestart: true)
            }
            let status = await queryRuntimeStatus()
            return encodeOk(status)

        case .stopEasyTier:
            var cfg = currentConfig
            if var et = cfg.easyTier {
                et.enabled = false
                cfg.easyTier = et
                updateAndSaveConfig(cfg)
            }
            if manageExternalProcesses {
                _ = EasyTierManager.stopMesh()
            }
            stateLock.withLock {
                lastAppliedEasyTierFingerprint = nil
            }
            let status = await queryRuntimeStatus()
            return encodeOk(status)

        case .startSunshine:
            var cfg = currentConfig
            cfg.hostModeEnabled = true
            updateAndSaveConfig(cfg)
            stateLock.withLock {
                sunshineConsecutiveRestarts = 0
                lastSunshineStartDate = .distantPast
                sunshineCredsVerified = false
            }

            if manageExternalProcesses {
                _ = provisionSunshineAndStart(forceReprovision: false)
                Task<Void, Never>.detached { [weak self] in
                    await self?.ensureSunshineCredentialsVerified()
                }
            }
            let status = await queryRuntimeStatus()
            return encodeOk(status)

        case .stopSunshine:
            var cfg = currentConfig
            cfg.hostModeEnabled = false
            updateAndSaveConfig(cfg)
            if manageExternalProcesses {
                _ = SunshineManager.stopSunshineHost()
            }
            stateLock.withLock {
                sunshineConsecutiveRestarts = 0
                sunshineCredsVerified = false
            }

            let status = await queryRuntimeStatus()
            return encodeOk(status)

        case .submitLocalPin:
            guard let json = request.payloadJson,
                  let data = json.data(using: .utf8),
                  let payload = try? decoder.decode(AgentSubmitLocalPinPayload.self, from: data) else {
                return AgentIpcResponse(ok: false, error: "配对请求 JSON 无效或缺失。")
            }
            let (ok, message, _) = await handleRemotePairPin(pin: payload.pin, clientName: payload.clientName, remoteIp: nil)
            return ok
                ? AgentIpcResponse(ok: true, payloadJson: message, error: nil)
                : AgentIpcResponse(ok: false, payloadJson: nil, error: message)

        case .setSecurityPin:
            guard let json = request.payloadJson,
                  let data = json.data(using: .utf8),
                  let payload = try? decoder.decode(AgentSetSecurityPinPayload.self, from: data) else {
                return AgentIpcResponse(ok: false, error: "安全密码配置 JSON 无效或缺失。")
            }

            var cfg = currentConfig
            if !payload.required {
                cfg.securityPinRequired = false
                cfg.securityPinSalt = nil
                cfg.securityPinHash = nil
            } else if let newPin = payload.newPin, !newPin.isEmpty {
                do {
                    let (salt, hash) = try SecurityPinHasher.hashPin(newPin)
                    cfg.securityPinRequired = true
                    cfg.securityPinSalt = salt
                    cfg.securityPinHash = hash
                } catch {
                    return AgentIpcResponse(ok: false, error: error.localizedDescription)
                }
            } else if let existingHash = cfg.securityPinHash, !existingHash.isEmpty {
                cfg.securityPinRequired = true
            } else {
                return AgentIpcResponse(ok: false, error: "首次开启独立安全密码时必须设置安全密码。")
            }

            updateAndSaveConfig(cfg)
            Task.detached { [weak self] in
                await self?.trySendCheckin()
            }
            let status = await queryRuntimeStatus()
            return encodeOk(status)

        case .getSunshineCreds:
            let cfg = currentConfig
            if let pass = unprotectSecret(cfg.protectedSunshineAdminPassword), !pass.isEmpty {
                let user = (cfg.sunshineAdminUser?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? cfg.sunshineAdminUser!
                    : SunshineManager.defaultAdminUser
                return encodeOk(AgentSunshineCredsDto(username: user, password: pass))
            }

            guard manageExternalProcesses else {
                return AgentIpcResponse(ok: false, error: "Sunshine 托管凭据尚未初始化。")
            }

            let prov = provisionSunshineAndStart(forceReprovision: true)
            guard prov.ok else {
                return AgentIpcResponse(ok: false, error: prov.error ?? "Sunshine 托管凭据初始化失败。")
            }
            return encodeOk(AgentSunshineCredsDto(username: prov.username, password: prov.password))

        case .setControllingState:
            guard let json = request.payloadJson,
                  let data = json.data(using: .utf8),
                  let payload = try? decoder.decode(AgentSetControllingStatePayload.self, from: data) else {
                return AgentIpcResponse(ok: false, error: "状态载荷 JSON 无效或缺失。")
            }
            sessionTracker.setControllingOther(
                payload.isControlling,
                ownerPid: payload.ownerPid,
                leaseTtlSeconds: payload.leaseTtlSeconds,
                sessionId: payload.sessionId
            )
            return AgentIpcResponse(ok: true)

        case .resetSessionLocks:
            let hadIncoming = sessionTracker.forceResetAll()
            log("Received reset_session_locks command via IPC (hadIncoming=\(hadIncoming)).")
            await runHostSessionEndedCleanup(reason: "reset_session_locks")
            return AgentIpcResponse(ok: true)

        case .stopSelf:
            log("Received graceful stop_self command via IPC.")
            let callback = onStopRequested
            Task.detached { [weak self] in
                try? await Task.sleep(nanoseconds: 80_000_000)
                if let callback {
                    callback()
                } else {
                    await self?.stop()
                }
            }
            return AgentIpcResponse(ok: true)
        }
    }

    // MARK: - Status & Checkin

    public func queryRuntimeStatus() async -> AgentRuntimeStatus {
        let cfg = currentConfig
        let coreExe = resolveEasyTierExe(cfg)
        let sunshineExe = resolveSunshineExe(cfg)

        let etStatus: EasyTierStatus
        let sunshineInstalled: Bool
        let sunshineRunning: Bool

        if manageExternalProcesses {
            let etCfg = unprotectEasyTierConfig(cfg.easyTier) ?? EasyTierConfig()
            etStatus = await EasyTierManager.queryStatus(coreExecutable: coreExe, config: etCfg)
            sunshineInstalled = sunshineExe != nil
            sunshineRunning = SunshineManager.isSunshineRunning()
        } else {
            etStatus = EasyTierStatus(
                installed: coreExe != nil,
                running: false,
                coreExecutablePath: coreExe,
                virtualIpv4: cfg.easyTier?.virtualIpv4,
                networkName: cfg.easyTier?.networkName,
                peerUrl: cfg.easyTier?.peerUrl,
                peers: [],
                detailMessage: "测试模式（未拉起外部引擎进程）"
            )
            sunshineInstalled = sunshineExe != nil
            sunshineRunning = false
        }

        let sunshineManagedReady = sunshineInstalled
            && sunshineRunning
            && !(cfg.protectedSunshineAdminPassword?.isEmpty ?? true)

        let (boundPort, checkinUtc, err) = stateLock.withLock {
            (peerServer?.boundPort ?? 0, lastCheckinUtc, lastError)
        }

        return AgentRuntimeStatus(
            serviceRunning: true,
            isSystemService: isSystemService,
            easyTierRunning: etStatus.running,
            easyTierVirtualIpv4: etStatus.virtualIpv4,
            easyTierPeers: etStatus.peers,
            easyTierDetail: etStatus.detailMessage,
            sunshineRunning: sunshineRunning,
            sunshineManagedReady: sunshineManagedReady,
            agentPort: boundPort > 0 ? boundPort : (cfg.agentPort > 0 ? cfg.agentPort : AgentIpcConstants.defaultAgentPort),
            hostModeEnabled: cfg.hostModeEnabled,
            securityPinRequired: cfg.securityPinRequired,
            lastCheckinUtc: checkinUtc,
            lastError: err
        )
    }

    @discardableResult
    public func trySendCheckin() async -> Bool {
        let cfg = currentConfig
        guard let serverUrl = cfg.syncServerUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !serverUrl.isEmpty,
              let deviceKey = cfg.deviceKey?.trimmingCharacters(in: .whitespacesAndNewlines), !deviceKey.isEmpty,
              let token = unprotectSecret(cfg.protectedSyncSessionToken), !token.isEmpty else {
            return false
        }

        let net = HostNetworkInfoProvider.getLocalNetworkInfo()
        let gpus = hostOps.detectGpuEncoders()
        let sunshineExe = resolveSunshineExe(cfg)
        let sunshineReady = manageExternalProcesses
            ? (sunshineExe != nil && SunshineManager.isSunshineRunning())
            : false

        let deviceName: String
        if let custom = cfg.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            deviceName = custom
        } else {
            deviceName = net.hostName
        }

        let requestBody = SyncCheckinRequest(
            deviceKey: deviceKey,
            name: deviceName,
            hostname: net.hostName,
            lanIpv4: net.ipv4Addresses.first,
            lanIpv6: net.ipv6Addresses.first,
            sunshineReady: sunshineReady,
            sunshinePort: SunshineManager.defaultStreamPort,
            agentPort: cfg.agentPort > 0 ? cfg.agentPort : AgentIpcConstants.defaultAgentPort,
            securityPinRequired: cfg.securityPinRequired,
            gpuEncoder: gpus.first?.encoderName,
            osVersion: AgentIpcConstants.getOsVersionDisplay(),
            controllable: true,
            deviceRole: "host"
        )

        do {
            let result = try await syncClient.checkinDevice(
                serverUrl: serverUrl,
                sessionToken: token,
                requestBody: requestBody,
                expectedThumbprint: cfg.syncServerCertThumbprint,
                allowTrustOnFirstUse: false
            )

            stateLock.withLock {
                lastCheckinUtc = result.serverTimeUtc
                lastError = nil
            }

            let assignedIp = result.device.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines)
            if !assignedIp.isEmpty {
                var latest = currentConfig
                if var et = latest.easyTier, Self.stripCidr(et.virtualIpv4) != assignedIp {
                    et.enabled = true
                    et.autoAssignIpv4 = false
                    et.virtualIpv4 = "\(assignedIp)/24"
                    latest.easyTier = et
                    updateAndSaveConfig(latest)
                    if manageExternalProcesses {
                        await reconcileEasyTier(forceRestart: true)
                    }
                }
            }
            return true
        } catch {
            stateLock.withLock {
                lastError = "同步心跳失败：\(error.localizedDescription)"
            }
            log("Sync checkin failed: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: - Private Server Setup

    private func startPeerServer() {
        let server = AgentPeerServer(
            getState: { [weak self] in
                guard let self else {
                    return AgentPeerServerState(
                        deviceKey: ProcessInfo.processInfo.hostName,
                        hostname: ProcessInfo.processInfo.hostName,
                        sunshineReady: false,
                        agentAuthKey: nil
                    )
                }
                return self.buildPeerServerState()
            },
            submitPinCallback: { [weak self] pin, clientName, remoteIp in
                guard let self else {
                    return (false, "代理服务正在关闭。", "UNAVAILABLE")
                }
                return await self.handleRemotePairPin(pin: pin, clientName: clientName, remoteIp: remoteIp)
            },
            featureHandlers: hostOps.createPeerFeatureHandlers { [weak self] sid in
                await self?.runHostSessionEndedCleanup(reason: "session_release:\(sid)")
            },
            sessionTracker: sessionTracker
        )

        let cfg = currentConfig
        let targetPort = peerPortOverride ?? (cfg.agentPort > 0 ? cfg.agentPort : AgentIpcConstants.defaultAgentPort)
        do {
            try server.start(bindHost: peerBindHost, port: targetPort)
            stateLock.lock()
            peerServer = server
            stateLock.unlock()
            log("AgentPeerServer listening on \(peerBindHost):\(server.boundPort).")
        } catch {
            stateLock.lock()
            lastError = "节点控制端口启动失败：\(error.localizedDescription)"
            stateLock.unlock()
            log("Failed to start AgentPeerServer: \(error.localizedDescription)")
        }
    }

    private func startIpcServer() throws {
        let server = AgentIpcServer(socketPath: ipcSocketPath) { [weak self] req in
            guard let self else {
                return AgentIpcResponse(ok: false, error: "后台守护服务正在关闭。")
            }
            return await self.executeIpcCommand(req)
        }
        let perms: mode_t = isSystemService ? 0o666 : 0o600
        try server.start(socketPermissions: perms)
        stateLock.lock()
        ipcServer = server
        stateLock.unlock()
    }

    private func buildPeerServerState() -> AgentPeerServerState {
        let cfg = currentConfig
        let sunshineExe = resolveSunshineExe(cfg)
        let sunshineReady = manageExternalProcesses
            ? (sunshineExe != nil && SunshineManager.isSunshineRunning())
            : cfg.hostModeEnabled

        if manageExternalProcesses && cfg.hostModeEnabled && sunshineExe != nil && !sunshineReady {
            Task.detached { [weak self] in
                _ = self?.provisionSunshineAndStart(forceReprovision: false)
            }
        }

        let authKey = unprotectSecret(cfg.protectedAgentAuthKey)
        let hostName = (cfg.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? cfg.deviceName!
            : ProcessInfo.processInfo.hostName

        return AgentPeerServerState(
            deviceKey: cfg.deviceKey ?? ProcessInfo.processInfo.hostName,
            hostname: hostName,
            sunshineReady: sunshineReady,
            sunshinePort: SunshineManager.defaultStreamPort,
            agentAuthKey: (authKey?.isEmpty == false) ? authKey : nil,
            securityPinRequired: cfg.securityPinRequired,
            securityPinSalt: cfg.securityPinSalt,
            securityPinHash: cfg.securityPinHash,
            agentVersion: AgentIpcConstants.agentVersion
        )
    }

    private func handleRemotePairPin(
        pin: String,
        clientName: String,
        remoteIp: String?
    ) async -> (success: Bool, message: String, errorCode: String?) {
        let cfg = currentConfig
        guard cfg.hostModeEnabled else {
            return (false, "目标 Mac 未开启「允许本机被控」。", "HOST_MODE_DISABLED")
        }

        let creds = resolveOrProvisionSunshineCredentials()
        guard let creds else {
            return (false, "Sunshine 托管凭据尚未就绪或未安装 Sunshine。", "SUNSHINE_UNAVAILABLE")
        }

        var result = await SunshineManager.submitPairingPinDetailed(
            pin: pin,
            clientName: clientName,
            username: creds.username,
            password: creds.password,
            remoteClientIp: remoteIp
        )

        if result.success {
            stateLock.withLock {
                sunshineCredsVerified = true
            }
            return (true, result.message, nil)
        }

        // Self-heal unauthorized credentials or stopped Sunshine
        if manageExternalProcesses && (result.isUnauthorized || result.isUnreachable) {
            let forceReprovision = result.isUnauthorized
            let healed = provisionSunshineAndStart(forceReprovision: forceReprovision)
            if healed.ok {
                if forceReprovision {
                    stateLock.withLock {
                        sunshineCredsVerified = true
                    }
                    return (
                        false,
                        "已自动重建 Sunshine 凭据并重启服务，请重新发起配对。",
                        AgentIpcConstants.errorSunshineReprovisionedRetry
                    )
                }

                // Sunshine was woken up; retry submitting PIN once
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                result = await SunshineManager.submitPairingPinDetailed(
                    pin: pin,
                    clientName: clientName,
                    username: healed.username,
                    password: healed.password,
                    remoteClientIp: remoteIp
                )
                if result.success {
                    return (true, result.message, nil)
                }
            }
        }

        return (false, result.message, "SUNSHINE_PAIR_FAILED")
    }

    // MARK: - Config Apply & Persistence

    private func applyConfigPayload(_ payload: AgentApplyConfigPayload) async throws {
        let protectedAuthKey: String?
        if let rawAuth = payload.agentAuthKey, !rawAuth.isEmpty {
            protectedAuthKey = try protectSecret(rawAuth)
        } else {
            protectedAuthKey = nil
        }

        let protectedToken: String?
        if let rawToken = payload.syncSessionToken, !rawToken.isEmpty {
            protectedToken = try protectSecret(rawToken)
        } else {
            protectedToken = nil
        }

        var storedEasyTier = payload.easyTier
        if var et = storedEasyTier, !et.networkSecret.isEmpty {
            let plain = unprotectSecret(et.networkSecret) ?? et.networkSecret
            et.networkSecret = try protectSecret(plain)
            storedEasyTier = et
        }

        let previous = currentConfig
        let updated = AgentConfigDocument(
            easyTierExecutablePath: payload.easyTierExecutablePath ?? previous.easyTierExecutablePath,
            sunshineExecutablePath: payload.sunshineExecutablePath ?? previous.sunshineExecutablePath,
            easyTier: storedEasyTier,
            hostModeEnabled: payload.hostModeEnabled,
            deviceKey: payload.deviceKey ?? previous.deviceKey,
            deviceName: payload.deviceName ?? previous.deviceName,
            accountId: payload.accountId,
            protectedAgentAuthKey: protectedAuthKey,
            agentPort: payload.agentPort > 0 ? payload.agentPort : AgentIpcConstants.defaultAgentPort,
            securityPinRequired: payload.securityPinRequired,
            securityPinSalt: payload.securityPinSalt ?? previous.securityPinSalt,
            securityPinHash: payload.securityPinHash ?? previous.securityPinHash,
            sunshineAdminUser: previous.sunshineAdminUser,
            protectedSunshineAdminPassword: previous.protectedSunshineAdminPassword,
            syncServerUrl: payload.syncServerUrl,
            syncServerCertThumbprint: payload.syncServerCertThumbprint,
            protectedSyncSessionToken: protectedToken
        )

        if previous.sunshineExecutablePath != updated.sunshineExecutablePath ||
            (!previous.hostModeEnabled && updated.hostModeEnabled) {
            stateLock.withLock {
                sunshineCredsVerified = false
            }
        }

        updateAndSaveConfig(updated)

        if manageExternalProcesses {
            await reconcileManagedProcesses(forceRestartEasyTier: false)
        }
    }

    private func updateAndSaveConfig(_ updated: AgentConfigDocument) {
        stateLock.lock()
        config = updated
        stateLock.unlock()
        saveConfigToDisk(updated)
    }

    private func loadConfigFromDiskOrSettings() {
        let fm = FileManager.default
        if fm.fileExists(atPath: configURL.path),
           let data = try? Data(contentsOf: configURL),
           let loaded = try? decoder.decode(AgentConfigDocument.self, from: data) {
            stateLock.lock()
            config = loaded
            stateLock.unlock()
            return
        }

        // Bootstrap from user SettingsStore if agent-config.json does not exist yet.
        if let appSettings = try? settingsStore.load() {
            let acc = appSettings.account
            let plainAuthKey = acc?.meshConfig.flatMap { unprotectSecret($0.agentAuthKey) }
            let plainToken = unprotectSecret(acc?.protectedSessionToken)
            let protectedAuthKey = plainAuthKey.flatMap { try? protectSecret($0) }
            let protectedToken = plainToken.flatMap { try? protectSecret($0) }

            var etCopy = appSettings.easyTier
            if var et = etCopy, !et.networkSecret.isEmpty {
                let plainSec = unprotectSecret(et.networkSecret) ?? et.networkSecret
                if let enc = try? protectSecret(plainSec) {
                    et.networkSecret = enc
                    etCopy = et
                }
            }

            let bootstrapped = AgentConfigDocument(
                easyTierExecutablePath: appSettings.easyTierPath,
                sunshineExecutablePath: appSettings.sunshinePath,
                easyTier: etCopy,
                hostModeEnabled: appSettings.hostModeEnabled,
                deviceKey: appSettings.localDeviceKey,
                deviceName: appSettings.localDeviceName,
                accountId: acc?.userId.isEmpty == false ? acc?.userId : nil,
                protectedAgentAuthKey: protectedAuthKey,
                agentPort: AgentIpcConstants.defaultAgentPort,
                securityPinRequired: appSettings.securityPinRequired,
                securityPinSalt: appSettings.securityPinSalt,
                securityPinHash: appSettings.securityPinHash,
                syncServerUrl: acc?.serverUrl.isEmpty == false ? acc?.serverUrl : nil,
                syncServerCertThumbprint: acc?.serverCertThumbprint,
                protectedSyncSessionToken: protectedToken
            )
            stateLock.lock()
            config = bootstrapped
            stateLock.unlock()
        }
    }

    private func saveConfigToDisk(_ doc: AgentConfigDocument) {
        let fm = FileManager.default
        let dir = configURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let prettyEncoder = JSONEncoder()
            prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try prettyEncoder.encode(doc)

            let tempURL = dir.appendingPathComponent(".\(configURL.lastPathComponent).\(UUID().uuidString).tmp")
            defer { try? fm.removeItem(at: tempURL) }

            let created = fm.createFile(atPath: tempURL.path, contents: data, attributes: [.posixPermissions: 0o600])
            guard created else {
                try data.write(to: tempURL, options: .atomic)
                _ = chmod(tempURL.path, 0o600)
                try replaceOrMove(from: tempURL, to: configURL)
                _ = chmod(configURL.path, 0o600)
                return
            }
            try replaceOrMove(from: tempURL, to: configURL)
            _ = chmod(configURL.path, 0o600)
        } catch {
            log("Failed to save agent-config.json: \(error.localizedDescription)")
        }
    }

    private func replaceOrMove(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) {
            _ = try fm.replaceItemAt(dst, withItemAt: src)
        } else {
            try fm.moveItem(at: src, to: dst)
        }
    }

    // MARK: - Process Reconciliation & Heartbeat Loop

    private func runHeartbeatLoop() async {
        while !Task.isCancelled {
            _ = await trySendCheckin()
            if manageExternalProcesses {
                await reconcileManagedProcesses(forceRestartEasyTier: false)
                let shouldVerify = stateLock.withLock {
                    config.hostModeEnabled && !sunshineCredsVerified
                }
                if shouldVerify {
                    await ensureSunshineCredentialsVerified()
                }
            }

            let nanos = UInt64(heartbeatIntervalSeconds * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanos)
            } catch {
                break
            }
        }
    }

    private func runSessionWatchdogLoop() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                break
            }
            if Task.isCancelled { break }
            if let expiredSid = sessionTracker.pruneExpiredIncoming() {
                log("Incoming remote session '\(expiredSid)' lease expired; running automatic host cleanup.")
                await runHostSessionEndedCleanup(reason: "lease_expired:\(expiredSid)")
            }
        }
    }

    private func runHostSessionEndedCleanup(reason: String) async {
        await sessionCleanupCoordinator.run { [weak self] in
            guard let self else { return }
            _ = await self.hostOps.setPrivacyScreen(enabled: false)
            let dispRes = await self.hostOps.restoreDisplayMode()
            if !dispRes.ok {
                self.log("Session cleanup (\(reason)) display restore warning: \(dispRes.message ?? dispRes.error ?? "unknown")")
            }
            if self.manageExternalProcesses && SunshineManager.isSunshineRunning() {
                let cfg = self.currentConfig
                if let pass = self.unprotectSecret(cfg.protectedSunshineAdminPassword), !pass.isEmpty {
                    let user = (cfg.sunshineAdminUser?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                        ? cfg.sunshineAdminUser!
                        : SunshineManager.defaultAdminUser
                    _ = await SunshineManager.closeActiveApp(username: user, password: pass)
                }
            }
        }
    }

    private func reconcileManagedProcesses(forceRestartEasyTier: Bool) async {
        await reconcileEasyTier(forceRestart: forceRestartEasyTier)
        if currentConfig.hostModeEnabled {
            _ = provisionSunshineAndStart(forceReprovision: false)
        }
    }

    private func reconcileEasyTier(forceRestart: Bool) async {
        let cfg = currentConfig
        guard let etCfg = unprotectEasyTierConfig(cfg.easyTier), etCfg.enabled,
              let coreExe = resolveEasyTierExe(cfg) else {
            return
        }

        do {
            let validated = try EasyTierConfig.validate(etCfg)
            let fingerprint = "\(coreExe)|\(validated.networkName)|\(validated.networkSecret)|\(validated.peerUrl)|\(validated.fallbackPeerUrl ?? "")|\(validated.autoAssignIpv4)|\(validated.virtualIpv4 ?? "")"

            let prevFingerprint = stateLock.withLock { lastAppliedEasyTierFingerprint }

            if forceRestart || (prevFingerprint != fingerprint && EasyTierManager.isMeshRunning()) {
                _ = EasyTierManager.stopMesh()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }

            if !EasyTierManager.isMeshRunning() {
                _ = try EasyTierManager.startMesh(coreExecutable: coreExe, config: validated)
                log("Started EasyTier mesh (\(validated.networkName), staticIp=\(validated.virtualIpv4 ?? "dhcp")).")
            }

            stateLock.withLock {
                lastAppliedEasyTierFingerprint = fingerprint
            }
        } catch {
            stateLock.withLock {
                lastError = "EasyTier 启动异常：\(error.localizedDescription)"
            }
            log("EasyTier reconcile failed: \(error.localizedDescription)")
        }
    }

    private func provisionSunshineAndStart(forceReprovision: Bool) -> (ok: Bool, username: String, password: String, error: String?) {
        var cfg = currentConfig
        var adminUser = (cfg.sunshineAdminUser?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? cfg.sunshineAdminUser!
            : SunshineManager.defaultAdminUser

        guard let sunshineExe = resolveSunshineExe(cfg) else {
            return (false, adminUser, "", "未检测到 Sunshine 可执行程序。")
        }

        do {
            let configPath = try SunshineManager.resolveConfigURL(sunshineExecutable: sunshineExe)
            try SunshineManager.ensureSafeLocalConfig(
                at: configPath,
                isManagedInstall: SunshineManager.isManagedSunshinePath(sunshineExe)
            )

            let existingPass = unprotectSecret(cfg.protectedSunshineAdminPassword)
            let hasCreds = !(cfg.sunshineAdminUser?.isEmpty ?? true) && !(existingPass?.isEmpty ?? true)
            var effectivePass = existingPass ?? ""

            if forceReprovision || !hasCreds {
                let generated = SunshineManager.generateRandomPassword()
                let prov = SunshineManager.provisionCredentials(
                    sunshineExecutable: sunshineExe,
                    username: SunshineManager.defaultAdminUser,
                    password: generated
                )
                guard prov.ok else {
                    stateLock.lock()
                    lastError = prov.message
                    stateLock.unlock()
                    return (false, SunshineManager.defaultAdminUser, "", prov.message)
                }

                adminUser = SunshineManager.defaultAdminUser
                effectivePass = generated
                cfg.sunshineAdminUser = adminUser
                cfg.protectedSunshineAdminPassword = try protectSecret(generated)
                updateAndSaveConfig(cfg)
            }

            if SunshineManager.isSunshineRunning() {
                stateLock.lock()
                if Date().timeIntervalSince(lastSunshineStartDate) >= 60 {
                    sunshineConsecutiveRestarts = 0
                }
                stateLock.unlock()
                return (true, adminUser, effectivePass, nil)
            }

            stateLock.lock()
            if forceReprovision {
                sunshineConsecutiveRestarts = 0
                lastSunshineStartDate = .distantPast
            }
            let backoff = min(300.0, 30.0 * Double(1 << min(sunshineConsecutiveRestarts, 3)))
            let inCooldown = sunshineConsecutiveRestarts > 0 && Date().timeIntervalSince(lastSunshineStartDate) < backoff
            if !inCooldown {
                lastSunshineStartDate = Date()
                sunshineConsecutiveRestarts += 1
            }
            stateLock.unlock()

            if inCooldown {
                return (false, adminUser, effectivePass, "Sunshine 正在重启退避冷却中，请稍后重试。")
            }

            _ = try SunshineManager.startSunshineHost(sunshineExecutable: sunshineExe)
            log("Started Sunshine host process (\(sunshineExe)).")
            return (true, adminUser, effectivePass, nil)
        } catch {
            let msg = "Sunshine 自动托管失败：\(error.localizedDescription)"
            stateLock.lock()
            lastError = msg
            stateLock.unlock()
            return (false, adminUser, "", msg)
        }
    }

    private func ensureSunshineCredentialsVerified() async {
        let cfg = currentConfig
        let alreadyVerified = stateLock.withLock { sunshineCredsVerified }
        guard cfg.hostModeEnabled, !alreadyVerified, resolveSunshineExe(cfg) != nil else { return }

        guard let creds = resolveOrProvisionSunshineCredentials() else { return }
        let probe = await SunshineManager.verifyLocalCredentials(username: creds.username, password: creds.password)
        guard probe.reachable else { return }

        if probe.authorized {
            stateLock.withLock {
                sunshineCredsVerified = true
            }
            log("Verified Sunshine local Web API credentials.")
            return
        }

        log("Detected stale Sunshine Web API credentials; reprovisioning...")
        let healed = provisionSunshineAndStart(forceReprovision: true)
        guard healed.ok else { return }

        let deadline = Date().addingTimeInterval(12.0)
        while Date() < deadline && !Task.isCancelled {
            let retry = await SunshineManager.verifyLocalCredentials(username: healed.username, password: healed.password)
            if retry.reachable && retry.authorized {
                stateLock.withLock {
                    sunshineCredsVerified = true
                }
                log("Re-provisioned and verified Sunshine local Web API credentials.")
                return
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
    }

    private func resolveOrProvisionSunshineCredentials() -> (username: String, password: String)? {
        let cfg = currentConfig
        if let pass = unprotectSecret(cfg.protectedSunshineAdminPassword), !pass.isEmpty {
            let user = (cfg.sunshineAdminUser?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? cfg.sunshineAdminUser!
                : SunshineManager.defaultAdminUser
            return (user, pass)
        }
        guard manageExternalProcesses else { return nil }
        let prov = provisionSunshineAndStart(forceReprovision: true)
        return prov.ok ? (prov.username, prov.password) : nil
    }

    // MARK: - Helpers

    private func protectSecret(_ plaintext: String) throws -> String {
        if let overrideDir = secretKeyDirectoryOverride {
            return try SecretProtector.protect(
                plaintext,
                scope: .localMachine,
                keyDirectoryOverride: overrideDir,
                preferKeychain: false
            )
        }
        return try SecretProtector.protectLocalMachine(plaintext)
    }

    private func unprotectSecret(_ protectedValue: String?) -> String? {
        SecretProtector.tryUnprotect(protectedValue, keyDirectoryOverride: secretKeyDirectoryOverride)
    }

    private func unprotectEasyTierConfig(_ et: EasyTierConfig?) -> EasyTierConfig? {
        guard var copy = et else { return nil }
        if let plain = unprotectSecret(copy.networkSecret), !plain.isEmpty {
            copy.networkSecret = plain
        }
        return copy
    }

    private func resolveEasyTierExe(_ cfg: AgentConfigDocument) -> String? {
        EasyTierManager.findCoreExecutable(selectedPath: cfg.easyTierExecutablePath, managedPath: nil)
    }

    private func resolveSunshineExe(_ cfg: AgentConfigDocument) -> String? {
        SunshineManager.findSunshineExecutable(selectedPath: cfg.sunshineExecutablePath, managedPath: nil)
    }

    private static func stripCidr(_ ip: String?) -> String {
        guard let ip else { return "" }
        if let slash = ip.firstIndex(of: "/") {
            return String(ip[..<slash]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ip.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func encodeOk<T: Encodable>(_ value: T) -> AgentIpcResponse {
        guard let data = try? encoder.encode(value),
              let json = String(data: data, encoding: .utf8) else {
            return AgentIpcResponse(ok: false, error: "序列化 IPC 响应失败。")
        }
        return AgentIpcResponse(ok: true, payloadJson: json, error: nil)
    }

    private func log(_ message: String) {
        Self.appendLog(message, to: logURL)
    }

    private static func appendLog(_ message: String, to logURL: URL) {
        let formatter = ISO8601DateFormatter()
        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        let fm = FileManager.default
        let dir = logURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: logURL.path) {
            fm.createFile(atPath: logURL.path, contents: data)
            return
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }
}

// MARK: - Daemon Signal Runner Helper

public enum AgentDaemonSignalRunner {
    public static func runDaemonUntilStopped(isSystemService: Bool) async -> Int32 {
        let stopLatch = AsyncStopLatch()
        let runtime = AgentRuntime(
            isSystemService: isSystemService,
            onStopRequested: { stopLatch.signal() }
        )

        let sources = installSignalSources { stopLatch.signal() }
        defer { sources.forEach { $0.cancel() } }

        do {
            try await runtime.start()
        } catch {
            fputs("启动 RemoteDesk 后台守护服务失败：\(error.localizedDescription)\n", stderr)
            return 1
        }

        await stopLatch.wait()
        await runtime.stop()
        return 0
    }

    public static func runSessionBridgeUntilStopped() async -> Int32 {
        let stopLatch = AsyncStopLatch()
        let bridge = MacSessionBridgeServer(logger: { msg in
            fputs("\(msg)\n", stderr)
        })

        let sources = installSignalSources { stopLatch.signal() }
        defer { sources.forEach { $0.cancel() } }

        do {
            try bridge.start()
        } catch {
            fputs("启动 RemoteDesk Aqua 会话桥接失败：\(error.localizedDescription)\n", stderr)
            return 1
        }

        await stopLatch.wait()
        await bridge.stop()
        return 0
    }

    private static func installSignalSources(onSignal: @escaping @Sendable () -> Void) -> [DispatchSourceSignal] {
        var sources: [DispatchSourceSignal] = []
        let queue = DispatchQueue(label: "com.remotedesk.agent.signals")
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler {
                onSignal()
            }
            source.resume()
            sources.append(source)
        }
        return sources
    }
}

private actor SessionCleanupCoordinator {
    func run(_ work: @Sendable () async -> Void) async {
        await work()
    }
}

private final class AsyncStopLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func signal() {
        lock.lock()
        if signaled {
            lock.unlock()
            return
        }
        signaled = true
        let pending = continuations
        continuations.removeAll()
        lock.unlock()

        for cont in pending {
            cont.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let alreadySignaled = lock.withLock { () -> Bool in
                if signaled {
                    return true
                }
                continuations.append(cont)
                return false
            }
            if alreadySignaled {
                cont.resume()
            }
        }
    }
}
