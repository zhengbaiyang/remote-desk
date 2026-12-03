import Foundation
import Darwin
import RemoteDeskCore

// MARK: - CLI Command AST & Parser

public enum AgentCliHostAction: String, Equatable, Sendable {
    case start
    case stop
    case status
}

public enum AgentCliSecurityPinAction: Equatable, Sendable {
    case status
    case set(pin: String?)
    case clear
}

public enum AgentCliEnginesAction: Equatable, Sendable {
    case status
    case install(kind: EngineKind, mirrorPrefix: String?)
    case importLocal(kind: EngineKind, path: String)
    case uninstall(kind: EngineKind)
}

public enum AgentCliServiceAction: Equatable, Sendable {
    case status
    case install(executablePath: String?)
    case uninstall(purge: Bool)
    case start
    case stop
}

public enum AgentCliPermissionPane: String, Equatable, Sendable {
    case screenRecording = "screen-recording"
    case accessibility = "accessibility"
    case localNetwork = "local-network"
}

public enum AgentCliCommand: Equatable, Sendable {
    case help
    case version
    case daemon
    case systemService
    case sessionBridge
    case status(json: Bool)
    case login(server: String?, username: String?, password: String?, autoTrust: Bool)
    case register(server: String?, username: String?, password: String?, inviteCode: String?, autoTrust: Bool)
    case logout
    case sync
    case host(AgentCliHostAction)
    case pair(pin: String?, clientName: String?)
    case securityPin(AgentCliSecurityPinAction)
    case engines(AgentCliEnginesAction)
    case permissions(json: Bool, openPane: AgentCliPermissionPane?)
    case service(AgentCliServiceAction)
}

public struct AgentCliParseError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public let showHelp: Bool

    public var errorDescription: String? { message }

    public init(_ message: String, showHelp: Bool = false) {
        self.message = message
        self.showHelp = showHelp
    }
}

public enum AgentCliParser {
    /// Parses CLI arguments (excluding `argv[0]`).
    public static func parse(_ args: [String]) -> Result<AgentCliCommand, AgentCliParseError> {
        guard let firstRaw = args.first else {
            return .success(.help)
        }
        let cmd = firstRaw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rest = Array(args.dropFirst())

        switch cmd {
        case "--help", "-h", "help":
            return .success(.help)

        case "--version", "-v", "version":
            return .success(.version)

        case "--daemon":
            return .success(.daemon)

        case "--system-service":
            return .success(.systemService)

        case "--session-bridge":
            return .success(.sessionBridge)

        case "--install-service":
            let opts = parseOptions(rest)
            return .success(.service(.install(executablePath: opts["executable"])))

        case "--uninstall-service":
            let purge = rest.contains {
                let lower = $0.lowercased()
                return lower == "--purge" || lower == "--cleanup-uninstall"
            }
            return .success(.service(.uninstall(purge: purge)))

        case "status":
            let json = rest.contains { $0 == "--json" || $0 == "-j" }
            return .success(.status(json: json))

        case "login":
            let opts = parseOptions(rest)
            return .success(.login(
                server: opts["server"] ?? opts["url"],
                username: opts["user"] ?? opts["username"],
                password: opts["password"],
                autoTrust: opts["trust"] != nil
            ))

        case "register":
            let opts = parseOptions(rest)
            return .success(.register(
                server: opts["server"] ?? opts["url"],
                username: opts["user"] ?? opts["username"],
                password: opts["password"],
                inviteCode: opts["invite"] ?? opts["invite-code"],
                autoTrust: opts["trust"] != nil
            ))

        case "logout":
            return .success(.logout)

        case "sync":
            return .success(.sync)

        case "host":
            return parseHost(rest)

        case "pair":
            let opts = parseOptions(rest)
            let positional = firstPositional(in: rest)
            return .success(.pair(
                pin: opts["pin"] ?? positional,
                clientName: opts["name"]
            ))

        case "security-pin":
            return parseSecurityPin(rest)

        case "engines":
            return parseEngines(rest)

        case "permissions":
            let opts = parseOptions(rest)
            let json = opts["json"] != nil || rest.contains("-j")
            var openPane: AgentCliPermissionPane? = nil
            if let rawOpen = opts["open"]?.lowercased() {
                switch rawOpen {
                case "screen-recording", "screen", "screencapture":
                    openPane = .screenRecording
                case "accessibility", "ax":
                    openPane = .accessibility
                case "local-network", "network":
                    openPane = .localNetwork
                default:
                    return .failure(AgentCliParseError("未知权限面板：\(rawOpen)（可选：screen-recording | accessibility | local-network）"))
                }
            }
            return .success(.permissions(json: json, openPane: openPane))

        case "service":
            return parseService(rest)

        default:
            return .failure(AgentCliParseError("未知命令或参数：\(firstRaw)", showHelp: true))
        }
    }

    private static func parseHost(_ args: [String]) -> Result<AgentCliCommand, AgentCliParseError> {
        let sub = args.first?.lowercased() ?? "status"
        switch sub {
        case "start", "on":
            return .success(.host(.start))
        case "stop", "off":
            return .success(.host(.stop))
        case "status":
            return .success(.host(.status))
        default:
            return .failure(AgentCliParseError("用法：remotedesk-agent host <start|stop|status>"))
        }
    }

    private static func parseSecurityPin(_ args: [String]) -> Result<AgentCliCommand, AgentCliParseError> {
        let sub = args.first?.lowercased() ?? "status"
        switch sub {
        case "status":
            return .success(.securityPin(.status))
        case "set", "on":
            let pinArg = args.count > 1 ? args[1] : nil
            return .success(.securityPin(.set(pin: pinArg)))
        case "clear", "off":
            return .success(.securityPin(.clear))
        default:
            return .failure(AgentCliParseError("用法：remotedesk-agent security-pin <set [pin]|clear|status>"))
        }
    }

