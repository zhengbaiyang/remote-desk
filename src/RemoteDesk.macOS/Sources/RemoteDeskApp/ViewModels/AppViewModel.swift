import Foundation
import SwiftUI
import AppKit
import CoreGraphics
import ApplicationServices
import Darwin
import Metal
import CoreMedia
import VideoToolbox
import RemoteDeskCore

public enum SidebarTab: String, CaseIterable, Identifiable {
    case remote
    case network
    case host
    case engines

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .remote: return "远程控制"
        case .network: return "网络节点"
        case .host: return "本机被控"
        case .engines: return "引擎与设置"
        }
    }

    public var symbolName: String {
        switch self {
        case .remote: return "desktopcomputer"
        case .network: return "network"
        case .host: return "antenna.radiowaves.left.and.right"
        case .engines: return "gearshape.2"
        }
    }
}

public struct UnifiedDeviceItem: Identifiable, Equatable {
    public let uniqueKey: String
    public let isCloudSynced: Bool
    public let syncedDevice: SyncedDeviceInfo?
    public let manualProfile: DeviceProfile?
    public let displayName: String
    public let primaryHost: String
    public let targetSubtitle: String
    public let osBadge: String?
    public let isOnline: Bool
    public let linkBadgeText: String
    public let linkBadgeTone: RDStatusBadge.Tone
    public let isBusy: Bool
    public let busyDetail: String?
    public let streamOptions: StreamOptions
    public let streamAppName: String
    public let securityPinRequired: Bool
    public let deviceKey: String?

    public var id: String { uniqueKey }

    public func toDeviceProfile(overrideHost: String? = nil) -> DeviceProfile {
        if let manualProfile, overrideHost == nil {
            return manualProfile
        }
        let host = overrideHost ?? primaryHost
        return (try? DeviceProfile.create(
            name: displayName,
            hostAddress: host.isEmpty ? "127.0.0.1" : host,
            stream: streamOptions,
            streamAppName: streamAppName
        )) ?? (try! DeviceProfile.create(name: "远程设备", hostAddress: "127.0.0.1"))
    }
}

public struct EasyTierPeerRow: Identifiable, Equatable {
    public let id: String
    public let peer: EasyTierPeerInfo
    public let isSelf: Bool
    public let classification: PeerClassification
    public let displayHostname: String
    public let displayVirtualIpv4: String
    public let connectionBadgeText: String
    public let connectionBadgeTone: RDStatusBadge.Tone
    public let latencyText: String
    public let protocolText: String

    public var canAddAsDevice: Bool { classification.state == .canAdd }
    public var isAlreadyAdded: Bool {
        classification.state == .alreadySynced || classification.state == .alreadyLocal
    }
}

public struct EngineCardProgressState: Equatable {
    public var isInstalling: Bool = false
    public var stage: String = ""
    public var percentage: Double? = nil
}

@MainActor
public final class AppViewModel: ObservableObject {
    public static let appVersion = AgentIpcConstants.agentVersion
    private static let themeModeDefaultsKey = "com.remotedesk.macos.themeMode"

    // MARK: - Core Services
    private let settingsStore = SettingsStore()
    private let syncApi = SyncApiClient()
    private let agentIpc = AgentIpcClient()
    private let peerClient = AgentPeerClient()
    private let autoPairOrchestrator: AutoPairOrchestrator
    private let engineManager = EngineManager()
    private let updateService = AppUpdateService()
    private var cachedIdentity: GameStreamIdentity?

    // MARK: - Navigation & Chrome
    @Published public var selectedTab: SidebarTab = .remote
    @Published public var themeMode: AppThemeMode = .light {
        didSet {
            UserDefaults.standard.set(themeMode.rawValue, forKey: Self.themeModeDefaultsKey)
            settings.useDarkTheme = (themeMode == .dark)
            ThemeAppearanceApplier.apply(themeMode)
            persistSettingsQuietly()
        }
    }
    @Published public var bannerMessage: String?
    @Published public var bannerTone: RDStatusBadge.Tone = .accent

    // MARK: - Settings & Capabilities
    @Published public var settings: AppSettings = AppSettings()
    @Published public var streamCoreAvailable: Bool = false
    @Published public var supportedCodecMask: UInt32 = StreamViewportMapper.codecMaskH264
    @Published public var codecCapabilityHint: String = "本机解码支持：检测中…"

    // MARK: - Devices & Remote Control
    @Published public var syncedDevices: [SyncedDeviceInfo] = []
    @Published public var unifiedDevices: [UnifiedDeviceItem] = []
    @Published public var selectedDeviceKey: String?
    @Published public var deviceSearchText: String = ""
    @Published public var activeStreamOptions: StreamOptions = StreamOptions.fromPreset(.high2K)

    @Published public var isPresentingDeviceSheet: Bool = false
    @Published public var editingManualDevice: DeviceProfile?
    @Published public var pendingDeleteDevice: UnifiedDeviceItem?
    @Published public var isDeletingDevice: Bool = false

    @Published public var isRenamingSelectedDevice: Bool = false
    @Published public var renameDeviceInput: String = ""
    @Published public var renameDeviceFeedback: String?

    @Published public var securityPinPromptDeviceKey: String?
    @Published public var securityPinPromptHint: String = "目标设备已启用独立安全密码，请输入安全密码后继续连接："
    @Published public var connectSecurityPinInput: String = ""

    @Published public var manualPairPin: String?
    @Published public var manualPairDeviceName: String?
    @Published public var isConnectingOrPairing: Bool = false

    // MARK: - Network & Account Sync
    @Published public var isRegisterMode: Bool = false
    @Published public var syncServerUrlInput: String = ""
    @Published public var syncUsernameInput: String = ""
    @Published public var syncPasswordInput: String = ""
    @Published public var syncInviteCodeInput: String = ""
    @Published public var isAuthBusy: Bool = false
    @Published public var syncAccountFeedback: String?
    @Published public var syncAccountFeedbackIsError: Bool = false
    @Published public var showResetTlsTrustButton: Bool = false

    @Published public var easyTierStatus: EasyTierStatus = EasyTierStatus(installed: false, running: false)
    @Published public var easyTierPeerRows: [EasyTierPeerRow] = []
    @Published public var manualEasyTierPeerUrl: String = ""
    @Published public var manualEasyTierNetworkName: String = ""
    @Published public var manualEasyTierSecret: String = ""
    @Published public var manualEasyTierVirtualIpv4: String = ""
    @Published public var manualEasyTierAutoAssign: Bool = true
    @Published public var manualEasyTierAutoStart: Bool = true
    @Published public var easyTierFeedback: String?

    // MARK: - Host Control
    @Published public var permissions: MacPermissionStatus = MacPermissionStatus(screenRecordingGranted: false, accessibilityGranted: false, localNetworkLikelyAllowed: true)
    @Published public var daemonStatus: AgentRuntimeStatus?
    @Published public var localNetworkInfo: LocalNetworkInfo = LocalNetworkInfo(hostName: ProcessInfo.processInfo.hostName, ipv4Addresses: [], ipv6Addresses: [])
    @Published public var gpuEncoders: [GpuEncoderInfo] = []
    @Published public var sunshineRunning: Bool = false
    @Published public var sunshineExecutablePath: String?
    @Published public var hostModeEnabled: Bool = false
    @Published public var securityPinRequired: Bool = false
    @Published public var hostSecurityPinInput: String = ""
    @Published public var hostQuickPinInput: String = ""
    @Published public var isRenamingLocalHost: Bool = false
    @Published public var localHostRenameInput: String = ""
    @Published public var isDaemonActionBusy: Bool = false
    @Published public var isHostModeBusy: Bool = false
    @Published public var isSunshineActionBusy: Bool = false
    @Published public var isSyncingDevices: Bool = false

    // MARK: - Engines & Settings & Updates
    @Published public var sunshineEngineStatus: EngineStatus
    @Published public var easyTierEngineStatus: EngineStatus
    @Published public var engineProgress: [EngineKind: EngineCardProgressState] = [:]

    @Published public var mirrorPrefixInput: String = ""
    @Published public var mirrorFeedback: String?
    @Published public var updateRepoInput: String = AppUpdateService.defaultRepository
    @Published public var updateStatusText: String = "点击「检查更新」检测 GitHub 最新 macOS (.dmg/.zip) 发行版。"
    @Published public var latestReleaseResult: ReleaseCheckResult?
    @Published public var isCheckingUpdate: Bool = false
    @Published public var isDownloadingUpdate: Bool = false
    @Published public var updateDownloadProgress: UpdateDownloadProgress?
    @Published public var downloadedInstallerURL: URL?

    // MARK: - Active Remote Session Windows
    private var activeSessionControllers: [String: RemoteSessionWindowController] = [:]
    private var controllingIpcInFlight: Bool = false
    private var pendingControllingDesiredState: (isControlling: Bool, sessionId: String?)?
    private var heartbeatTimer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var syncMutationVersion: UInt64 = 0

    public init() {
        self.autoPairOrchestrator = AutoPairOrchestrator(peerClient: peerClient)
        self.sunshineEngineStatus = engineManager.inspect(.sunshine)
        self.easyTierEngineStatus = engineManager.inspect(.easyTier)
        loadInitialState()
    }

    deinit {
        heartbeatTimer?.invalidate()
        refreshTask?.cancel()
    }

    // MARK: - Computed Summaries

    /// True when settings contain a saved account whose token can no longer be decrypted
    /// (for example a legacy `keychain-u:` blob from before Keychain prompts were removed).
    public var hasUnreadableLegacySession: Bool {
        guard let acct = settings.account,
              !acct.serverUrl.isEmpty,
              !acct.username.isEmpty,
              !acct.protectedSessionToken.isEmpty else {
            return false
        }
        guard let token = SecretProtector.tryUnprotect(acct.protectedSessionToken), !token.isEmpty else {
            return true
        }
        return false
    }

    public var isLoggedIn: Bool {
        guard let acct = settings.account,
              !acct.serverUrl.isEmpty,
              !acct.username.isEmpty,
              let token = SecretProtector.tryUnprotect(acct.protectedSessionToken),
              !token.isEmpty else {
            return false
        }
        return true
    }