    private static func parseEngines(_ args: [String]) -> Result<AgentCliCommand, AgentCliParseError> {
        let sub = args.first?.lowercased() ?? "status"
        switch sub {
        case "status", "list":
            return .success(.engines(.status))

        case "install":
            guard args.count >= 2, let kind = parseEngineKind(args[1]) else {
                return .failure(AgentCliParseError("用法：remotedesk-agent engines install <easytier|sunshine> [--mirror <prefix>]"))
            }
            let opts = parseOptions(Array(args.dropFirst(2)))
            return .success(.engines(.install(kind: kind, mirrorPrefix: opts["mirror"])))

        case "import":
            guard args.count >= 3, let kind = parseEngineKind(args[1]) else {
                return .failure(AgentCliParseError("用法：remotedesk-agent engines import <easytier|sunshine> <local-file-path>"))
            }
            return .success(.engines(.importLocal(kind: kind, path: args[2])))

        case "uninstall":
            guard args.count >= 2, let kind = parseEngineKind(args[1]) else {
                return .failure(AgentCliParseError("用法：remotedesk-agent engines uninstall <easytier|sunshine>"))
            }
            return .success(.engines(.uninstall(kind: kind)))

        default:
            return .failure(AgentCliParseError("用法：remotedesk-agent engines <status|install|import|uninstall> ..."))
        }
    }

    private static func parseService(_ args: [String]) -> Result<AgentCliCommand, AgentCliParseError> {
        let sub = args.first?.lowercased() ?? "status"
        let tail = Array(args.dropFirst())
        switch sub {
        case "status":
            return .success(.service(.status))
        case "install":
            let opts = parseOptions(tail)
            return .success(.service(.install(executablePath: opts["executable"])))
        case "uninstall":
            let purge = tail.contains {
                let lower = $0.lowercased()
                return lower == "--purge" || lower == "--cleanup-uninstall"
            }
            return .success(.service(.uninstall(purge: purge)))
        case "start":
            return .success(.service(.start))
        case "stop":
            return .success(.service(.stop))
        default:
            return .failure(AgentCliParseError("用法：remotedesk-agent service <install|uninstall [--purge]|start|stop|status>"))
        }
    }

    private static func parseEngineKind(_ raw: String) -> EngineKind? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "easytier": return .easyTier
        case "sunshine": return .sunshine
        default: return nil
        }
    }

    public static func parseOptions(_ args: [String]) -> [String: String] {
        var result: [String: String] = [:]
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") && arg.count > 2 {
                let body = String(arg.dropFirst(2))
                if let eq = body.firstIndex(of: "=") {
                    let key = String(body[..<eq]).lowercased()
                    let val = String(body[body.index(after: eq)...])
                    result[key] = val
                } else if i + 1 < args.count && !args[i + 1].hasPrefix("--") {
                    result[body.lowercased()] = args[i + 1]
                    i += 1
                } else {
                    result[body.lowercased()] = "true"
                }
            }
            i += 1
        }
        return result
    }

    private static func firstPositional(in args: [String]) -> String? {
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") {
                if !arg.contains("=") && i + 1 < args.count && !args[i + 1].hasPrefix("--") {
                    i += 2
                } else {
                    i += 1
                }
                continue
            }
            if arg.hasPrefix("-") {
                i += 1
                continue
            }
            return arg
        }
        return nil
    }
}

// MARK: - Status JSON DTO

public struct AgentCliStatusJson: Codable, Equatable, Sendable {
    public struct AccountSummary: Codable, Equatable, Sendable {
        public var loggedIn: Bool
        public var username: String?
        public var serverUrl: String?
        public var assignedVirtualIpv4: String?
    }

    public struct EngineSummary: Codable, Equatable, Sendable {
        public var state: String
        public var executablePath: String?
        public var version: String?
        public var detail: String?
    }

    public var version: String
    public var osVersion: String
    public var architecture: String
    public var hostName: String
    public var localDeviceName: String?
    public var localDeviceKey: String?
    public var hostModeEnabled: Bool
    public var securityPinRequired: Bool
    public var permissions: MacPermissionReport
    public var launchd: LaunchdServicesStatus
    public var daemon: AgentRuntimeStatus?
    public var account: AccountSummary
    public var easyTierEngine: EngineSummary
    public var sunshineEngine: EngineSummary
    public var localNetwork: LocalNetworkInfo
    public var gpuEncoders: [GpuEncoderInfo]
}

// MARK: - CLI Runner

public final class AgentCliRunner: @unchecked Sendable {
    private let settingsStore: SettingsStore
    private let syncClient: SyncApiClient
    private let ipcClient: any AgentIpcProtocol
    private let launchdManager: LaunchdServiceManager
    private let engineManager: EngineManager
    private let commandRunner: ShellCommandRunning
    private let socketPathOverride: String?
    private let secretKeyDirectoryOverride: URL?
    private let writeOut: @Sendable (String) -> Void
    private let writeErr: @Sendable (String) -> Void
    private let readLineInput: @Sendable () -> String?

    public init(
        settingsStore: SettingsStore = SettingsStore(),
        syncClient: SyncApiClient = SyncApiClient(),
        ipcClient: any AgentIpcProtocol = AgentIpcClient(),
        launchdManager: LaunchdServiceManager = LaunchdServiceManager(),
        engineManager: EngineManager = EngineManager(),
        commandRunner: ShellCommandRunning = ProcessCommandRunner(),
        socketPathOverride: String? = nil,
        secretKeyDirectoryOverride: URL? = nil,
        writeOut: @escaping @Sendable (String) -> Void = { print($0) },
        writeErr: @escaping @Sendable (String) -> Void = { fputs("\($0)\n", stderr) },
        readLineInput: @escaping @Sendable () -> String? = { Swift.readLine() }
    ) {
        self.settingsStore = settingsStore
        self.syncClient = syncClient
        self.ipcClient = ipcClient
        self.launchdManager = launchdManager
        self.engineManager = engineManager
        self.commandRunner = commandRunner
        self.socketPathOverride = socketPathOverride
        self.secretKeyDirectoryOverride = secretKeyDirectoryOverride
        self.writeOut = writeOut
        self.writeErr = writeErr
        self.readLineInput = readLineInput
    }

    public func run(arguments: [String]) async -> Int32 {
        switch AgentCliParser.parse(arguments) {
        case .failure(let err):
            writeErr(err.message)
            if err.showHelp {
                writeOut(Self.helpText)
            }
            return 1

        case .success(let command):
            return await execute(command)
        }
    }

    public func execute(_ command: AgentCliCommand) async -> Int32 {
        switch command {
        case .help:
            writeOut(Self.helpText)
            return 0

        case .version:
            writeOut("remotedesk-agent \(AgentIpcConstants.agentVersion) (\(MacCpuArchitecture.current.rawValue))")
            return 0

        case .daemon:
            return await AgentDaemonSignalRunner.runDaemonUntilStopped(isSystemService: false)

        case .systemService:
            return await AgentDaemonSignalRunner.runDaemonUntilStopped(isSystemService: true)

        case .sessionBridge:
            return await AgentDaemonSignalRunner.runSessionBridgeUntilStopped()

        case .status(let json):
            return await runStatus(asJson: json)

        case .login(let server, let username, let password, let autoTrust):
            return await runAuth(isRegister: false, server: server, username: username, password: password, inviteCode: nil, autoTrust: autoTrust)

        case .register(let server, let username, let password, let inviteCode, let autoTrust):
            return await runAuth(isRegister: true, server: server, username: username, password: password, inviteCode: inviteCode, autoTrust: autoTrust)

        case .logout:
            return await runLogout()

        case .sync:
            return await runSync()

        case .host(let action):
            return await runHost(action)

        case .pair(let pin, let clientName):
            return await runPair(pin: pin, clientName: clientName)

        case .securityPin(let action):
            return await runSecurityPin(action)

        case .engines(let action):
            return await runEngines(action)

        case .permissions(let json, let openPane):
            return runPermissions(asJson: json, openPane: openPane)

        case .service(let action):
            return runService(action)
        }
    }

    // MARK: - Subcommands