    public var remoteSyncedDevices: [SyncedDeviceInfo] {
        let myKey = localDeviceKey
        return syncedDevices
            .filter {
                $0.isControllableDevice &&
                $0.deviceKey.caseInsensitiveCompare(myKey) != .orderedSame
            }
            .sorted { a, b in
                if a.isOnline != b.isOnline { return a.isOnline && !b.isOnline }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    public var onlineRemoteDeviceCount: Int {
        remoteSyncedDevices.filter(\.isOnline).count
    }

    public var localDisplayName: String {
        DeviceIdentityHelper.getEffectiveLocalDeviceName(
            configuredLocalName: settings.localDeviceName,
            osHostName: localNetworkInfo.hostName
        )
    }

    public var localPrimaryIpDisplay: String {
        if let v4 = effectiveLocalVirtualIpv4, !v4.isEmpty {
            return "虚拟 IP \(v4)"
        }
        if let lan = localNetworkInfo.ipv4Addresses.first, !lan.isEmpty {
            return "局域网 \(lan)"
        }
        return "等待网络…"
    }

    public var effectiveLocalVirtualIpv4: String? {
        if let daemonIp = daemonStatus?.easyTierVirtualIpv4, !daemonIp.isEmpty {
            return daemonIp
        }
        if let localIp = easyTierStatus.virtualIpv4, !localIp.isEmpty {
            return localIp
        }
        if let assigned = settings.account?.assignedVirtualIpv4, !assigned.isEmpty {
            return assigned
        }
        return nil
    }

    public var isSunshineReady: Bool {
        sunshineEngineStatus.state == .managedInstalled || sunshineEngineStatus.state == .systemInstalled
    }

    public var isEasyTierReady: Bool {
        easyTierEngineStatus.state == .managedInstalled || easyTierEngineStatus.state == .systemInstalled
    }

    public var readyEngineCount: Int {
        (streamCoreAvailable ? 1 : 0) + (isSunshineReady ? 1 : 0) + (isEasyTierReady ? 1 : 0)
    }

    public var filteredDevices: [UnifiedDeviceItem] {
        let query = deviceSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return unifiedDevices }
        return unifiedDevices.filter {
            $0.displayName.localizedCaseInsensitiveContains(query) ||
            $0.primaryHost.localizedCaseInsensitiveContains(query) ||
            $0.targetSubtitle.localizedCaseInsensitiveContains(query) ||
            ($0.osBadge?.localizedCaseInsensitiveContains(query) == true)
        }
    }

    public var selectedDevice: UnifiedDeviceItem? {
        guard let key = selectedDeviceKey else { return nil }
        return unifiedDevices.first(where: { $0.uniqueKey == key })
    }

    public var localDeviceKey: String {
        let resolved = StableDeviceKeyStore.resolveOrCreateKey(
            settingsKey: settings.localDeviceKey,
            useKeychain: false
        )
        if settings.localDeviceKey != resolved {
            settings.localDeviceKey = resolved
            persistSettingsQuietly()
        }
        return resolved
    }

    public var activeSessionCount: Int {
        activeSessionControllers.count
    }

    // MARK: - Startup & Lifecycle

    private func loadInitialState() {
        do {
            settings = try settingsStore.load()
        } catch {
            settings = AppSettings()
            showBanner("读取本地配置失败，已使用默认配置：\(error.localizedDescription)", tone: .warning)
        }

        if settings.localDeviceKey == nil || settings.localDeviceKey?.isEmpty == true {
            settings.localDeviceKey = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(16))
            persistSettingsQuietly()
        }

        if let savedRaw = UserDefaults.standard.string(forKey: Self.themeModeDefaultsKey),
           let savedMode = AppThemeMode(rawValue: savedRaw) {
            themeMode = savedMode
        } else {
            themeMode = settings.useDarkTheme ? .dark : .light
        }
        ThemeAppearanceApplier.apply(themeMode)

        hostModeEnabled = settings.hostModeEnabled
        securityPinRequired = settings.securityPinRequired
        activeStreamOptions = StreamOptions.normalize(settings.defaultStream)
        mirrorPrefixInput = settings.downloadMirrorPrefix ?? ""
        updateRepoInput = (settings.updateRepository?.isEmpty == false)
            ? settings.updateRepository!
            : AppUpdateService.defaultRepository

        if let acct = settings.account {
            syncServerUrlInput = acct.serverUrl
            syncUsernameInput = acct.username
            showResetTlsTrustButton = (acct.serverCertThumbprint?.isEmpty == false)
            if hasUnreadableLegacySession {
                syncAccountFeedback = "登录凭据已升级为本地无钥匙串加密存储，请重新输入密码登录以同步在线设备。"
                syncAccountFeedbackIsError = true
                showBanner("本地登录凭据已升级，请前往「网络节点」重新输入密码登录以同步在线设备。", tone: .warning)
            }
        }
        syncManualEasyTierFieldsFromSettings()

        refreshLocalSystemInfo()
        refreshStreamCoreCapabilities()
        rescanAllEngines()
        rebuildUnifiedDevices()
        startBackgroundLoop()
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.activeSessionControllers.isEmpty {
                await self.updateLocalControllingStateSerialized(isControlling: false, sessionId: nil)
            }
        }
    }

    public func prepareForApplicationTermination() {
        heartbeatTimer?.invalidate()
        refreshTask?.cancel()

        let controllers = Array(activeSessionControllers.values)
        activeSessionControllers.removeAll()
        for controller in controllers {
            controller.window?.close()
        }
        let tasks = controllers.compactMap(\.teardownTask)
        let ipc = agentIpc
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            for t in tasks {
                await t.value
            }
            _ = await ipc.trySetControllingState(isControlling: false)
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 1.8)
    }

    private func updateLocalControllingStateSerialized(isControlling: Bool, sessionId: String?) async {
        pendingControllingDesiredState = (isControlling, sessionId)
        guard !controllingIpcInFlight else { return }
        controllingIpcInFlight = true
        defer { controllingIpcInFlight = false }

        while let next = pendingControllingDesiredState {
            pendingControllingDesiredState = nil
            let effectiveControlling = next.isControlling && !activeSessionControllers.isEmpty
            _ = await agentIpc.trySetControllingState(
                isControlling: effectiveControlling,
                ownerPid: effectiveControlling ? Int32(getpid()) : nil,
                leaseTtlSeconds: effectiveControlling ? PeerSessionLeaseTracker.defaultLeaseTtlSeconds : nil,
                sessionId: effectiveControlling ? (next.sessionId ?? activeSessionControllers.values.first?.sessionId) : nil
            )
        }
    }

    public func startBackgroundLoop() {
        heartbeatTimer?.invalidate()
        Task { [weak self] in
            await self?.refreshAllRuntimeState(includeCloudSync: true)
        }
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 25.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshAllRuntimeState(includeCloudSync: true)
            }
        }
    }

    public func refreshAllRuntimeState(includeCloudSync: Bool) async {
        refreshLocalSystemInfo()
        refreshStreamCoreCapabilities()
        rescanAllEngines()
        await refreshDaemonAndHostStatus()
        await refreshEasyTierStatus()
        if includeCloudSync && isLoggedIn {
            await performCloudCheckin(silent: true)
        }
        rebuildUnifiedDevices()
    }

    public func refreshLocalSystemInfo() {
        localNetworkInfo = HostNetworkInfoProvider.getLocalNetworkInfo()
        permissions = MacPermissionStatus(
            screenRecordingGranted: CGPreflightScreenCaptureAccess(),
            accessibilityGranted: AXIsProcessTrusted(),
            localNetworkLikelyAllowed: true
        )
        gpuEncoders = Self.detectMacGpuEncoders()
    }

    public func refreshStreamCoreCapabilities() {
        let available = StreamCoreBridge.shared.isAvailable()
        streamCoreAvailable = available
        let mask = StreamCoreBridge.shared.querySupportedCodecs()
        supportedCodecMask = mask
        let summary = StreamViewportMapper.formatCapabilitySummary(mask)
        codecCapabilityHint = available
            ? "\(summary) · VideoToolbox"
            : "\(summary)（未加载 StreamCore dylib，回退基础解码配置）"
    }

    public func rescanAllEngines() {
        let detectedSunshine = SunshineManager.findSunshineExecutable(
            selectedPath: settings.sunshinePath,
            managedPath: engineManager.findManagedExecutable(.sunshine)
        )
        let detectedEasyTier = EasyTierManager.findCoreExecutable(
            selectedPath: settings.easyTierPath,
            managedPath: engineManager.findManagedExecutable(.easyTier)
        )
        sunshineEngineStatus = engineManager.inspect(.sunshine, fallbackSystemPath: detectedSunshine)
        easyTierEngineStatus = engineManager.inspect(.easyTier, fallbackSystemPath: detectedEasyTier)
        sunshineExecutablePath = sunshineEngineStatus.executablePath ?? detectedSunshine
    }

    public func refreshDaemonAndHostStatus() async {
        let status = await agentIpc.tryGetStatus()
        daemonStatus = status
        if let status {
            sunshineRunning = status.sunshineRunning
            hostModeEnabled = status.hostModeEnabled
            securityPinRequired = status.securityPinRequired
        } else {
            sunshineRunning = await Task.detached { SunshineManager.isSunshineRunning() }.value
        }
    }

    public func refreshEasyTierStatus() async {
        let cfg = settings.easyTier ?? EasyTierConfig()
        if let daemon = daemonStatus, daemon.serviceRunning {
            let detail = daemon.easyTierDetail ?? (daemon.easyTierRunning
                ? "由后台守护服务托管运行（\(daemon.easyTierPeers.count) 个节点）"
                : "EasyTier 组网未启动")
            easyTierStatus = EasyTierStatus(
                installed: isEasyTierReady,
                running: daemon.easyTierRunning,
                coreExecutablePath: easyTierEngineStatus.executablePath,
                virtualIpv4: daemon.easyTierVirtualIpv4,
                networkName: cfg.networkName.isEmpty ? nil : cfg.networkName,
                peerUrl: cfg.peerUrl.isEmpty ? nil : cfg.peerUrl,
                peers: daemon.easyTierPeers,
                detailMessage: detail,
                needsElevationWarning: false,
                managedByService: true
            )
        } else {
            let corePath = easyTierEngineStatus.executablePath
            let queried = await EasyTierManager.queryStatus(coreExecutable: corePath, config: cfg)
            easyTierStatus = queried
        }
        rebuildEasyTierPeerRows()
        rebuildUnifiedDevices()
    }

    // MARK: - Banner Helpers

    public func showBanner(_ message: String, tone: RDStatusBadge.Tone = .accent) {
        bannerMessage = message
        bannerTone = tone
    }

    public func dismissBanner() {
        bannerMessage = nil
    }

    public func toggleLightDarkTheme() {
        themeMode = (themeMode == .dark) ? .light : .dark
    }

    // MARK: - Unified Devices & Selection

    public func rebuildUnifiedDevices() {
        let myKey = localDeviceKey
        let aliases = settings.deviceAliases
        let peers = easyTierStatus.peers
        var list: [UnifiedDeviceItem] = []
        var cloudVirtualIps = Set<String>()

        let sortedCloud = syncedDevices
            .filter {
                $0.isControllableDevice &&
                $0.deviceKey.caseInsensitiveCompare(myKey) != .orderedSame
            }
            .sorted { a, b in
                if a.isOnline != b.isOnline { return a.isOnline && !b.isOnline }
                let nameA = DeviceIdentityHelper.resolveSyncedDeviceDisplayName(
                    device: a, aliases: aliases, localDeviceKey: myKey, configuredLocalName: settings.localDeviceName
                )
                let nameB = DeviceIdentityHelper.resolveSyncedDeviceDisplayName(
                    device: b, aliases: aliases, localDeviceKey: myKey, configuredLocalName: settings.localDeviceName
                )
                return nameA.localizedCaseInsensitiveCompare(nameB) == .orderedAscending
            }

        for synced in sortedCloud {
            if !synced.virtualIpv4.isEmpty {
                cloudVirtualIps.insert(synced.virtualIpv4.lowercased())
            }
            let displayName = DeviceIdentityHelper.resolveSyncedDeviceDisplayName(
                device: synced,
                aliases: aliases,
                localDeviceKey: myKey,
                configuredLocalName: settings.localDeviceName
            )
            let osBadge = Self.parseOsBadge(synced.osVersion)
            let primaryHost = !synced.virtualIpv4.isEmpty
                ? synced.virtualIpv4
                : (synced.lanIpv4 ?? synced.hostname)

            var subtitleParts: [String] = []
            if !synced.virtualIpv4.isEmpty { subtitleParts.append(synced.virtualIpv4) }
            if let lan = synced.lanIpv4, !lan.isEmpty, lan != synced.virtualIpv4 {
                subtitleParts.append("LAN \(lan)")
            }
            if let gpu = synced.gpuEncoder, !gpu.isEmpty {
                subtitleParts.append(gpu)
            }
            let subtitle = subtitleParts.isEmpty ? synced.hostname : subtitleParts.joined(separator: " · ")

            let lockStatus = RemoteControlLockPolicy.parseStatus(synced.remoteControlState)
            let isControlledByMe = synced.controlledByDeviceKey?.caseInsensitiveCompare(myKey) == .orderedSame
            let (badgeText, badgeTone, isBusy, busyDetail) = Self.resolveCloudDeviceBadge(
                synced: synced,
                peers: peers,
                lockStatus: lockStatus,
                isControlledByMe: isControlledByMe
            )

            list.append(UnifiedDeviceItem(
                uniqueKey: "cloud:\(synced.id)",
                isCloudSynced: true,
                syncedDevice: synced,
                manualProfile: nil,
                displayName: displayName,
                primaryHost: primaryHost,
                targetSubtitle: subtitle,
                osBadge: osBadge,
                isOnline: synced.isOnline,
                linkBadgeText: badgeText,
                linkBadgeTone: badgeTone,
                isBusy: isBusy,
                busyDetail: busyDetail,
                streamOptions: StreamOptions.normalize(settings.defaultStream),
                streamAppName: DeviceProfile.defaultStreamAppName,
                securityPinRequired: synced.securityPinRequired,
                deviceKey: synced.deviceKey
            ))
        }

        for profile in settings.devices {
            if cloudVirtualIps.contains(profile.hostAddress.lowercased()) &&
                profile.streamAppName.caseInsensitiveCompare(DeviceProfile.defaultStreamAppName) == .orderedSame {
                continue
            }
            let peerMatch = peers.first {
                !$0.isSelf && $0.virtualIpv4.caseInsensitiveCompare(profile.hostAddress) == .orderedSame
            }
            let badgeText: String
            let badgeTone: RDStatusBadge.Tone
            if let peerMatch {
                if peerMatch.connectionType == EasyTierManager.connectionTypeP2P {
                    badgeText = "P2P"
                    badgeTone = .ready
                } else if peerMatch.connectionType == EasyTierManager.connectionTypeRelay {
                    badgeText = "中继"
                    badgeTone = .warning
                } else {
                    badgeText = "虚拟网"
                    badgeTone = .accent
                }
            } else {
                badgeText = "手动"
                badgeTone = .neutral
            }

            list.append(UnifiedDeviceItem(
                uniqueKey: "local:\(profile.name):\(profile.hostAddress)",
                isCloudSynced: false,
                syncedDevice: nil,
                manualProfile: profile,
                displayName: profile.name,
                primaryHost: profile.hostAddress,
                targetSubtitle: "\(profile.hostAddress) · \(profile.streamAppName)",
                osBadge: nil,
                isOnline: peerMatch != nil,
                linkBadgeText: badgeText,
                linkBadgeTone: badgeTone,
                isBusy: false,
                busyDetail: nil,
                streamOptions: StreamOptions.normalize(profile.stream),
                streamAppName: profile.streamAppName,
                securityPinRequired: false,
                deviceKey: nil
            ))
        }

        unifiedDevices = list

        if let key = selectedDeviceKey, list.contains(where: { $0.uniqueKey == key }) {
            if let current = list.first(where: { $0.uniqueKey == key }) {
                activeStreamOptions = current.streamOptions
            }
        } else {
            selectedDeviceKey = list.first?.uniqueKey
            if let first = list.first {
                activeStreamOptions = first.streamOptions
            }
        }
    }

    public func selectDevice(_ key: String?) {
        selectedDeviceKey = key
        isRenamingSelectedDevice = false
        renameDeviceFeedback = nil
        if securityPinPromptDeviceKey != key {
            securityPinPromptDeviceKey = nil
            connectSecurityPinInput = ""
        }
        if let dev = selectedDevice {
            activeStreamOptions = dev.streamOptions
        }
    }

    // MARK: - Device CRUD & Inline Rename

    public func presentAddDeviceSheet() {
        editingManualDevice = nil
        isPresentingDeviceSheet = true
    }

    public func presentEditSelectedDeviceSheet() {
        guard let dev = selectedDevice, !dev.isCloudSynced, let profile = dev.manualProfile else {
            showBanner("云同步设备请使用「重命名」，地址由同步服务器自动维护。", tone: .neutral)
            return
        }
        editingManualDevice = profile
        isPresentingDeviceSheet = true
    }

    public func saveManualDevice(name: String, hostAddress: String, streamAppName: String) -> String? {
        do {
            let profile = try DeviceProfile.create(
                name: name,
                hostAddress: hostAddress,
                stream: activeStreamOptions,
                streamAppName: streamAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : streamAppName
            )

            if let original = editingManualDevice,
               let idx = settings.devices.firstIndex(of: original) {
                settings.devices[idx] = profile
            } else {
                settings.devices.removeAll { $0.hostAddress.caseInsensitiveCompare(profile.hostAddress) == .orderedSame && $0.name == profile.name }
                settings.devices.append(profile)
            }

            try settingsStore.save(settings)
            isPresentingDeviceSheet = false
            editingManualDevice = nil
            rebuildUnifiedDevices()
            selectDevice("local:\(profile.name):\(profile.hostAddress)")
            showBanner("已保存设备「\(profile.name)」。", tone: .ready)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func confirmDeleteDevice(_ item: UnifiedDeviceItem) async {
        pendingDeleteDevice = nil
        if isDeletingDevice { return }
        isDeletingDevice = true
        defer { isDeletingDevice = false }

        if item.isCloudSynced, let synced = item.syncedDevice {
            guard let acct = settings.account,
                  let token = SecretProtector.tryUnprotect(acct.protectedSessionToken), !token.isEmpty else {
                showBanner("当前未登录同步账号，无法删除云端设备。", tone: .warning)
                return
            }
            syncMutationVersion &+= 1
            do {
                let updatedDevices = try await syncApi.deleteDevice(
                    serverUrl: acct.serverUrl,
                    sessionToken: token,
                    deviceId: synced.id,
                    expectedThumbprint: acct.serverCertThumbprint,
                    allowTrustOnFirstUse: acct.serverCertThumbprint == nil
                )
                syncMutationVersion &+= 1
                if let updatedDevices {
                    syncedDevices = updatedDevices
                } else {
                    syncedDevices.removeAll {
                        $0.id == synced.id ||
                        $0.deviceKey.caseInsensitiveCompare(synced.deviceKey) == .orderedSame
                    }
                }
                settings.deviceAliases?.removeValue(forKey: synced.deviceKey)
                persistSettingsQuietly()
                rebuildUnifiedDevices()
                rebuildEasyTierPeerRows()
                showBanner("已从云端设备列表中移除「\(item.displayName)」。", tone: .ready)
            } catch let SyncApiError.apiError(statusCode, _, _) where statusCode == 404 {
                syncMutationVersion &+= 1
                syncedDevices.removeAll {
                    $0.id == synced.id ||
                    $0.deviceKey.caseInsensitiveCompare(synced.deviceKey) == .orderedSame
                }
                settings.deviceAliases?.removeValue(forKey: synced.deviceKey)
                persistSettingsQuietly()
                rebuildUnifiedDevices()
                rebuildEasyTierPeerRows()
                showBanner("「\(item.displayName)」已从云端移除。", tone: .ready)
            } catch {
                showBanner("移除云端设备失败：\(error.localizedDescription)", tone: .danger)
            }
        } else if let profile = item.manualProfile {
            settings.devices.removeAll { $0 == profile }
            persistSettingsQuietly()
            rebuildUnifiedDevices()
            rebuildEasyTierPeerRows()
            showBanner("已移除手动设备「\(item.displayName)」。", tone: .ready)
        }
    }

    public func beginRenameSelectedDevice() {
        guard let dev = selectedDevice else { return }
        renameDeviceInput = dev.displayName
        renameDeviceFeedback = nil
        isRenamingSelectedDevice = true
    }

    public func confirmRenameSelectedDevice() async {
        guard let dev = selectedDevice else { return }
        do {
            let normalized = try DeviceIdentityHelper.normalizeDeviceName(renameDeviceInput)
            if dev.isCloudSynced, let synced = dev.syncedDevice {
                if let acct = settings.account,
                   let token = SecretProtector.tryUnprotect(acct.protectedSessionToken), !token.isEmpty {
                    let updated = try await syncApi.renameDevice(
                        serverUrl: acct.serverUrl,
                        sessionToken: token,
                        deviceId: synced.id,
                        newName: normalized,
                        expectedThumbprint: acct.serverCertThumbprint,
                        allowTrustOnFirstUse: acct.serverCertThumbprint == nil
                    )
                    if let idx = syncedDevices.firstIndex(where: { $0.id == updated.id }) {
                        syncedDevices[idx] = updated
                    }
                }
                var aliases = settings.deviceAliases ?? [:]
                aliases[synced.deviceKey] = normalized
                settings.deviceAliases = aliases
                persistSettingsQuietly()
                isRenamingSelectedDevice = false
                rebuildUnifiedDevices()
                showBanner("设备名称已更新为「\(normalized)」。", tone: .ready)
            } else if let profile = dev.manualProfile,
                      let idx = settings.devices.firstIndex(of: profile) {
                let updated = try DeviceProfile.create(
                    name: normalized,
                    hostAddress: profile.hostAddress,
                    stream: profile.stream,
                    streamAppName: profile.streamAppName
                )
                settings.devices[idx] = updated
                try settingsStore.save(settings)
                isRenamingSelectedDevice = false
                rebuildUnifiedDevices()
                selectDevice("local:\(updated.name):\(updated.hostAddress)")
                showBanner("设备名称已更新为「\(normalized)」。", tone: .ready)
            }
        } catch {
            renameDeviceFeedback = error.localizedDescription
        }
    }

    // MARK: - Stream Options Persistence

    public func applyStreamPreset(_ preset: StreamQualityPreset) {
        if preset == .custom {
            var copy = activeStreamOptions
            copy.preset = .custom
            updateActiveStreamOptions(copy)
        } else {
            updateActiveStreamOptions(StreamOptions.fromPreset(preset))
        }
    }

    public func updateActiveStreamOptions(_ newOptions: StreamOptions) {
        let normalized = StreamOptions.normalize(newOptions)
        activeStreamOptions = normalized
        settings.defaultStream = normalized
        if let dev = selectedDevice, !dev.isCloudSynced, let profile = dev.manualProfile,
           let idx = settings.devices.firstIndex(of: profile),
           let updated = try? DeviceProfile.create(
               name: profile.name,
               hostAddress: profile.hostAddress,
               stream: normalized,
               streamAppName: profile.streamAppName
           ) {
            settings.devices[idx] = updated
        }
        persistSettingsQuietly()
        rebuildUnifiedDevices()
    }

    // MARK: - Connect & Pair Workflows

    public func connectSelectedDevice(securityPin: String? = nil) async {
        guard let dev = selectedDevice else { return }
        if isConnectingOrPairing { return }

        if dev.isCloudSynced, let synced = dev.syncedDevice {
            let lockStatus = RemoteControlLockPolicy.parseStatus(synced.remoteControlState)
            let isMine = synced.controlledByDeviceKey?.caseInsensitiveCompare(localDeviceKey) == .orderedSame
            let check = RemoteControlLockPolicy.canInitiateConnection(targetStatus: lockStatus, isControlledByLocal: isMine)
            if !check.allowed {
                showBanner(check.blockReason ?? "目标设备当前不可连接。", tone: .warning)
                return
            }
        }

        isConnectingOrPairing = true
        defer { isConnectingOrPairing = false }

        var targetHost = dev.primaryHost
        var linkHint = dev.linkBadgeText
        var peerContext: AgentPeerSessionContext? = nil
        var lockContext: RemoteSessionLockContext? = nil

        if dev.isCloudSynced, let synced = dev.syncedDevice, let acct = settings.account, let mesh = acct.meshConfig {
            let agentPort = synced.agentPort > 0 ? synced.agentPort : AgentIpcConstants.defaultAgentPort
            let resolution = await TargetHostResolver.resolve(
                synced: synced,
                easyTierPeers: easyTierStatus.peers,
                agentPort: agentPort,
                agentAuthKey: mesh.agentAuthKey,
                peerClient: peerClient
            )

            if resolution.succeeded, let resolved = resolution.resolvedHost {
                if let peerInfo = resolution.peerInfo {
                    if peerInfo.isBeingControlled {
                        let by = peerInfo.controlledByName ?? "其他设备"
                        showBanner("「\(dev.displayName)」正被「\(by)」远控中，暂不可连接。", tone: .warning)
                        return
                    }
                    if peerInfo.isControllingOther {
                        showBanner("「\(dev.displayName)」当前正在远控其他设备，期间不可被远控。", tone: .warning)
                        return
                    }
                }
                targetHost = resolved
                linkHint = resolution.usedLanFallback ? "局域网直连" : dev.linkBadgeText
            } else {
                showBanner(resolution.failureMessage ?? "无法探测到目标设备「\(dev.displayName)」的控制通道，尝试直接连接 \(targetHost)…", tone: .warning)
            }

            if !mesh.agentAuthKey.isEmpty {
                peerContext = AgentPeerSessionContext(agentPort: agentPort, agentAuthKey: mesh.agentAuthKey)
            }

            let sessionToken = SecretProtector.tryUnprotect(acct.protectedSessionToken)
            lockContext = RemoteSessionLockContext(
                localDeviceKey: localDeviceKey,
                localDeviceName: localDisplayName,
                targetDeviceKey: synced.deviceKey,
                syncServerUrl: acct.serverUrl,
                syncSessionToken: sessionToken,
                syncServerCertThumbprint: acct.serverCertThumbprint,
                onSyncedDevicesUpdated: { [weak self] devices in
                    Task { @MainActor [weak self] in
                        self?.syncedDevices = devices
                        self?.rebuildUnifiedDevices()
                    }
                }
            )

            // Pre-flight check for Security PIN / auto-pair if peer channel is reachable
            if let peerCtx = peerContext, resolution.succeeded {
                let gsClient = makeGameStreamClient()
                let info = try? await gsClient.getServerInfo(host: targetHost)
                if info?.pairStatus != 1 {
                    let pairResult = await autoPairOrchestrator.nativeAutoPair(
                        gsClient: gsClient,
                        targetHost: targetHost,
                        agentPort: peerCtx.agentPort,
                        agentAuthKey: peerCtx.agentAuthKey,
                        clientName: localDisplayName,
                        securityPin: securityPin
                    )
                    switch pairResult.status {
                    case .needSecurityPin, .invalidSecurityPin:
                        securityPinPromptDeviceKey = dev.uniqueKey
                        securityPinPromptHint = pairResult.message
                        showBanner(pairResult.message, tone: .warning)
                        return
                    case .failed:
                        showBanner("自动配对提示：\(pairResult.message)", tone: .warning)
                    case .succeeded:
                        securityPinPromptDeviceKey = nil
                        connectSecurityPinInput = ""
                        showBanner("已完成「\(dev.displayName)」免 PIN 自动安全配对。", tone: .ready)
                    }
                }
            }
        }

        securityPinPromptDeviceKey = nil
        connectSecurityPinInput = ""

        let deviceProfile = dev.toDeviceProfile(overrideHost: targetHost)
        let sessionKey = "\(dev.uniqueKey)::\(targetHost)"
        if let existing = activeSessionControllers[sessionKey] {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }

        let controller = RemoteSessionWindowController(
            device: deviceProfile,
            targetHost: targetHost,
            linkHint: linkHint,
            peerContext: peerContext,
            lockContext: lockContext,
            autoMatchResolution: settings.autoMatchResolution,
            autoSyncClipboard: settings.autoSyncClipboard,
            onStreamOptionsChanged: { [weak self] updatedOptions in
                Task { @MainActor [weak self] in
                    self?.updateActiveStreamOptions(updatedOptions)
                }
            },
            onSessionPrefsChanged: { [weak self] autoMatch, autoClip in
                Task { @MainActor [weak self] in
                    self?.settings.autoMatchResolution = autoMatch
                    self?.settings.autoSyncClipboard = autoClip
                    self?.persistSettingsQuietly()
                }
            },
            onClosed: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.activeSessionControllers.removeValue(forKey: sessionKey)
                    let stillControlling = !(self?.activeSessionControllers.isEmpty ?? true)
                    await self?.updateLocalControllingStateSerialized(
                        isControlling: stillControlling,
                        sessionId: self?.activeSessionControllers.values.first?.sessionId
                    )
                }
            }
        )

        activeSessionControllers[sessionKey] = controller
        await updateLocalControllingStateSerialized(isControlling: true, sessionId: controller.sessionId)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func pairSelectedDevice() async {
        guard let dev = selectedDevice else { return }
        if isConnectingOrPairing { return }
        isConnectingOrPairing = true
        defer { isConnectingOrPairing = false }

        let gsClient = makeGameStreamClient()
        let host = dev.primaryHost

        // Try silent auto-pair first for cloud devices
        if dev.isCloudSynced, let synced = dev.syncedDevice, let mesh = settings.account?.meshConfig, !mesh.agentAuthKey.isEmpty {
            let port = synced.agentPort > 0 ? synced.agentPort : AgentIpcConstants.defaultAgentPort
            let resolution = await TargetHostResolver.resolve(
                synced: synced,
                easyTierPeers: easyTierStatus.peers,
                agentPort: port,
                agentAuthKey: mesh.agentAuthKey,
                peerClient: peerClient
            )
            let resolvedHost = resolution.resolvedHost ?? host
            let result = await autoPairOrchestrator.nativeAutoPair(
                gsClient: gsClient,
                targetHost: resolvedHost,
                agentPort: port,
                agentAuthKey: mesh.agentAuthKey,
                clientName: localDisplayName,
                securityPin: connectSecurityPinInput.isEmpty ? nil : connectSecurityPinInput
            )
            switch result.status {
            case .succeeded:
                showBanner("「\(dev.displayName)」自动安全配对成功！", tone: .ready)
                return
            case .needSecurityPin, .invalidSecurityPin:
                securityPinPromptDeviceKey = dev.uniqueKey
                securityPinPromptHint = result.message
                showBanner(result.message, tone: .warning)
                return
            case .failed:
                break // Fall through to manual 4-digit PIN pairing
            }
        }

        // Manual 4-digit PIN pairing
        let pin = String(format: "%04d", Int.random(in: 0..<10_000))
        manualPairPin = pin
        manualPairDeviceName = dev.displayName
        showBanner("请在目标主机「\(dev.displayName)」输入 4 位配对 PIN：\(pin)", tone: .accent)

        do {
            let (ok, message) = try await gsClient.pairWithPin(host: host, pin: pin)
            manualPairPin = nil
            manualPairDeviceName = nil
            showBanner(message, tone: ok ? .ready : .warning)
        } catch {
            manualPairPin = nil
            manualPairDeviceName = nil
            showBanner("配对失败：\(error.localizedDescription)", tone: .danger)
        }
    }

    // MARK: - Account Sync & EasyTier

    public func submitSyncAuth() async {
        if isAuthBusy { return }
        let serverUrl = syncServerUrlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = syncUsernameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = syncPasswordInput
        let inviteCode = syncInviteCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !serverUrl.isEmpty, !username.isEmpty, !password.isEmpty else {
            syncAccountFeedback = "请填写同步服务器地址、用户名和密码。"
            syncAccountFeedbackIsError = true
            return
        }
        if isRegisterMode && inviteCode.isEmpty {
            syncAccountFeedback = "注册账号时请填写管理员提供的邀请码。"
            syncAccountFeedbackIsError = true
            return
        }

        isAuthBusy = true
        syncAccountFeedback = nil
        syncAccountFeedbackIsError = false
        defer { isAuthBusy = false }

        do {
            let normalizedUrl = try SyncApiClient.normalizeServerUrl(serverUrl)
            let existingThumbprint = (settings.account?.serverUrl.caseInsensitiveCompare(normalizedUrl) == .orderedSame)
                ? settings.account?.serverCertThumbprint
                : nil

            let authResult: SyncAuthResult
            if isRegisterMode {
                authResult = try await syncApi.register(
                    serverUrl: normalizedUrl,
                    username: username,
                    password: password,
                    inviteCode: inviteCode,
                    expectedThumbprint: existingThumbprint,
                    allowTrustOnFirstUse: existingThumbprint == nil
                )
            } else {
                authResult = try await syncApi.login(
                    serverUrl: normalizedUrl,
                    username: username,
                    password: password,
                    expectedThumbprint: existingThumbprint,
                    allowTrustOnFirstUse: existingThumbprint == nil
                )
            }

            let protectedToken = try SecretProtector.protectCurrentUser(authResult.token)
            let thumbprint = authResult.observedCertThumbprint ?? existingThumbprint
            settings.account = AccountSettings(
                serverUrl: normalizedUrl,
                serverCertThumbprint: thumbprint,
                userId: authResult.user.id,
                username: authResult.user.username,
                protectedSessionToken: protectedToken,
                meshConfig: authResult.meshConfig,
                assignedVirtualIpv4: settings.account?.assignedVirtualIpv4,
                autoSyncEnabled: true
            )

            // Apply synced EasyTier mesh config automatically
            let existingAutoStart = settings.easyTier?.autoStartWithApp ?? true
            settings.easyTier = EasyTierConfig(
                enabled: true,
                networkName: authResult.meshConfig.networkName,
                networkSecret: authResult.meshConfig.networkSecret,
                virtualIpv4: settings.account?.assignedVirtualIpv4,
                autoAssignIpv4: settings.account?.assignedVirtualIpv4 == nil,
                peerUrl: authResult.meshConfig.peerUrl,
                fallbackPeerUrl: authResult.meshConfig.fallbackWsUrl,
                enableRelayFallback: true,
                autoStartWithApp: existingAutoStart
            )
            syncPasswordInput = ""
            syncInviteCodeInput = ""
            showResetTlsTrustButton = (thumbprint?.isEmpty == false)
            syncManualEasyTierFieldsFromSettings()
            try settingsStore.save(settings)

            await performCloudCheckin(silent: false)
            await pushConfigToDaemonIfRunning()
            await startEasyTier(silent: true)

            syncAccountFeedback = "已登录账号「\(authResult.user.username)」，自动同步与虚拟组网已配置完成。"
            syncAccountFeedbackIsError = false
            showBanner("账号「\(authResult.user.username)」登录并同步成功。", tone: .ready)
        } catch let err as SyncApiError {
            if case .certificateMismatch = err {
                showResetTlsTrustButton = true
            }
            syncAccountFeedback = err.localizedDescription
            syncAccountFeedbackIsError = true
        } catch {
            syncAccountFeedback = error.localizedDescription
            syncAccountFeedbackIsError = true
        }
    }

    public func resetTlsTrust() {
        settings.account?.serverCertThumbprint = nil
        showResetTlsTrustButton = false
        persistSettingsQuietly()
        syncAccountFeedback = "已清空本地保存的服务器 TLS 指纹信任，下次登录将重新信任新证书。"
        syncAccountFeedbackIsError = false
    }

    public func syncNow() async {
        if hasUnreadableLegacySession {
            syncAccountFeedback = "登录凭据已升级为本地无钥匙串加密存储，请重新输入密码登录以同步在线设备。"
            syncAccountFeedbackIsError = true
            showBanner("本地登录凭据已升级，请重新输入密码登录。", tone: .warning)
            return
        }
        await performCloudCheckin(silent: false)
        await refreshEasyTierStatus()
    }

    public func performCloudCheckin(silent: Bool) async {
        guard let acct = settings.account else {
            return
        }
        guard let token = SecretProtector.tryUnprotect(acct.protectedSessionToken), !token.isEmpty else {
            if hasUnreadableLegacySession {
                syncAccountFeedback = "登录凭据已升级为本地无钥匙串加密存储，请重新输入密码登录以同步在线设备。"
                syncAccountFeedbackIsError = true
                if !silent {
                    showBanner("本地登录凭据已升级，请前往「网络节点」重新输入密码登录。", tone: .warning)
                }
            }
            return
        }

        if isSyncingDevices { return }
        isSyncingDevices = true
        let startMutationVersion = syncMutationVersion
        defer { isSyncingDevices = false }

        let req = SyncCheckinRequest(
            deviceKey: localDeviceKey,
            name: localDisplayName,
            hostname: localNetworkInfo.hostName,
            lanIpv4: localNetworkInfo.ipv4Addresses.first,
            lanIpv6: localNetworkInfo.ipv6Addresses.first,
            sunshineReady: sunshineRunning || (daemonStatus?.sunshineManagedReady ?? false),
            sunshinePort: SunshineManager.defaultStreamPort,
            agentPort: AgentIpcConstants.defaultAgentPort,
            securityPinRequired: securityPinRequired,
            gpuEncoder: gpuEncoders.first?.encoderName,
            osVersion: AgentIpcConstants.getOsVersionDisplay(),
            controllable: true,
            deviceRole: "host"
        )

        do {
            let result = try await syncApi.checkinDevice(
                serverUrl: acct.serverUrl,
                sessionToken: token,
                requestBody: req,
                expectedThumbprint: acct.serverCertThumbprint,
                allowTrustOnFirstUse: acct.serverCertThumbprint == nil
            )
            if syncMutationVersion == startMutationVersion {
                syncedDevices = result.devices
            }
            if !result.device.virtualIpv4.isEmpty {
                settings.account?.assignedVirtualIpv4 = result.device.virtualIpv4
                if var et = settings.easyTier {
                    et.virtualIpv4 = "\(result.device.virtualIpv4)/24"
                    et.autoAssignIpv4 = false
                    settings.easyTier = et
                    syncManualEasyTierFieldsFromSettings()
                }
            }
            if let obs = result.observedCertThumbprint, settings.account?.serverCertThumbprint == nil {
                settings.account?.serverCertThumbprint = obs
            }
            persistSettingsQuietly()
            rebuildUnifiedDevices()
            rebuildEasyTierPeerRows()

            let remoteCount = remoteSyncedDevices.count
            let onlineCount = onlineRemoteDeviceCount
            if !silent {
                syncAccountFeedback = "同步成功：本机虚拟 IP \(result.device.virtualIpv4)，共发现 \(remoteCount) 台远程设备（\(onlineCount) 台在线）。"
                syncAccountFeedbackIsError = false
                showBanner("设备列表同步完成：\(onlineCount) 台在线 / 共 \(remoteCount) 台远程设备。", tone: .ready)
            }
        } catch let err as SyncApiError {
            switch err {
            case .certificateMismatch:
                showResetTlsTrustButton = true
            case .apiError(let statusCode, _, _) where statusCode == 401:
                settings.account?.protectedSessionToken = ""
                syncedDevices = []
                persistSettingsQuietly()
                rebuildUnifiedDevices()
                syncAccountFeedback = "账号登录状态已过期，请重新输入密码登录。"
                syncAccountFeedbackIsError = true
                showBanner("账号会话已过期，请前往「网络节点」重新登录。", tone: .warning)
                return
            default:
                break
            }
            if !silent {
                syncAccountFeedback = "同步失败：\(err.localizedDescription)"
                syncAccountFeedbackIsError = true
                showBanner("同步失败：\(err.localizedDescription)", tone: .danger)
            }
        } catch {
            if !silent {
                syncAccountFeedback = "同步失败：\(error.localizedDescription)"
                syncAccountFeedbackIsError = true
                showBanner("同步失败：\(error.localizedDescription)", tone: .danger)
            }
        }
    }

    public func logoutAccount() async {
        if let acct = settings.account,
           let token = SecretProtector.tryUnprotect(acct.protectedSessionToken), !token.isEmpty {
            try? await syncApi.logout(
                serverUrl: acct.serverUrl,
                sessionToken: token,
                expectedThumbprint: acct.serverCertThumbprint
            )
        }
        let preservedUrl = settings.account?.serverUrl ?? ""
        settings.account = nil
        syncedDevices = []
        syncServerUrlInput = preservedUrl
        syncAccountFeedback = "已退出同步账号。"
        syncAccountFeedbackIsError = false
        persistSettingsQuietly()
        await pushConfigToDaemonIfRunning()
        rebuildUnifiedDevices()
        rebuildEasyTierPeerRows()
        showBanner("已退出同步账号。", tone: .neutral)
    }

    public func startEasyTier(silent: Bool = false) async {
        if let daemon = daemonStatus, daemon.serviceRunning {
            await pushConfigToDaemonIfRunning()
            let res = await agentIpc.startEasyTier()
            if let s = res.status { daemonStatus = s }
            await refreshEasyTierStatus()
            if !silent {
                showBanner(res.ok ? "已通过守护服务启动 EasyTier 虚拟组网。" : (res.error ?? "启动 EasyTier 失败。"), tone: res.ok ? .ready : .warning)
            }
            return
        }

        guard let corePath = easyTierEngineStatus.executablePath else {
            if !silent { showBanner("尚未安装 EasyTier 引擎，请前往「引擎与设置」一键安装。", tone: .warning) }
            return
        }
        guard let config = settings.easyTier, !config.networkName.isEmpty, !config.networkSecret.isEmpty else {
            if !silent { showBanner("请先登录账号同步或在下方展开填写手动组网参数。", tone: .warning) }
            return
        }

        do {
            _ = try EasyTierManager.startMesh(coreExecutable: corePath, config: config)
            try? await Task.sleep(nanoseconds: 600_000_000)
            await refreshEasyTierStatus()
            if !silent {
                let msg = easyTierStatus.needsElevationWarning
                    ? "EasyTier 已启动，但 macOS 创建 utun 虚拟网卡需管理员权限，建议在「本机被控」启用系统守护服务。"
                    : "EasyTier 虚拟组网已启动。"
                showBanner(msg, tone: easyTierStatus.needsElevationWarning ? .warning : .ready)
            }
        } catch {
            if !silent { showBanner("启动 EasyTier 失败：\(error.localizedDescription)", tone: .danger) }
        }
    }

    public func stopEasyTier() async {
        if let daemon = daemonStatus, daemon.serviceRunning {
            let res = await agentIpc.stopEasyTier()
            if let s = res.status { daemonStatus = s }
            await refreshEasyTierStatus()
            showBanner(res.ok ? "已停止 EasyTier 虚拟组网。" : (res.error ?? "停止失败。"), tone: res.ok ? .neutral : .warning)
            return
        }
        _ = await Task.detached { EasyTierManager.stopMesh() }.value
        await refreshEasyTierStatus()
        showBanner("已停止本地 EasyTier 进程。", tone: .neutral)
    }

    public func saveManualEasyTierConfig() async {
        let draft = EasyTierConfig(
            enabled: true,
            networkName: manualEasyTierNetworkName.trimmingCharacters(in: .whitespacesAndNewlines),
            networkSecret: manualEasyTierSecret.trimmingCharacters(in: .whitespacesAndNewlines),
            virtualIpv4: manualEasyTierAutoAssign ? nil : manualEasyTierVirtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines),
            autoAssignIpv4: manualEasyTierAutoAssign,
            peerUrl: manualEasyTierPeerUrl.trimmingCharacters(in: .whitespacesAndNewlines),
            fallbackPeerUrl: settings.easyTier?.fallbackPeerUrl,
            enableRelayFallback: true,
            autoStartWithApp: manualEasyTierAutoStart
        )
        do {
            let validated = try EasyTierConfig.validate(draft)
            settings.easyTier = validated
            try settingsStore.save(settings)
            await pushConfigToDaemonIfRunning()
            easyTierFeedback = "组网参数已保存。"
            showBanner("EasyTier 组网配置已保存。", tone: .ready)
        } catch {
            easyTierFeedback = error.localizedDescription
        }
    }

    public func addPeerAsDevice(_ row: EasyTierPeerRow) {
        let host = row.peer.virtualIpv4.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return }
        let name = row.peer.hostname.isEmpty ? "节点 \(host)" : String(row.peer.hostname.prefix(40))
        do {
            let profile = try DeviceProfile.create(name: name, hostAddress: host, stream: activeStreamOptions)
            settings.devices.append(profile)
            try settingsStore.save(settings)
            rebuildUnifiedDevices()
            rebuildEasyTierPeerRows()
            showBanner("已将节点「\(name)」(\(host)) 添加至我的设备。", tone: .ready)
        } catch {
            showBanner("添加节点失败：\(error.localizedDescription)", tone: .danger)
        }
    }

    public func locateExistingPeerDevice(_ row: EasyTierPeerRow) {
        if let key = row.classification.existingDeviceUniqueKey {
            selectedTab = .remote
            selectDevice(key)
        }
    }

    private func rebuildEasyTierPeerRows() {
        let localV4 = effectiveLocalVirtualIpv4
        let assignedV4 = settings.account?.assignedVirtualIpv4
        let localHost = localNetworkInfo.hostName

        easyTierPeerRows = easyTierStatus.peers.enumerated().map { idx, peer in
            let isSelf = DeviceIdentityHelper.isLocalPeer(
                peer,
                localVirtualIpv4: localV4,
                assignedVirtualIpv4: assignedV4,
                localHostName: localHost
            )
            let cls = DeviceIdentityHelper.classifyPeer(
                peer,
                isSelf: isSelf,
                syncedDevices: syncedDevices,
                localDevices: settings.devices
            )
            let (badgeText, tone): (String, RDStatusBadge.Tone) = {
                if isSelf { return (EasyTierManager.connectionTypeSelf, .accent) }
                if peer.connectionType == EasyTierManager.connectionTypeP2P { return (EasyTierManager.connectionTypeP2P, .ready) }
                if peer.connectionType == EasyTierManager.connectionTypeRelay { return (EasyTierManager.connectionTypeRelay, .warning) }
                return (peer.connectionType.isEmpty ? EasyTierManager.connectionTypeUnknown : peer.connectionType, .neutral)
            }()
            let latText = peer.latencyMs.map { String(format: "%.1f ms", $0) } ?? "--"
            let protoText = peer.protocolName.isEmpty ? (isSelf ? "local" : "--") : peer.protocolName
            let displayHost = peer.hostname.isEmpty ? (isSelf ? localDisplayName : "未命名节点") : peer.hostname
            let displayIp = peer.virtualIpv4.isEmpty ? "等待分配 IP" : peer.virtualIpv4

            return EasyTierPeerRow(
                id: "\(idx)-\(peer.hostname)-\(peer.virtualIpv4)",
                peer: peer,
                isSelf: isSelf,
                classification: cls,
                displayHostname: displayHost,
                displayVirtualIpv4: displayIp,
                connectionBadgeText: badgeText,
                connectionBadgeTone: tone,
                latencyText: latText,
                protocolText: protoText
            )
        }
    }

    private func syncManualEasyTierFieldsFromSettings() {
        let et = settings.easyTier ?? EasyTierConfig()
        manualEasyTierPeerUrl = et.peerUrl
        manualEasyTierNetworkName = et.networkName
        manualEasyTierSecret = et.networkSecret
        manualEasyTierVirtualIpv4 = et.virtualIpv4 ?? ""
        manualEasyTierAutoAssign = et.autoAssignIpv4
        manualEasyTierAutoStart = et.autoStartWithApp
    }

    // MARK: - Host Control Actions

    public func openPrivacySettings(_ pane: String) {
        if pane == "Privacy_ScreenCapture" {
            _ = CGRequestScreenCaptureAccess()
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    public func toggleHostMode(_ enabled: Bool) async {
        guard !isHostModeBusy else { return }
        guard enabled != settings.hostModeEnabled || enabled != hostModeEnabled else { return }
        isHostModeBusy = true
        defer { isHostModeBusy = false }

        hostModeEnabled = enabled
        settings.hostModeEnabled = enabled
        persistSettingsQuietly()
        await pushConfigToDaemonIfRunning()
        if daemonStatus?.serviceRunning == true {
            let res = enabled ? await agentIpc.startSunshine() : await agentIpc.stopSunshine()
            if let s = res.status { daemonStatus = s }
            await refreshDaemonAndHostStatus()
            showBanner(enabled ? "已开启允许本机被控。" : "已关闭本机被控模式。", tone: enabled ? .ready : .neutral)
        } else {
            if enabled {
                await startSunshine()
            } else {
                await stopSunshine()
            }
        }
    }

    public func startSunshine() async {
        guard !isSunshineActionBusy else { return }
        isSunshineActionBusy = true
        defer { isSunshineActionBusy = false }

        if daemonStatus?.serviceRunning == true {
            let res = await agentIpc.startSunshine()
            if let s = res.status { daemonStatus = s }
            await refreshDaemonAndHostStatus()
            showBanner(res.ok ? "Sunshine 宿主服务已启动。" : (res.error ?? "启动 Sunshine 失败。"), tone: res.ok ? .ready : .warning)
            return
        }
        let alreadyRunning = await Task.detached { SunshineManager.isSunshineRunning() }.value
        if alreadyRunning {
            sunshineRunning = true
            showBanner("Sunshine 宿主已在运行中，已复用当前实例。", tone: .ready)
            return
        }
        guard let exe = sunshineExecutablePath else {
            showBanner("尚未安装 Sunshine，请前往「引擎与设置」安装或指定路径。", tone: .warning)
            return
        }
        do {
            _ = try SunshineManager.startSunshineHost(sunshineExecutable: exe)
            try? await Task.sleep(nanoseconds: 400_000_000)
            await refreshDaemonAndHostStatus()
            showBanner("已启动本地 Sunshine 宿主。", tone: .ready)
        } catch {
            showBanner("启动 Sunshine 失败：\(error.localizedDescription)", tone: .danger)
        }
    }

    public func stopSunshine() async {
        guard !isSunshineActionBusy else { return }
        isSunshineActionBusy = true
        defer { isSunshineActionBusy = false }

        if daemonStatus?.serviceRunning == true {
            let res = await agentIpc.stopSunshine()
            if let s = res.status { daemonStatus = s }
            await refreshDaemonAndHostStatus()
            showBanner(res.ok ? "已停止 Sunshine 宿主服务。" : (res.error ?? "停止 Sunshine 失败。"), tone: res.ok ? .neutral : .warning)
            return
        }
        _ = await Task.detached { SunshineManager.stopSunshineHost() }.value
        await refreshDaemonAndHostStatus()
        showBanner("已停止本地 Sunshine 进程。", tone: .neutral)
    }

    public func openSunshineWebUI() {
        if let url = URL(string: SunshineManager.webUiUrl) {
            NSWorkspace.shared.open(url)
        }
    }

    public func copySunshineCredentials() async {
        if let creds = await agentIpc.tryGetSunshineCredentials() {
            copyToPasteboard(creds.password)
            showBanner("已复制 Sunshine 托管面板密码（用户名：\(creds.username)）。", tone: .ready)
        } else {
            showBanner("后台守护服务未运行或尚未托管 Sunshine 凭据，请在启用守护服务后重试。", tone: .warning)
        }
    }

    public func resetHostSessionLocks() async {
        if daemonStatus?.serviceRunning == true {
            let ok = await agentIpc.tryResetSessionLocks()
            await refreshDaemonAndHostStatus()
            if isLoggedIn {
                await performCloudCheckin(silent: true)
            }
            showBanner(
                ok ? "已强制重置本机远控状态，并恢复显示器原分辨率与防窥屏。" : "重置本机远控状态失败，请检查后台守护服务。",
                tone: ok ? .ready : .warning
            )
        } else {
            await updateLocalControllingStateSerialized(isControlling: false, sessionId: nil)
            showBanner("后台守护服务未运行；如同步列表仍显示占用，将在 45 秒租约到期后自动恢复空闲。", tone: .neutral)
        }
    }

    public func toggleHostSecurityPin(_ required: Bool) async {
        securityPinRequired = required
        settings.securityPinRequired = required
        persistSettingsQuietly()
        if !required {
            if daemonStatus?.serviceRunning == true {
                _ = await agentIpc.setSecurityPin(required: false, newPin: nil)
            }
            showBanner("已关闭本机独立安全密码验证。", tone: .neutral)
        } else if settings.securityPinHash == nil {
            showBanner("请在下方设置 4 位及以上独立安全密码并点击保存。", tone: .accent)
        } else if daemonStatus?.serviceRunning == true {
            _ = await agentIpc.setSecurityPin(required: true, newPin: nil)
        }
    }

    public func saveHostSecurityPin() async {
        let pin = hostSecurityPinInput
        do {
            let (salt, hash) = try SecurityPinHasher.hashPin(pin)
            settings.securityPinRequired = true
            settings.securityPinSalt = salt
            settings.securityPinHash = hash
            securityPinRequired = true
            try settingsStore.save(settings)
            if daemonStatus?.serviceRunning == true {
                let res = await agentIpc.setSecurityPin(required: true, newPin: pin)
                if let s = res.status { daemonStatus = s }
            }
            hostSecurityPinInput = ""
            showBanner("本机独立安全密码已加密保存。", tone: .ready)
        } catch {
            showBanner("保存安全密码失败：\(error.localizedDescription)", tone: .danger)
        }
    }

    public func submitHostQuickPin() async {
        let pin = hostQuickPinInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pin.count == 4, pin.allSatisfy({ $0.isNumber }) else {
            showBanner("请输入 4 位数字配对 PIN 码。", tone: .warning)
            return
        }
        if daemonStatus?.serviceRunning == true {
            let (ok, message) = await agentIpc.submitLocalPin(pin: pin, clientName: "LAN-Client")
            if ok { hostQuickPinInput = "" }
            showBanner(message, tone: ok ? .ready : .warning)
        } else {
            showBanner("后台守护服务未运行，请启动守护服务或在 Sunshine WebUI 中输入 PIN 码。", tone: .warning)
        }
    }

    public func beginLocalHostRename() {
        localHostRenameInput = localDisplayName
        isRenamingLocalHost = true
    }

    public func confirmLocalHostRename() async {
        do {
            let name = try DeviceIdentityHelper.normalizeDeviceName(localHostRenameInput)
            settings.localDeviceName = name
            try settingsStore.save(settings)
            isRenamingLocalHost = false
            await pushConfigToDaemonIfRunning()
            if isLoggedIn {
                await performCloudCheckin(silent: true)
            }
            showBanner("本机显示名称已更新为「\(name)」。", tone: .ready)
        } catch {
            showBanner(error.localizedDescription, tone: .warning)
        }
    }

    public func startOrStopDaemonService(installIfNeeded: Bool = false) async {
        if isDaemonActionBusy { return }
        isDaemonActionBusy = true
        defer { isDaemonActionBusy = false }

        if daemonStatus?.serviceRunning == true && !installIfNeeded {
            let stopped = await agentIpc.tryRequestServiceStop()
            try? await Task.sleep(nanoseconds: 500_000_000)
            await refreshDaemonAndHostStatus()
            showBanner(stopped ? "已向后台守护服务发送停止指令。" : "停止守护服务失败，请检查系统服务权限。", tone: stopped ? .neutral : .warning)
            return
        }

        guard let agentBinary = Self.locateAgentExecutable() else {
            showBanner("未找到 remotedesk-agent 可执行文件，请先编译或安装完整 macOS 应用包。", tone: .warning)
            return
        }

        if installIfNeeded {
            // Invoke `remotedesk-agent service install` to install LaunchDaemon + Aqua LaunchAgent
            let result = await Task.detached { () -> (Int32, String) in
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: agentBinary)
                proc.arguments = ["service", "install"]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    return (proc.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines))
                } catch {
                    return (-1, error.localizedDescription)
                }
            }.value
            try? await Task.sleep(nanoseconds: 600_000_000)
            await refreshDaemonAndHostStatus()
            if result.0 == 0 {
                await pushConfigToDaemonIfRunning()
                showBanner(result.1.isEmpty ? "已安装并启动 remotedesk-agent 后台守护服务。" : result.1, tone: .ready)
            } else {
                showBanner("安装后台服务返回提示：\(result.1.isEmpty ? "退出码 \(result.0)" : result.1)", tone: .warning)
            }
        } else {
            // Launch user-level background daemon process directly
            do {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: agentBinary)
                proc.arguments = ["--daemon"]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try proc.run()
                try? await Task.sleep(nanoseconds: 700_000_000)
                await refreshDaemonAndHostStatus()
                await pushConfigToDaemonIfRunning()
                showBanner(daemonStatus?.serviceRunning == true ? "后台守护服务已启动。" : "已拉起守护服务，正在等待 IPC 就绪…", tone: .ready)
            } catch {
                showBanner("启动 remotedesk-agent 失败：\(error.localizedDescription)", tone: .danger)
            }
        }
    }

    // MARK: - Engines & Settings Actions

    public func installEngineFromGitHub(_ kind: EngineKind) async {
        engineProgress[kind] = EngineCardProgressState(isInstalling: true, stage: "正在准备下载…", percentage: nil)
        let mirror = settings.downloadMirrorPrefix
        do {
            let status = try await engineManager.installFromGitHub(kind, mirrorPrefix: mirror) { [weak self] prog in
                Task { @MainActor [weak self] in
                    self?.engineProgress[kind] = EngineCardProgressState(
                        isInstalling: true,
                        stage: prog.stage,
                        percentage: prog.percentage
                    )
                }
            }
            engineProgress[kind] = EngineCardProgressState(isInstalling: false, stage: "", percentage: nil)
            applyEngineStatus(status)
            await pushConfigToDaemonIfRunning()
            showBanner("\(status.descriptor.displayName) 安装完成！", tone: .ready)
        } catch {
            engineProgress[kind] = EngineCardProgressState(isInstalling: false, stage: "", percentage: nil)
            showBanner("安装失败：\(error.localizedDescription)", tone: .danger)
        }
    }

    public func importEngineFromLocalFile(_ kind: EngineKind) {
        let panel = NSOpenPanel()
        panel.title = "选择本地 \(kind.rawValue) 安装包或可执行文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            engineProgress[kind] = EngineCardProgressState(isInstalling: true, stage: "正在导入本地包…", percentage: 10)
            do {
                let status = try await engineManager.installFromLocalFile(kind, localURL: url) { [weak self] prog in
                    Task { @MainActor [weak self] in
                        self?.engineProgress[kind] = EngineCardProgressState(
                            isInstalling: true,
                            stage: prog.stage,
                            percentage: prog.percentage
                        )
                    }
                }
                engineProgress[kind] = EngineCardProgressState(isInstalling: false, stage: "", percentage: nil)
                applyEngineStatus(status)
                await pushConfigToDaemonIfRunning()
                showBanner("\(status.descriptor.displayName) 本地导入成功！", tone: .ready)
            } catch {
                engineProgress[kind] = EngineCardProgressState(isInstalling: false, stage: "", percentage: nil)
                showBanner("导入失败：\(error.localizedDescription)", tone: .danger)
            }
        }
    }

    public func selectCustomEngineExecutable(_ kind: EngineKind) {
        let panel = NSOpenPanel()
        panel.title = "指定 \(kind.rawValue) 可执行文件路径"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        switch kind {
        case .sunshine:
            settings.sunshinePath = url.path
        case .easyTier:
            settings.easyTierPath = url.path
        }
        persistSettingsQuietly()
        rescanAllEngines()
        Task { await pushConfigToDaemonIfRunning() }
        showBanner("已指定 \(kind.rawValue) 路径：\(url.path)", tone: .ready)
    }

    public func uninstallManagedEngine(_ kind: EngineKind) {
        do {
            try engineManager.uninstallManaged(kind)
            rescanAllEngines()
            showBanner("已卸载托管版 \(kind.rawValue)。", tone: .neutral)
        } catch {
            showBanner("卸载失败：\(error.localizedDescription)", tone: .danger)
        }
    }

    public func openEngineReleases(_ kind: EngineKind) {
        let desc = EngineCatalog.get(kind)
        if let url = URL(string: desc.releasesPageUrl) {
            NSWorkspace.shared.open(url)
        }
    }

    public func updateSessionPreferences(autoMatch: Bool, autoClipboard: Bool) {
        settings.autoMatchResolution = autoMatch
        settings.autoSyncClipboard = autoClipboard
        persistSettingsQuietly()
    }

    public func saveMirrorPrefix() {
        let trimmed = mirrorPrefixInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let probe = "https://github.com/test/repo/releases/download/v1/file.zip"
            if EngineCatalog.applyMirror(probe, mirrorPrefix: trimmed) == probe {
                mirrorFeedback = "镜像前缀无效：必须为合法 HTTPS 地址（例如 https://gh-proxy.com/）。"
                return
            }
        }
        settings.downloadMirrorPrefix = trimmed.isEmpty ? nil : trimmed
        persistSettingsQuietly()
        mirrorFeedback = trimmed.isEmpty ? "已清空下载加速镜像，使用直连 GitHub。" : "已保存 GitHub 加速镜像前缀。"
    }

    public func clearMirrorPrefix() {
        mirrorPrefixInput = ""
        settings.downloadMirrorPrefix = nil
        persistSettingsQuietly()
        mirrorFeedback = "已恢复直连 GitHub 下载。"
    }

    public func saveUpdateRepository() {
        do {
            let normalized = try AppUpdateService.normalizeRepository(updateRepoInput)
            updateRepoInput = normalized
            settings.updateRepository = normalized
            persistSettingsQuietly()
            updateStatusText = "已保存更新仓库：\(normalized)"
        } catch {
            updateStatusText = error.localizedDescription
        }
    }

    public func resetUpdateRepository() {
        updateRepoInput = AppUpdateService.defaultRepository
        settings.updateRepository = AppUpdateService.defaultRepository
        persistSettingsQuietly()
        updateStatusText = "已恢复默认仓库：\(AppUpdateService.defaultRepository)"
    }

    public func checkForUpdates() async {
        if isCheckingUpdate { return }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        updateStatusText = "正在检查 GitHub 最新 macOS 发行版…"
        do {
            let res = try await updateService.checkLatestRelease(
                currentVersion: Self.appVersion,
                repository: settings.updateRepository,
                architecture: .current
            )
            latestReleaseResult = res
            if res.isUpdateAvailable {
                if let asset = res.setupAsset {
                    updateStatusText = "发现新版本 v\(res.latestVersion)（安装包：\(asset.name)）"
                } else {
                    updateStatusText = "发现新版本 v\(res.latestVersion)，请前往发布页下载。"
                }
            } else {
                updateStatusText = "当前已是最新版本（v\(res.currentVersion)）。"
            }
        } catch {
            updateStatusText = "检查更新失败：\(error.localizedDescription)"
        }
    }

    public func downloadLatestUpdate() async {
        guard let asset = latestReleaseResult?.setupAsset, !isDownloadingUpdate else { return }
        isDownloadingUpdate = true
        updateDownloadProgress = UpdateDownloadProgress(stage: "正在准备下载…", percentage: 0, bytesReceived: 0, totalBytes: asset.sizeBytes)
        defer { isDownloadingUpdate = false }

        do {
            let fileURL = try await updateService.downloadInstaller(
                asset: asset,
                mirrorPrefix: settings.downloadMirrorPrefix
            ) { [weak self] prog in
                Task { @MainActor [weak self] in
                    self?.updateDownloadProgress = prog
                }
            }
            downloadedInstallerURL = fileURL
            updateStatusText = "更新安装包已下载至：\(fileURL.lastPathComponent)"
            showBanner("更新安装包下载完成，可在 Finder 中打开安装。", tone: .ready)
        } catch {
            updateStatusText = "下载更新失败：\(error.localizedDescription)"
        }
    }

    public func openDownloadedInstaller() {
        guard let url = downloadedInstallerURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func openUpdateReleasePage() {
        let urlStr = latestReleaseResult?.releasePageUrl
            ?? (try? AppUpdateService.buildReleasesPageUrl(settings.updateRepository))
            ?? "https://github.com/\(AppUpdateService.defaultRepository)/releases/latest"
        if let url = URL(string: urlStr) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Helpers

    public func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func applyEngineStatus(_ status: EngineStatus) {
        switch status.descriptor.kind {
        case .sunshine:
            sunshineEngineStatus = status
            sunshineExecutablePath = status.executablePath
        case .easyTier:
            easyTierEngineStatus = status
        }
    }

    private func pushConfigToDaemonIfRunning() async {
        guard daemonStatus?.serviceRunning == true else { return }
        let token = settings.account.flatMap { SecretProtector.tryUnprotect($0.protectedSessionToken) }
        let payload = AgentApplyConfigPayload(
            easyTierExecutablePath: easyTierEngineStatus.executablePath,
            sunshineExecutablePath: sunshineExecutablePath,
            easyTier: settings.easyTier,
            hostModeEnabled: hostModeEnabled,
            deviceKey: localDeviceKey,
            deviceName: localDisplayName,
            accountId: settings.account?.userId,
            agentAuthKey: settings.account?.meshConfig?.agentAuthKey,
            agentPort: AgentIpcConstants.defaultAgentPort,
            securityPinRequired: securityPinRequired,
            securityPinSalt: settings.securityPinSalt,
            securityPinHash: settings.securityPinHash,
            syncServerUrl: settings.account?.serverUrl,
            syncServerCertThumbprint: settings.account?.serverCertThumbprint,
            syncSessionToken: token
        )
        let res = await agentIpc.applyConfig(payload)
        if let status = res.status {
            daemonStatus = status
        }
    }

    private func persistSettingsQuietly() {
        try? settingsStore.save(settings)
    }

    private func makeGameStreamClient() -> GameStreamClient {
        if cachedIdentity == nil {
            cachedIdentity = try? GameStreamIdentity.loadOrCreate()
        }
        let identity = cachedIdentity ?? (try! GameStreamIdentity.loadOrCreate())
        return GameStreamClient(identity: identity)
    }

    private static func locateAgentExecutable() -> String? {
        var candidates: [String] = []
        if let exeDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(exeDir.appendingPathComponent("remotedesk-agent").path)
        }
        candidates.append(contentsOf: [
            "/Applications/RemoteDesk.app/Contents/MacOS/remotedesk-agent",
            "/Library/Application Support/RemoteDesk/remotedesk-agent",
            "/usr/local/bin/remotedesk-agent",
            "/opt/homebrew/bin/remotedesk-agent",
        ])
        return candidates.first { EngineManager.isExecutableFile($0) }
    }

    private static func parseOsBadge(_ osVersion: String?) -> String? {
        DeviceIdentityHelper.parseOsBadge(osVersion)
    }

    private static func resolveCloudDeviceBadge(
        synced: SyncedDeviceInfo,
        peers: [EasyTierPeerInfo],
        lockStatus: DeviceRemoteControlStatus,
        isControlledByMe: Bool
    ) -> (String, RDStatusBadge.Tone, Bool, String?) {
        if lockStatus == .beingControlled && !isControlledByMe {
            let byName = synced.controlledByDeviceName ?? "其他设备"
            return ("被远控中", .warning, true, "正被「\(byName)」远控")
        }
        if lockStatus == .controlling {
            let target = synced.controllingTargetDeviceName ?? "其他设备"
            return ("正在远控", .purple, true, "正在远控「\(target)」")
        }
        if !synced.isOnline {
            return ("离线", .neutral, false, nil)
        }
        if let peer = peers.first(where: { !$0.isSelf && $0.virtualIpv4.caseInsensitiveCompare(synced.virtualIpv4) == .orderedSame }) {
            if peer.connectionType == EasyTierManager.connectionTypeP2P {
                return ("直连 P2P", .ready, false, nil)
            }
            if peer.connectionType == EasyTierManager.connectionTypeRelay {
                return ("中继 Relay", .warning, false, nil)
            }
        }
        return (synced.sunshineReady ? "在线就绪" : "在线", synced.sunshineReady ? .ready : .accent, false, nil)
    }

    private static func detectMacGpuEncoders() -> [GpuEncoderInfo] {
        var encoders: [GpuEncoderInfo] = []
        let devices = MTLCopyAllDevices()
        let hevcSupported = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        let h264Supported = VTIsHardwareDecodeSupported(kCMVideoCodecType_H264)
        let av1Supported: Bool = {
            if #available(macOS 14.0, *) {
                return VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
            }
            return false
        }()

        var caps: [String] = []
        if h264Supported { caps.append("H.264") }
        if hevcSupported { caps.append("HEVC") }
        if av1Supported { caps.append("AV1") }
        let encSummary = caps.isEmpty ? "VideoToolbox" : "VideoToolbox (\(caps.joined(separator: "/")))"

        if devices.isEmpty {
            encoders.append(GpuEncoderInfo(adapterName: "Apple GPU", vendor: "Apple", encoderName: encSummary))
        } else {
            for dev in devices {
                let vendor = dev.name.localizedCaseInsensitiveContains("AMD") ? "AMD"
                    : (dev.name.localizedCaseInsensitiveContains("Intel") ? "Intel" : "Apple")
                encoders.append(GpuEncoderInfo(adapterName: dev.name, vendor: vendor, encoderName: encSummary))
            }
        }
        return encoders
    }
}