    private func runStatus(asJson: Bool) async -> Int32 {
        let settings = (try? settingsStore.load()) ?? AppSettings()
        let daemonStatus = await ipcClient.tryGetStatus(socketPathOverride: socketPathOverride)
        let launchdStatus = launchdManager.getStatus()
        let permReport = MacHostSystemOperations.buildPermissionReport()
        let net = HostNetworkInfoProvider.getLocalNetworkInfo()
        let gpus = MacHostSystemOperations.probeGpuEncoders()
        let etEngine = engineManager.inspect(.easyTier, fallbackSystemPath: settings.easyTierPath ?? EasyTierManager.findCoreExecutable())
        let ssEngine = engineManager.inspect(.sunshine, fallbackSystemPath: settings.sunshinePath ?? SunshineManager.findSunshineExecutable())

        let acc = settings.account
        let loggedIn = !(acc?.username.isEmpty ?? true) && !(acc?.serverUrl.isEmpty ?? true)

        if asJson {
            let payload = AgentCliStatusJson(
                version: AgentIpcConstants.agentVersion,
                osVersion: AgentIpcConstants.getOsVersionDisplay(),
                architecture: MacCpuArchitecture.current.rawValue,
                hostName: net.hostName,
                localDeviceName: settings.localDeviceName,
                localDeviceKey: settings.localDeviceKey,
                hostModeEnabled: daemonStatus?.hostModeEnabled ?? settings.hostModeEnabled,
                securityPinRequired: daemonStatus?.securityPinRequired ?? settings.securityPinRequired,
                permissions: permReport,
                launchd: launchdStatus,
                daemon: daemonStatus,
                account: AgentCliStatusJson.AccountSummary(
                    loggedIn: loggedIn,
                    username: loggedIn ? acc?.username : nil,
                    serverUrl: loggedIn ? acc?.serverUrl : nil,
                    assignedVirtualIpv4: acc?.assignedVirtualIpv4
                ),
                easyTierEngine: AgentCliStatusJson.EngineSummary(
                    state: etEngine.state.rawValue,
                    executablePath: etEngine.executablePath,
                    version: etEngine.installedVersion,
                    detail: etEngine.detailMessage
                ),
                sunshineEngine: AgentCliStatusJson.EngineSummary(
                    state: ssEngine.state.rawValue,
                    executablePath: ssEngine.executablePath,
                    version: ssEngine.installedVersion,
                    detail: ssEngine.detailMessage
                ),
                localNetwork: net,
                gpuEncoders: gpus
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(payload), let text = String(data: data, encoding: .utf8) {
                writeOut(text)
                return 0
            }
            writeErr("序列化状态 JSON 失败。")
            return 1
        }

        writeOut("RemoteDesk macOS Agent v\(AgentIpcConstants.agentVersion)")
        writeOut("操作系统:       \(AgentIpcConstants.getOsVersionDisplay())")
        writeOut("主机名:         \(net.hostName) (\(settings.localDeviceName ?? "未自定义"))")
        writeOut("设备标识:       \(settings.localDeviceKey ?? "(未生成)")")
        writeOut("隐私权限:       录屏=\(yesNo(permReport.status.screenRecordingGranted)), 辅助功能=\(yesNo(permReport.status.accessibilityGranted)), 本地网络=\(yesNo(permReport.status.localNetworkLikelyAllowed))")
        writeOut("LaunchDaemon:   installed=\(yesNo(launchdStatus.systemDaemon.installed)), loaded=\(yesNo(launchdStatus.systemDaemon.loaded)), running=\(yesNo(launchdStatus.systemDaemon.running))")
        writeOut("LaunchAgent:    installed=\(yesNo(launchdStatus.userAgent.installed)), loaded=\(yesNo(launchdStatus.userAgent.loaded)), running=\(yesNo(launchdStatus.userAgent.running))")

        if let ds = daemonStatus {
            writeOut("守护进程 IPC:   运行中 (systemService=\(ds.isSystemService), agentPort=\(ds.agentPort))")
            writeOut("EasyTier 状态:  \(ds.easyTierRunning ? "运行中" : "未运行") (虚拟 IP: \(ds.easyTierVirtualIpv4 ?? "-"), \(ds.easyTierDetail ?? ""))")
            writeOut("Sunshine 状态:  \(ds.sunshineRunning ? "运行中" : "未运行") (托管就绪: \(yesNo(ds.sunshineManagedReady)))")
            writeOut("本机被控模式:   \(ds.hostModeEnabled ? "已开启" : "已关闭") | 独立安全密码: \(ds.securityPinRequired ? "已开启" : "已关闭")")
            if let err = ds.lastError, !err.isEmpty {
                writeOut("最近错误:       \(err)")
            }
        } else {
            writeOut("守护进程 IPC:   未连接（remotedesk-agent 守护进程未运行）")
            writeOut("本机被控配置:   \(settings.hostModeEnabled ? "已开启" : "已关闭") | 独立安全密码: \(settings.securityPinRequired ? "已开启" : "已关闭")")
        }

        writeOut("同步账号:       \(loggedIn ? "\(acc!.username) @ \(acc!.serverUrl)" : "未登录")")
        writeOut("EasyTier 引擎:  \(etEngine.state.rawValue) (\(etEngine.executablePath ?? "-"))")
        writeOut("Sunshine 引擎:  \(ssEngine.state.rawValue) (\(ssEngine.executablePath ?? "-"))")
        writeOut("局域网 IPv4:    \(net.ipv4Addresses.isEmpty ? "-" : net.ipv4Addresses.joined(separator: ", "))")
        let gpuDesc = gpus.isEmpty
            ? "无 / 软件编码"
            : gpus.map { "\($0.adapterName) [\($0.encoderName)]" }.joined(separator: ", ")
        writeOut("GPU 硬编检测:   \(gpuDesc)")
        return 0
    }

    private func runAuth(
        isRegister: Bool,
        server: String?,
        username: String?,
        password: String?,
        inviteCode: String?,
        autoTrust: Bool
    ) async -> Int32 {
        var settings = (try? settingsStore.load()) ?? AppSettings()
        let rawServer = nonEmpty(server) ?? promptLine("同步服务器地址 (例如 https://example.com:11020)", defaultValue: settings.account?.serverUrl)
        let rawUser = nonEmpty(username) ?? promptLine("用户名", defaultValue: settings.account?.username)
        let rawPass = nonEmpty(password) ?? promptSecret("密码")
        let rawInvite = isRegister ? (nonEmpty(inviteCode) ?? promptLine("注册邀请码")) : nil

        guard !rawServer.isEmpty, !rawUser.isEmpty, !rawPass.isEmpty else {
            writeErr("服务器地址、用户名和密码不能为空。")
            return 1
        }
        if isRegister && (rawInvite?.isEmpty ?? true) {
            writeErr("注册账号需要提供邀请码。")
            return 1
        }

        do {
            let normalizedUrl = try SyncApiClient.normalizeServerUrl(rawServer)
            var expectedThumbprint: String? = (settings.account?.serverUrl.caseInsensitiveCompare(normalizedUrl) == .orderedSame)
                ? settings.account?.serverCertThumbprint
                : nil

            let (_, observed) = try await syncClient.checkHealth(
                serverUrl: normalizedUrl,
                expectedThumbprint: expectedThumbprint,
                allowTrustOnFirstUse: true
            )

            if let observed, !observed.isEmpty,
               expectedThumbprint?.caseInsensitiveCompare(observed) != .orderedSame {
                if !autoTrust && !confirmTofuThumbprint(serverUrl: normalizedUrl, thumbprint: observed) {
                    writeErr("已取消连接（未信任服务器证书指纹）。")
                    return 1
                }
                expectedThumbprint = observed
            }

            let auth: SyncAuthResult
            if isRegister {
                auth = try await syncClient.register(
                    serverUrl: normalizedUrl,
                    username: rawUser.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: rawPass,
                    inviteCode: rawInvite!.trimmingCharacters(in: .whitespacesAndNewlines),
                    expectedThumbprint: expectedThumbprint,
                    allowTrustOnFirstUse: false
                )
            } else {
                auth = try await syncClient.login(
                    serverUrl: normalizedUrl,
                    username: rawUser.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: rawPass,
                    expectedThumbprint: expectedThumbprint,
                    allowTrustOnFirstUse: false
                )
            }

            let deviceKey = ensureLocalDeviceKey(&settings)
            let net = HostNetworkInfoProvider.getLocalNetworkInfo()
            let localName = nonEmpty(settings.localDeviceName) ?? net.hostName
            let gpus = MacHostSystemOperations.probeGpuEncoders()
            let sunshineExe = SunshineManager.findSunshineExecutable(selectedPath: settings.sunshinePath)
            let sunshineReady = sunshineExe != nil && SunshineManager.isSunshineRunning()

            let checkin = try await syncClient.checkinDevice(
                serverUrl: normalizedUrl,
                sessionToken: auth.token,
                requestBody: SyncCheckinRequest(
                    deviceKey: deviceKey,
                    name: localName,
                    hostname: net.hostName,
                    lanIpv4: net.ipv4Addresses.first,
                    lanIpv6: net.ipv6Addresses.first,
                    sunshineReady: sunshineReady,
                    sunshinePort: SunshineManager.defaultStreamPort,
                    agentPort: AgentIpcConstants.defaultAgentPort,
                    securityPinRequired: settings.securityPinRequired,
                    gpuEncoder: gpus.first?.encoderName,
                    osVersion: AgentIpcConstants.getOsVersionDisplay()
                ),
                expectedThumbprint: expectedThumbprint
            )

            let assignedIp = checkin.device.virtualIpv4
            var protectedMesh = auth.meshConfig
            protectedMesh.networkSecret = try protectUserSecret(auth.meshConfig.networkSecret)
            protectedMesh.agentAuthKey = try protectUserSecret(auth.meshConfig.agentAuthKey)

            settings.account = AccountSettings(
                serverUrl: normalizedUrl,
                serverCertThumbprint: expectedThumbprint,
                userId: auth.user.id,
                username: auth.user.username,
                protectedSessionToken: try protectUserSecret(auth.token),
                meshConfig: protectedMesh,
                assignedVirtualIpv4: assignedIp.isEmpty ? nil : assignedIp,
                autoSyncEnabled: true
            )

            settings.easyTier = EasyTierConfig(
                enabled: true,
                networkName: auth.meshConfig.networkName,
                networkSecret: auth.meshConfig.networkSecret,
                virtualIpv4: assignedIp.isEmpty ? nil : "\(assignedIp)/24",
                autoAssignIpv4: assignedIp.isEmpty,
                peerUrl: auth.meshConfig.peerUrl,
                fallbackPeerUrl: nonEmpty(auth.meshConfig.fallbackWsUrl),
                enableRelayFallback: true,
                autoStartWithApp: true
            )

            try settingsStore.save(settings)
            _ = await pushConfigToRunningDaemon(
                settings: settings,
                plainAuthKeyOverride: auth.meshConfig.agentAuthKey,
                plainTokenOverride: auth.token
            )

            writeOut("\(isRegister ? "注册" : "登录")成功：\(auth.user.username)（虚拟 IP：\(assignedIp.isEmpty ? "动态分配" : assignedIp)，同步节点：\(checkin.devices.count) 台）")
            return 0
        } catch let err as SyncApiError {
            writeErr("\(isRegister ? "注册" : "登录")失败：\(err.localizedDescription)")
            if case .certificateMismatch = err {
                writeErr("如确认服务器已合法更换证书，可加 --trust 重新信任。")
            }
            return 1
        } catch {
            writeErr("\(isRegister ? "注册" : "登录")失败：\(error.localizedDescription)")
            return 1
        }
    }

    private func runLogout() async -> Int32 {
        var settings = (try? settingsStore.load()) ?? AppSettings()
        guard let acc = settings.account, !acc.serverUrl.isEmpty else {
            writeOut("当前未登录任何同步账号。")
            return 0
        }

        if let token = unprotectSecret(acc.protectedSessionToken), !token.isEmpty {
            try? await syncClient.logout(
                serverUrl: acc.serverUrl,
                sessionToken: token,
                expectedThumbprint: acc.serverCertThumbprint
            )
        }

        settings.account = nil
        if var et = settings.easyTier {
            et.enabled = false
            settings.easyTier = et
        }

        do {
            try settingsStore.save(settings)
        } catch {
            writeErr("保存登出状态失败：\(error.localizedDescription)")
            return 1
        }

        if await ipcClient.tryGetStatus(socketPathOverride: socketPathOverride) != nil {
            _ = await ipcClient.stopEasyTier(socketPathOverride: socketPathOverride)
            _ = await pushConfigToRunningDaemon(settings: settings)
        }

        writeOut("已退出同步账号：\(acc.username)")
        return 0
    }

    private func runSync() async -> Int32 {
        var settings = (try? settingsStore.load()) ?? AppSettings()
        guard let acc = settings.account,
              !acc.serverUrl.isEmpty,
              let token = unprotectSecret(acc.protectedSessionToken),
              !token.isEmpty else {
            writeErr("尚未登录同步账号，请先执行 remotedesk-agent login。")
            return 1
        }

        let deviceKey = ensureLocalDeviceKey(&settings)
        let net = HostNetworkInfoProvider.getLocalNetworkInfo()
        let localName = nonEmpty(settings.localDeviceName) ?? net.hostName
        let gpus = MacHostSystemOperations.probeGpuEncoders()
        let sunshineExe = SunshineManager.findSunshineExecutable(selectedPath: settings.sunshinePath)
        let sunshineReady = sunshineExe != nil && SunshineManager.isSunshineRunning()

        do {
            let checkin = try await syncClient.checkinDevice(
                serverUrl: acc.serverUrl,
                sessionToken: token,
                requestBody: SyncCheckinRequest(
                    deviceKey: deviceKey,
                    name: localName,
                    hostname: net.hostName,
                    lanIpv4: net.ipv4Addresses.first,
                    lanIpv6: net.ipv6Addresses.first,
                    sunshineReady: sunshineReady,
                    sunshinePort: SunshineManager.defaultStreamPort,
                    agentPort: AgentIpcConstants.defaultAgentPort,
                    securityPinRequired: settings.securityPinRequired,
                    gpuEncoder: gpus.first?.encoderName,
                    osVersion: AgentIpcConstants.getOsVersionDisplay()
                ),
                expectedThumbprint: acc.serverCertThumbprint
            )

            let assignedIp = checkin.device.virtualIpv4
            if !assignedIp.isEmpty {
                var updatedAcc = acc
                updatedAcc.assignedVirtualIpv4 = assignedIp
                settings.account = updatedAcc
                if var et = settings.easyTier {
                    et.autoAssignIpv4 = false
                    et.virtualIpv4 = "\(assignedIp)/24"
                    settings.easyTier = et
                }
                try settingsStore.save(settings)
            }

            _ = await pushConfigToRunningDaemon(settings: settings, plainTokenOverride: token)

            writeOut("同步完成：本机虚拟 IP \(assignedIp.isEmpty ? "-" : assignedIp)，共 \(checkin.devices.count) 台设备：")
            for dev in checkin.devices {
                let state = dev.isOnline ? "在线" : "离线"
                writeOut("  - \(dev.name) [\(state)] IP=\(dev.virtualIpv4) OS=\(dev.osVersion ?? "-")")
            }
            return 0
        } catch {
            writeErr("同步失败：\(error.localizedDescription)")
            return 1
        }
    }

    private func runHost(_ action: AgentCliHostAction) async -> Int32 {
        var settings = (try? settingsStore.load()) ?? AppSettings()
        switch action {
        case .status:
            let daemon = await ipcClient.tryGetStatus(socketPathOverride: socketPathOverride)
            let sunshineExe = SunshineManager.findSunshineExecutable(selectedPath: settings.sunshinePath)
            let running = daemon?.sunshineRunning ?? SunshineManager.isSunshineRunning()
            let enabled = daemon?.hostModeEnabled ?? settings.hostModeEnabled
            writeOut("本机被控模式: \(enabled ? "已开启" : "已关闭")")
            writeOut("Sunshine:     \(running ? "运行中" : "未运行") (\(sunshineExe ?? "未安装"))")
            if let daemon {
                writeOut("托管就绪:     \(yesNo(daemon.sunshineManagedReady)) | 控制端口: \(daemon.agentPort)")
            }
            return 0

        case .start, .stop:
            let enable = (action == .start)
            settings.hostModeEnabled = enable
            do {
                try settingsStore.save(settings)
            } catch {
                writeErr("保存本机被控配置失败：\(error.localizedDescription)")
                return 1
            }

            if await pushConfigToRunningDaemon(settings: settings) {
                let res = enable
                    ? await ipcClient.startSunshine(socketPathOverride: socketPathOverride)
                    : await ipcClient.stopSunshine(socketPathOverride: socketPathOverride)
                guard res.ok else {
                    writeErr(res.error ?? "守护服务更新被控模式失败。")
                    return 1
                }
                writeOut(enable
                    ? "已开启本机被控模式，并通知后台守护服务启动 Sunshine。"
                    : "已关闭本机被控模式，并已停止 Sunshine。")
                return 0
            }

            writeOut(enable
                ? "已保存本机被控模式为「开启」。当前后台守护服务未运行，请启动 service 或 --daemon。"
                : "已保存本机被控模式为「关闭」。")
            return 0
        }
    }

    private func runPair(pin: String?, clientName: String?) async -> Int32 {
        let resolvedPin = (nonEmpty(pin) ?? promptLine("请输入 4 位 Moonlight/RemoteDesk 配对 PIN 码"))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard resolvedPin.count == 4, resolvedPin.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }) else {
            writeErr("PIN 码必须为 4 位数字。")
            return 1
        }

        let resolvedClient = nonEmpty(clientName) ?? ProcessInfo.processInfo.hostName
        let (ok, message) = await ipcClient.submitLocalPin(
            pin: resolvedPin,
            clientName: resolvedClient,
            socketPathOverride: socketPathOverride
        )
        if ok {
            writeOut(message)
            return 0
        }
        writeErr(message)
        return 1
    }

    private func runSecurityPin(_ action: AgentCliSecurityPinAction) async -> Int32 {
        var settings = (try? settingsStore.load()) ?? AppSettings()
        switch action {
        case .status:
            let daemon = await ipcClient.tryGetStatus(socketPathOverride: socketPathOverride)
            let enabled = daemon?.securityPinRequired ?? settings.securityPinRequired
            writeOut("独立安全密码：\(enabled ? "已开启" : "已关闭")")
            return 0

        case .clear:
            settings.securityPinRequired = false
            settings.securityPinSalt = nil
            settings.securityPinHash = nil
            do {
                try settingsStore.save(settings)
            } catch {
                writeErr("保存安全密码配置失败：\(error.localizedDescription)")
                return 1
            }

            if await ipcClient.tryGetStatus(socketPathOverride: socketPathOverride) != nil {
                let res = await ipcClient.setSecurityPin(required: false, newPin: nil, socketPathOverride: socketPathOverride)
                if !res.ok {
                    writeErr(res.error ?? "守护服务同步安全密码状态失败。")
                    return 1
                }
            }
            writeOut("已关闭并清除独立安全密码。")
            return 0

        case .set(let rawPin):
            let pin = nonEmpty(rawPin) ?? promptSecret("请输入 4~64 位独立安全密码")
            do {
                let (salt, hash) = try SecurityPinHasher.hashPin(pin)
                settings.securityPinRequired = true
                settings.securityPinSalt = salt
                settings.securityPinHash = hash
                try settingsStore.save(settings)

                if await ipcClient.tryGetStatus(socketPathOverride: socketPathOverride) != nil {
                    let res = await ipcClient.setSecurityPin(required: true, newPin: pin, socketPathOverride: socketPathOverride)
                    if !res.ok {
                        writeErr(res.error ?? "守护服务更新安全密码失败。")
                        return 1
                    }
                }
                writeOut("已开启并保存独立安全密码。")
                return 0
            } catch {
                writeErr(error.localizedDescription)
                return 1
            }
        }
    }

    private func runEngines(_ action: AgentCliEnginesAction) async -> Int32 {
        let settings = (try? settingsStore.load()) ?? AppSettings()
        switch action {
        case .status:
            let et = engineManager.inspect(.easyTier, fallbackSystemPath: settings.easyTierPath ?? EasyTierManager.findCoreExecutable())
            let ss = engineManager.inspect(.sunshine, fallbackSystemPath: settings.sunshinePath ?? SunshineManager.findSunshineExecutable())
            writeOut("引擎根目录: \(engineManager.rootDirectory.path) (架构: \(MacCpuArchitecture.current.rawValue))")
            writeOut("- EasyTier: \(et.state.rawValue) | 版本: \(et.installedVersion ?? "-") | 路径: \(et.executablePath ?? "-") (\(et.detailMessage ?? ""))")
            writeOut("- Sunshine: \(ss.state.rawValue) | 版本: \(ss.installedVersion ?? "-") | 路径: \(ss.executablePath ?? "-") (\(ss.detailMessage ?? ""))")
            return 0

        case .install(let kind, let mirrorPrefix):
            let effectiveMirror = mirrorPrefix ?? settings.downloadMirrorPrefix
            let out = writeOut
            do {
                let status = try await engineManager.installFromGitHub(kind, mirrorPrefix: effectiveMirror) { progress in
                    let pct = progress.percentage.map { String(format: " (%.0f%%)", $0) } ?? ""
                    out("[\(progress.kind.rawValue)] \(progress.stage)\(pct)")
                }
                writeOut("安装完成：\(status.descriptor.displayName) -> \(status.executablePath ?? "-")")
                return 0
            } catch {
                writeErr("安装失败：\(error.localizedDescription)")
                return 1
            }

        case .importLocal(let kind, let path):
            do {
                let status = try await engineManager.installFromLocalFile(kind, localURL: URL(fileURLWithPath: path))
                writeOut("导入完成：\(status.descriptor.displayName) -> \(status.executablePath ?? "-")")
                return 0
            } catch {
                writeErr("导入失败：\(error.localizedDescription)")
                return 1
            }

        case .uninstall(let kind):
            do {
                try engineManager.uninstallManaged(kind)
                writeOut("已卸载托管引擎：\(kind.rawValue)")
                return 0
            } catch {
                writeErr("卸载失败：\(error.localizedDescription)")
                return 1
            }
        }
    }

    private func runPermissions(asJson: Bool, openPane: AgentCliPermissionPane?) -> Int32 {
        if let openPane {
            let url: URL
            switch openPane {
            case .screenRecording: url = MacPrivacySettingsURLs.screenRecording
            case .accessibility: url = MacPrivacySettingsURLs.accessibility
            case .localNetwork: url = MacPrivacySettingsURLs.localNetwork
            }
            let res = commandRunner.run(executablePath: "/usr/bin/open", arguments: [url.absoluteString], timeoutSeconds: 5.0)
            if res.succeeded {
                writeOut("已打开系统设置隐私面板：\(url.absoluteString)")
                return 0
            }
            writeErr("打开系统设置失败：\(res.stderr)")
            return 1
        }

        let report = MacHostSystemOperations.buildPermissionReport()
        if asJson {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let data = try? encoder.encode(report), let text = String(data: data, encoding: .utf8) {
                writeOut(text)
                return 0
            }
            writeErr("序列化权限状态 JSON 失败。")
            return 1
        }

        writeOut("macOS 宿主隐私权限检测：")
        writeOut("  录屏权限 (Screen Recording): \(report.status.screenRecordingGranted ? "已授权" : "未授权")")
        writeOut("    设置链接: \(report.screenRecordingSettingsUrl)")
        writeOut("  辅助功能 (Accessibility):    \(report.status.accessibilityGranted ? "已授权" : "未授权")")
        writeOut("    设置链接: \(report.accessibilitySettingsUrl)")
        writeOut("  本地网络 (Local Network):    \(report.status.localNetworkLikelyAllowed ? "可用（请在系统设置确认）" : "受限")")
        writeOut("    设置链接: \(report.localNetworkSettingsUrl)")
        if !report.guidance.isEmpty {
            writeOut("")
            writeOut("操作指引:")
            for item in report.guidance {
                writeOut("  • \(item)")
            }
        }
        return 0
    }

    private func runService(_ action: AgentCliServiceAction) -> Int32 {
        switch action {
        case .status:
            let st = launchdManager.getStatus()
            writeOut("系统守护服务 (\(st.systemDaemon.label)):")
            writeOut("  installed=\(yesNo(st.systemDaemon.installed)), loaded=\(yesNo(st.systemDaemon.loaded)), running=\(yesNo(st.systemDaemon.running)), pid=\(st.systemDaemon.pid.map(String.init) ?? "-"), plist=\(st.systemDaemon.plistPath)")
            writeOut("Aqua 会话桥接 (\(st.userAgent.label)):")
            writeOut("  installed=\(yesNo(st.userAgent.installed)), loaded=\(yesNo(st.userAgent.loaded)), running=\(yesNo(st.userAgent.running)), pid=\(st.userAgent.pid.map(String.init) ?? "-"), plist=\(st.userAgent.plistPath)")
            return 0

        case .install(let exe):
            let res = launchdManager.install(executablePath: exe, startImmediately: true)
            if res.ok { writeOut(res.message); return 0 }
            writeErr(res.message)
            return 1

        case .uninstall(let purge):
            let res = launchdManager.uninstall(purgeData: purge)
            if res.ok { writeOut(res.message); return 0 }
            writeErr(res.message)
            return 1

        case .start:
            let res = launchdManager.start()
            if res.ok { writeOut(res.message); return 0 }
            writeErr(res.message)
            return 1

        case .stop:
            let res = launchdManager.stop()
            if res.ok { writeOut(res.message); return 0 }
            writeErr(res.message)
            return 1
        }
    }

    // MARK: - Helpers

    private func pushConfigToRunningDaemon(
        settings: AppSettings,
        plainAuthKeyOverride: String? = nil,
        plainTokenOverride: String? = nil
    ) async -> Bool {
        guard await ipcClient.tryGetStatus(socketPathOverride: socketPathOverride) != nil else {
            return false
        }

        var copy = settings
        let deviceKey = ensureLocalDeviceKey(&copy)
        let acc = copy.account
        let authKey = plainAuthKeyOverride ?? unprotectSecret(acc?.meshConfig?.agentAuthKey)
        let sessionToken = plainTokenOverride ?? unprotectSecret(acc?.protectedSessionToken)
        let net = HostNetworkInfoProvider.getLocalNetworkInfo()
        let localName = nonEmpty(copy.localDeviceName) ?? net.hostName

        let payload = AgentApplyConfigPayload(
            easyTierExecutablePath: EasyTierManager.findCoreExecutable(selectedPath: copy.easyTierPath),
            sunshineExecutablePath: SunshineManager.findSunshineExecutable(selectedPath: copy.sunshinePath),
            easyTier: copy.easyTier,
            hostModeEnabled: copy.hostModeEnabled,
            deviceKey: deviceKey,
            deviceName: localName,
            accountId: nonEmpty(acc?.userId),
            agentAuthKey: nonEmpty(authKey),
            agentPort: AgentIpcConstants.defaultAgentPort,
            securityPinRequired: copy.securityPinRequired,
            securityPinSalt: copy.securityPinSalt,
            securityPinHash: copy.securityPinHash,
            syncServerUrl: nonEmpty(acc?.serverUrl),
            syncServerCertThumbprint: acc?.serverCertThumbprint,
            syncSessionToken: nonEmpty(sessionToken)
        )

        let (ok, _, _) = await ipcClient.applyConfig(payload, socketPathOverride: socketPathOverride)
        return ok
    }

    private func ensureLocalDeviceKey(_ settings: inout AppSettings) -> String {
        if let existing = nonEmpty(settings.localDeviceKey) {
            return existing
        }
        let generated = "dev-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased())"
        settings.localDeviceKey = generated
        try? settingsStore.save(settings)
        return generated
    }

    private func protectUserSecret(_ plaintext: String) throws -> String {
        if let dir = secretKeyDirectoryOverride {
            return try SecretProtector.protect(plaintext, scope: .currentUser, keyDirectoryOverride: dir, preferKeychain: false)
        }
        return try SecretProtector.protectCurrentUser(plaintext)
    }

    private func unprotectSecret(_ protectedValue: String?) -> String? {
        SecretProtector.tryUnprotect(protectedValue, keyDirectoryOverride: secretKeyDirectoryOverride)
    }

    private func promptLine(_ label: String, defaultValue: String? = nil) -> String {
        if let def = nonEmpty(defaultValue) {
            fputs("\(label) [\(def)]: ", stdout)
            fflush(stdout)
            let line = readLineInput()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return line.isEmpty ? def : line
        }
        fputs("\(label): ", stdout)
        fflush(stdout)
        return readLineInput()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func promptSecret(_ label: String) -> String {
        if isatty(STDIN_FILENO) != 0 {
            if let cPass = getpass("\(label): ") {
                return String(cString: cPass)
            }
        }
        fputs("\(label): ", stdout)
        fflush(stdout)
        return readLineInput()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func confirmTofuThumbprint(serverUrl: String, thumbprint: String) -> Bool {
        writeOut("首次连接同步服务器 \(serverUrl)，观测到 TLS 证书 SHA-256 指纹：")
        writeOut("  \(thumbprint)")
        fputs("是否信任该证书指纹并继续？[y/N]: ", stdout)
        fflush(stdout)
        let answer = (readLineInput() ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return answer == "y" || answer == "yes"
    }

    private func nonEmpty(_ s: String?) -> String? {
        guard let trimmed = s?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func yesNo(_ value: Bool) -> String {
        value ? "是" : "否"
    }

    public static let helpText = """
    RemoteDesk macOS Host Agent v\(AgentIpcConstants.agentVersion)

    用法:
      remotedesk-agent <命令> [选项]

    后台运行模式:
      --daemon                               以当前用户前台守护模式运行
      --system-service                       以 root LaunchDaemon 模式运行 (com.remotedesk.agent)
      --session-bridge                       以 Aqua LaunchAgent 会话桥接模式运行 (com.remotedesk.useragent)

    常用命令:
      status [--json]                        查看守护进程、权限、launchd、账号、引擎与 GPU 状态
      login [--server URL] [--user U] [--password P] [--trust]
                                             登录同步账号并自动拉取 EasyTier 组网配置
      register [--server URL] [--user U] [--password P] [--invite CODE] [--trust]
                                             注册新同步账号
      logout                                 退出当前同步账号并停止 EasyTier 组网
      sync                                   立即向同步服务器签入并刷新设备列表
      host <start|stop|status>               开启、关闭或查询本机被控模式 (Sunshine)
      pair <4位PIN> [--name <设备名>]         向本机 Sunshine 提交配对 PIN 码
      security-pin <set [PIN]|clear|status>  配置、清除或查看本机独立安全密码
      engines <status|install|import|uninstall>
                                             管理 EasyTier / Sunshine 托管引擎
      permissions [--json] [--open <screen-recording|accessibility|local-network>]
                                             检查 macOS 录屏/辅助功能/本地网络权限并获取设置链接
      service <install|uninstall [--purge]|start|stop|status>
                                             管理 macOS LaunchDaemon & LaunchAgent 后台服务
      --help, -h                             显示此帮助信息
      --version, -v                          显示版本号
    """
}
