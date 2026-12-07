import Foundation
import SwiftUI
import UIKit
import Metal
import CoreMedia
import VideoToolbox
import Combine
import RemoteDeskCore

// MARK: - Unified Device & Peer Row Models

public struct UnifiedDeviceItem: Identifiable, Equatable, Sendable {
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

public struct EasyTierPeerRow: Identifiable, Equatable, Sendable {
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

public struct ActiveMobileSessionLaunch: Identifiable, Sendable {
    public let id: String = UUID().uuidString
    public let device: DeviceProfile
    public let targetHost: String
    public let linkHint: String
    public let usingEasyTierTunnel: Bool
    public let targetVirtualIp: String?
    public let targetSunshinePort: Int
    public let targetAgentPort: Int
    public let peerContext: AgentPeerSessionContext?
    public let lockContext: RemoteSessionLockContext?
}

public struct TlsFingerprintMismatchPrompt: Identifiable, Equatable, Sendable {
    public let id: String = UUID().uuidString
    public let expectedThumbprint: String
    public let actualThumbprint: String
}

// MARK: - Main iOS App ViewModel

@MainActor
public final class MobileAppViewModel: ObservableObject {
    public static let appVersion = AgentIpcConstants.agentVersion

    private static let themeModeDefaultsKey = "com.remotedesk.ios.themeMode"
    private static let touchModeDefaultsKey = "com.remotedesk.ios.defaultTouchMode"
    private static let hudVisibleDefaultsKey = "com.remotedesk.ios.hudVisibleByDefault"
    private static let preferLandscapeDefaultsKey = "com.remotedesk.ios.preferLandscapeSession"
    private static let trackpadSensDefaultsKey = "com.remotedesk.ios.trackpadSensitivity"

    // MARK: - Core Services
    private let settingsStore = SettingsStore()
    private let syncApi = SyncApiClient()
    private let peerClient = AgentPeerClient()
    private let autoPairOrchestrator: AutoPairOrchestrator
    private let easyTierBridge = EasyTierFfiBridge.shared
    private var cachedIdentity: GameStreamIdentity?

    // MARK: - Navigation & Theme
    @Published public var themeMode: AppThemeMode = .system {
        didSet {
            guard !isBootstrappingInitialState else { return }
            UserDefaults.standard.set(themeMode.rawValue, forKey: Self.themeModeDefaultsKey)
            settings.useDarkTheme = (themeMode == .dark)
            MobileThemeApplier.apply(themeMode)
            persistSettingsQuietly()
        }
    }
    @Published public var bannerMessage: String?
    @Published public var bannerTone: RDStatusBadge.Tone = .accent

    // MARK: - Settings & Capabilities
    @Published public var settings: AppSettings = AppSettings()
    @Published public var streamCoreAvailable: Bool = false
    @Published public var easyTierAvailable: Bool = false
    @Published public var supportedCodecMask: UInt32 = StreamViewportMapper.codecMaskH264
    @Published public var codecCapabilityHint: String = "本机解码支持：检测中…"

    @Published public var defaultTouchMode: IOSTouchMode = .directTouch {
        didSet {
            guard !isBootstrappingInitialState else { return }
            UserDefaults.standard.set(defaultTouchMode.rawValue, forKey: Self.touchModeDefaultsKey)
        }
    }
    @Published public var hudVisibleByDefault: Bool = false {
        didSet {
            guard !isBootstrappingInitialState else { return }
            UserDefaults.standard.set(hudVisibleByDefault, forKey: Self.hudVisibleDefaultsKey)
        }
    }
    @Published public var preferLandscapeSession: Bool = true {
        didSet {
            guard !isBootstrappingInitialState else { return }
            UserDefaults.standard.set(preferLandscapeSession, forKey: Self.preferLandscapeDefaultsKey)
        }
    }
    @Published public var trackpadSensitivity: Double = 1.25 {
        didSet {
            guard !isBootstrappingInitialState else { return }
            UserDefaults.standard.set(trackpadSensitivity, forKey: Self.trackpadSensDefaultsKey)
        }
    }

    // MARK: - Devices & Pairing State
    @Published public var syncedDevices: [SyncedDeviceInfo] = []
    @Published public var unifiedDevices: [UnifiedDeviceItem] = []
    @Published public var selectedDeviceKey: String?
    @Published public var deviceSearchText: String = ""
    @Published public var activeStreamOptions: StreamOptions = StreamOptions.fromPreset(.high2K)

    @Published public var isPresentingDeviceSheet: Bool = false
    @Published public var editingManualDevice: DeviceProfile?
    @Published public var pendingDeleteDevice: UnifiedDeviceItem?
    @Published public var isDeletingDevice: Bool = false
    private var syncMutationVersion: UInt64 = 0

    @Published public var renamingDeviceItem: UnifiedDeviceItem?
    @Published public var renameDeviceInput: String = ""

    @Published public var securityPinPromptDevice: UnifiedDeviceItem?
    @Published public var securityPinPromptHint: String = "目标设备已启用独立安全密码，请输入安全密码后继续连接："
    @Published public var connectSecurityPinInput: String = ""

    @Published public var manualPairPin: String?
    @Published public var manualPairDeviceName: String?
    @Published public var isConnectingOrPairing: Bool = false
    @Published public var connectingStatusMessage: String?

    @Published public var activeSessionLaunch: ActiveMobileSessionLaunch?

    // MARK: - Network & Account Sync
    @Published public var isRegisterMode: Bool = false
    @Published public var syncServerUrlInput: String = ""
    @Published public var syncUsernameInput: String = ""
    @Published public var syncPasswordInput: String = ""
    @Published public var syncInviteCodeInput: String = ""
    @Published public var isAuthBusy: Bool = false
    @Published public var isSyncingDevices: Bool = false
    @Published public var syncAccountFeedback: String?
    @Published public var syncAccountFeedbackIsError: Bool = false
    @Published public var showResetTlsTrustButton: Bool = false
    @Published public var pendingTlsMismatchPrompt: TlsFingerprintMismatchPrompt?

    // MARK: - EasyTier No-Tun Mesh State
    @Published public var easyTierRunning: Bool = false
    @Published public var easyTierVirtualIpv4: String?
    @Published public var easyTierDetailMessage: String = "EasyTier no-tun 隧道待命"
    @Published public var easyTierPeerRows: [EasyTierPeerRow] = []
    @Published public var manualEasyTierPeerUrl: String = ""
    @Published public var manualEasyTierNetworkName: String = ""
    @Published public var manualEasyTierSecret: String = ""
    @Published public var manualEasyTierVirtualIpv4: String = ""
    @Published public var manualEasyTierAutoAssign: Bool = true
    @Published public var easyTierFeedback: String?
    @Published public var localNetworkInfo: LocalNetworkInfo = LocalNetworkInfo(hostName: UIDevice.current.name, ipv4Addresses: [], ipv6Addresses: [])
    @Published public var localHostRenameInput: String = ""

    private var activeTunnelTargetIp: String?
    private var activeTunnelSunshinePort: Int = 47989
    private var activeTunnelAgentPort: Int = AgentIpcConstants.defaultAgentPort
    private var lastRouteFailureReason: String?
    private var heartbeatTimer: Timer?
    private var isBootstrappingInitialState: Bool = false
    private var hasCompletedInitialSceneBoot: Bool = false
    private var isStartingEasyTier: Bool = false
    private var runtimeRefreshTask: Task<Void, Never>?
    private var lastRuntimeRefreshStartedAt: Date = .distantPast

    public init() {
        self.autoPairOrchestrator = AutoPairOrchestrator(peerClient: peerClient)
        loadInitialState()
    }

    deinit {
        heartbeatTimer?.invalidate()
        runtimeRefreshTask?.cancel()
    }

    // MARK: - Computed Properties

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

    public var hasUnreadableLegacySession: Bool {
        guard let acct = settings.account,
              !acct.serverUrl.isEmpty,
              !acct.username.isEmpty,
              !acct.protectedSessionToken.isEmpty else {
            return false
        }
        return SecretProtector.tryUnprotect(acct.protectedSessionToken)?.isEmpty ?? true
    }

    public var localDeviceKey: String {
        let resolved = StableDeviceKeyStore.resolveOrCreateKey(settingsKey: settings.localDeviceKey)
        if settings.localDeviceKey != resolved {
            settings.localDeviceKey = resolved
            persistSettingsQuietly()
        }
        return resolved
    }

    public var localDisplayName: String {
        DeviceIdentityHelper.getEffectiveLocalDeviceName(
            configuredLocalName: settings.localDeviceName,
            osHostName: UIDevice.current.name
        )
    }

    public var effectiveLocalVirtualIpv4: String? {
        if let v4 = easyTierVirtualIpv4, !v4.isEmpty {
            return v4
        }
        if let assigned = settings.account?.assignedVirtualIpv4, !assigned.isEmpty {
            return assigned
        }
        return nil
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

    // MARK: - Startup & Lifecycle

    private func loadInitialState() {
        isBootstrappingInitialState = true
        defer { isBootstrappingInitialState = false }

        do {
            settings = try settingsStore.load()
        } catch {
            settings = AppSettings()
            showBanner("读取本地配置失败，已使用默认配置。", tone: .warning)
        }

        if settings.localDeviceKey == nil || settings.localDeviceKey?.isEmpty == true {
            settings.localDeviceKey = CryptoHexHelpers.toLowerHex(CryptoHexHelpers.randomBytes(16))
            persistSettingsQuietly()
        }

        if let savedRaw = UserDefaults.standard.string(forKey: Self.themeModeDefaultsKey),
           let savedMode = AppThemeMode(rawValue: savedRaw) {
            themeMode = savedMode
        } else {
            themeMode = settings.useDarkTheme ? .dark : .system
        }

        if let touchRaw = UserDefaults.standard.string(forKey: Self.touchModeDefaultsKey),
           let touch = IOSTouchMode(rawValue: touchRaw) {
            defaultTouchMode = touch
        }
        if UserDefaults.standard.object(forKey: Self.hudVisibleDefaultsKey) != nil {
            hudVisibleByDefault = UserDefaults.standard.bool(forKey: Self.hudVisibleDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.preferLandscapeDefaultsKey) != nil {
            preferLandscapeSession = UserDefaults.standard.bool(forKey: Self.preferLandscapeDefaultsKey)
        }
        let savedSens = UserDefaults.standard.double(forKey: Self.trackpadSensDefaultsKey)
        if savedSens >= 0.4 && savedSens <= 3.0 {
            trackpadSensitivity = savedSens
        }

        activeStreamOptions = StreamOptions.normalize(settings.defaultStream)
        localHostRenameInput = localDisplayName

        if let acct = settings.account {
            syncServerUrlInput = acct.serverUrl
            syncUsernameInput = acct.username
            showResetTlsTrustButton = (acct.serverCertThumbprint?.isEmpty == false)
        }
        syncManualEasyTierFieldsFromSettings()
        rebuildUnifiedDevices()

        // Intentionally do NOT invoke network probes, ProcessInfo.hostName, dlopen/dlsym,
        // VideoToolbox, or EasyTier FFI during init() so SwiftUI renders frame 1 immediately.
        // Runtime startup runs asynchronously after MainTabView mounts and scenePhase == .active.
    }

    /// Called from `RemoteDeskIOSApp`'s `.task` after the root `MainTabView` is mounted.
    /// Waits for first-frame presentation before starting any local-network / EasyTier / cloud tasks
    /// so iOS never freezes on a white launch screen or stalls Local Network permission alerts.
    public func handleInitialSceneReady() async {
        MobileThemeApplier.apply(themeMode)
        await Task.yield()
        try? await Task.sleep(nanoseconds: 150_000_000)
        guard !Task.isCancelled else { return }

        hasCompletedInitialSceneBoot = true
        if UIApplication.shared.applicationState == .active {
            startBackgroundLoop()
        }
    }

    public func handleSceneDidBecomeActive() {
        MobileThemeApplier.apply(themeMode)
        guard hasCompletedInitialSceneBoot else { return }
        startBackgroundLoop()
    }

    public func handleSceneDidEnterBackground() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        runtimeRefreshTask?.cancel()
        runtimeRefreshTask = nil
    }

    public func startBackgroundLoop() {
        heartbeatTimer?.invalidate()
        scheduleRuntimeRefresh(includeCloudSync: true, minInterval: 2.0)
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 25.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, UIApplication.shared.applicationState == .active else { return }
                self.scheduleRuntimeRefresh(includeCloudSync: true, minInterval: 0)
            }
        }
    }

    private func scheduleRuntimeRefresh(includeCloudSync: Bool, minInterval: TimeInterval) {
        if runtimeRefreshTask != nil {
            return
        }
        let now = Date()
        if minInterval > 0 && now.timeIntervalSince(lastRuntimeRefreshStartedAt) < minInterval {
            return
        }
        lastRuntimeRefreshStartedAt = now
        runtimeRefreshTask = Task { [weak self] in
            guard let self else { return }
            defer { self.runtimeRefreshTask = nil }
            await self.refreshAllRuntimeState(includeCloudSync: includeCloudSync)
        }
    }

    public func refreshAllRuntimeState(includeCloudSync: Bool) async {
        await refreshLocalSystemInfoAsync()
        await refreshCapabilitiesAsync()
        guard !Task.isCancelled else { return }

        if includeCloudSync && isLoggedIn {
            await performCloudCheckin(silent: true)
        }
        guard !Task.isCancelled else { return }

        if UIApplication.shared.applicationState == .active {
            await ensureEasyTierStartedIfConfigured()
            await refreshEasyTierStatus()
        }
        rebuildUnifiedDevices()
    }

    public func refreshLocalSystemInfo() {
        localNetworkInfo = IOSLocalNetworkProbe.collectLocalNetworkInfo(hostName: UIDevice.current.name)
    }

    public func refreshLocalSystemInfoAsync() async {
        let hostName = UIDevice.current.name
        let info = await Task.detached(priority: .utility) {
            IOSLocalNetworkProbe.collectLocalNetworkInfo(hostName: hostName)
        }.value
        guard !Task.isCancelled else { return }
        localNetworkInfo = info
    }

    public func refreshCapabilities() {
        let scAvail = StreamCoreBridge.shared.isAvailable()
        streamCoreAvailable = scAvail
        let mask = StreamCoreBridge.shared.querySupportedCodecs()
        supportedCodecMask = mask
        let summary = StreamViewportMapper.formatCapabilitySummary(mask)
        codecCapabilityHint = scAvail ? "\(summary) · VideoToolbox" : "\(summary)（等待原生库就绪）"
        easyTierAvailable = easyTierBridge.isAvailable
    }

    public func refreshCapabilitiesAsync() async {
        let bridge = easyTierBridge
        let result = await Task.detached(priority: .utility) { () -> (Bool, UInt32, Bool) in
            let scAvail = StreamCoreBridge.shared.isAvailable()
            let mask = StreamCoreBridge.shared.querySupportedCodecs()
            let etAvail = bridge.isAvailable
            return (scAvail, mask, etAvail)
        }.value
        guard !Task.isCancelled else { return }

        let (scAvail, mask, etAvail) = result
        streamCoreAvailable = scAvail
        supportedCodecMask = mask
        let summary = StreamViewportMapper.formatCapabilitySummary(mask)
        codecCapabilityHint = scAvail ? "\(summary) · VideoToolbox" : "\(summary)（等待原生库就绪）"
        easyTierAvailable = etAvail
    }

    // MARK: - Banner Helpers

    public func showBanner(_ message: String, tone: RDStatusBadge.Tone = .accent) {
        bannerMessage = message
        bannerTone = tone
    }

    public func dismissBanner() {
        bannerMessage = nil
    }

    // MARK: - Device List & CRUD

    public func rebuildUnifiedDevices() {
        let myKey = localDeviceKey
        let aliases = settings.deviceAliases
        let peers = easyTierPeerRows.map(\.peer)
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
                if peerMatch.connectionType == EasyTierPeerHelpers.connectionTypeP2P {
                    badgeText = "P2P"
                    badgeTone = .ready
                } else if peerMatch.connectionType == EasyTierPeerHelpers.connectionTypeRelay {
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
                isOnline: peerMatch != nil || !profile.hostAddress.isEmpty,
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
        if let key = selectedDeviceKey, let existing = list.first(where: { $0.uniqueKey == key }) {
            activeStreamOptions = existing.streamOptions
        } else {
            selectedDeviceKey = list.first?.uniqueKey
        }
    }

    public func presentAddDeviceSheet() {
        editingManualDevice = nil
        isPresentingDeviceSheet = true
    }

    public func presentEditDeviceSheet(_ item: UnifiedDeviceItem) {
        guard !item.isCloudSynced, let profile = item.manualProfile else {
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
                settings.devices.removeAll {
                    $0.hostAddress.caseInsensitiveCompare(profile.hostAddress) == .orderedSame && $0.name == profile.name
                }
                settings.devices.append(profile)
            }

            try settingsStore.save(settings)
            isPresentingDeviceSheet = false
            editingManualDevice = nil
            rebuildUnifiedDevices()
            selectedDeviceKey = "local:\(profile.name):\(profile.hostAddress)"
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
                showBanner("当前未登录同步账号，无法移除云端设备。", tone: .warning)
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
                showBanner("已移除云端设备「\(item.displayName)」。", tone: .ready)
            } catch let SyncApiError.apiError(statusCode, _, _) where statusCode == 404 {
                syncMutationVersion &+= 1
                syncedDevices.removeAll {
                    $0.id == synced.id ||
                    $0.deviceKey.caseInsensitiveCompare(synced.deviceKey) == .orderedSame
                }
                settings.deviceAliases?.removeValue(forKey: synced.deviceKey)
                persistSettingsQuietly()
                rebuildUnifiedDevices()
                showBanner("「\(item.displayName)」已从云端移除。", tone: .ready)
            } catch {
                showBanner("移除云端设备失败：\(error.localizedDescription)", tone: .danger)
            }
        } else if let profile = item.manualProfile {
            settings.devices.removeAll { $0 == profile }
            persistSettingsQuietly()
            rebuildUnifiedDevices()
            showBanner("已移除手动主机「\(item.displayName)」。", tone: .ready)
        }
    }

    public func beginRenameDevice(_ item: UnifiedDeviceItem) {
        renameDeviceInput = item.displayName
        renamingDeviceItem = item
    }

    public func confirmRenameDevice() async -> String? {
        guard let dev = renamingDeviceItem else { return nil }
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
                renamingDeviceItem = nil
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
                renamingDeviceItem = nil
                rebuildUnifiedDevices()
                showBanner("设备名称已更新为「\(normalized)」。", tone: .ready)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func saveLocalDeviceName() {
        do {
            let normalized = try DeviceIdentityHelper.normalizeDeviceName(localHostRenameInput)
            settings.localDeviceName = normalized
            localHostRenameInput = normalized
            persistSettingsQuietly()
            showBanner("本机显示名称已更新为「\(normalized)」。", tone: .ready)
            if isLoggedIn {
                Task { await performCloudCheckin(silent: true) }
            }
        } catch {
            showBanner(error.localizedDescription, tone: .warning)
        }
    }

    // MARK: - Stream Options

    public func applyStreamPreset(_ preset: StreamQualityPreset) {
        if preset == .custom {
            var copy = activeStreamOptions
            copy.preset = .custom
            updateDefaultStreamOptions(copy)
        } else {
            updateDefaultStreamOptions(StreamOptions.fromPreset(preset))
        }
    }

    public func applyPreset1080p60() {
        let opts = StreamOptions(
            preset: .custom,
            width: 1920,
            height: 1080,
            fps: 60,
            bitrateMbps: 22,
            codec: activeStreamOptions.codec,
            hardwareDecoding: true,
            fullColorRange: activeStreamOptions.fullColorRange,
            enable10Bit: activeStreamOptions.enable10Bit,
            enableYuv444: activeStreamOptions.enableYuv444,
            sharpeningPercent: activeStreamOptions.sharpeningPercent
        )
        updateDefaultStreamOptions(opts)
    }

    public func updateDefaultStreamOptions(_ newOptions: StreamOptions) {
        let normalized = StreamOptions.normalize(newOptions)
        activeStreamOptions = normalized
        settings.defaultStream = normalized
        persistSettingsQuietly()
        rebuildUnifiedDevices()
    }

    public func updateSessionPreferences(autoMatch: Bool, autoClipboard: Bool) {
        settings.autoMatchResolution = autoMatch
        settings.autoSyncClipboard = autoClipboard
        persistSettingsQuietly()
    }

    // MARK: - Smart Route Resolution & Connect / Pair

    private struct ResolvedRoute {
        let targetHost: String
        let linkHint: String
        let usingEasyTierTunnel: Bool
        let targetVirtualIp: String?
        let sunshinePort: Int
        let agentPort: Int
        let peerInfo: AgentPeerInfoDto?
    }

    private func resolveRouteForDevice(_ dev: UnifiedDeviceItem) async -> ResolvedRoute? {
        if dev.isCloudSynced, let synced = dev.syncedDevice, let acct = settings.account, let mesh = acct.meshConfig {
            let agentPort = synced.agentPort > 0 ? synced.agentPort : AgentIpcConstants.defaultAgentPort
            let sunshinePort = synced.sunshinePort > 0 ? synced.sunshinePort : 47989

            // 1. Prefer LAN direct probe first (avoids local tunnel overhead on same Wi-Fi)
            if let lanIp = synced.lanIpv4?.trimmingCharacters(in: .whitespacesAndNewlines),
               !lanIp.isEmpty,
               !lanIp.hasPrefix("127.") {
                connectingStatusMessage = "正在探测局域网直连 \(lanIp)…"
                let (ok, info, _) = await peerClient.getInfo(
                    targetHost: lanIp,
                    agentPort: agentPort,
                    agentAuthKey: mesh.agentAuthKey,
                    timeoutOverride: 2.0
                )
                if ok, let info,
                   (info.deviceKey.isEmpty || synced.deviceKey.isEmpty || info.deviceKey.caseInsensitiveCompare(synced.deviceKey) == .orderedSame) {
                    return ResolvedRoute(
                        targetHost: lanIp,
                        linkHint: "局域网直连",
                        usingEasyTierTunnel: false,
                        targetVirtualIp: nil,
                        sunshinePort: sunshinePort,
                        agentPort: agentPort,
                        peerInfo: info
                    )
                }
            }

            // 2. Fall back to EasyTier no-tun local 127.0.0.1 port_forward tunnel
            let virtualIp = EasyTierPeerHelpers.stripCidrSuffix(synced.virtualIpv4)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !virtualIp.isEmpty {
                connectingStatusMessage = "正在建立 EasyTier no-tun 隧道 (\(virtualIp))…"
                let tunnelResult = await configureAndAwaitNoTunTunnel(
                    targetVirtualIp: virtualIp,
                    sunshinePort: sunshinePort,
                    agentPort: agentPort
                )
                if tunnelResult.ready {
                    let (ok, info, _) = await peerClient.getInfo(
                        targetHost: "127.0.0.1",
                        agentPort: agentPort,
                        agentAuthKey: mesh.agentAuthKey,
                        timeoutOverride: 4.0
                    )
                    return ResolvedRoute(
                        targetHost: "127.0.0.1",
                        linkHint: dev.linkBadgeText.contains("中继") ? "EasyTier 中继" : "EasyTier 隧道",
                        usingEasyTierTunnel: true,
                        targetVirtualIp: virtualIp,
                        sunshinePort: sunshinePort,
                        agentPort: agentPort,
                        peerInfo: ok ? info : nil
                    )
                }
                lastRouteFailureReason = tunnelResult.failureReason
                return nil
            }

            // 3. Final direct fallback only when no virtual IP is registered
            return ResolvedRoute(
                targetHost: dev.primaryHost,
                linkHint: dev.linkBadgeText,
                usingEasyTierTunnel: false,
                targetVirtualIp: nil,
                sunshinePort: sunshinePort,
                agentPort: agentPort,
                peerInfo: nil
            )
        }

        // Manual device: check if hostAddress matches an EasyTier virtual IP
        let host = dev.primaryHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let isMeshPeerIp = easyTierPeerRows.contains {
            !$0.isSelf && EasyTierPeerHelpers.stripCidrSuffix($0.peer.virtualIpv4).caseInsensitiveCompare(host) == .orderedSame
        }
        if isMeshPeerIp || (easyTierRunning && isPrivateMeshIp(host)) {
            connectingStatusMessage = "正在通过 EasyTier no-tun 转发至 \(host)…"
            let tunnelResult = await configureAndAwaitNoTunTunnel(
                targetVirtualIp: host,
                sunshinePort: 47989,
                agentPort: AgentIpcConstants.defaultAgentPort
            )
            if tunnelResult.ready {
                return ResolvedRoute(
                    targetHost: "127.0.0.1",
                    linkHint: "EasyTier 隧道",
                    usingEasyTierTunnel: true,
                    targetVirtualIp: host,
                    sunshinePort: 47989,
                    agentPort: AgentIpcConstants.defaultAgentPort,
                    peerInfo: nil
                )
            }
            if isMeshPeerIp {
                lastRouteFailureReason = tunnelResult.failureReason
                return nil
            }
        }

        return ResolvedRoute(
            targetHost: host,
            linkHint: "局域网直连",
            usingEasyTierTunnel: false,
            targetVirtualIp: nil,
            sunshinePort: 47989,
            agentPort: AgentIpcConstants.defaultAgentPort,
            peerInfo: nil
        )
    }

    public func connectDevice(_ dev: UnifiedDeviceItem, securityPin: String? = nil) async {
        if isConnectingOrPairing { return }
        selectedDeviceKey = dev.uniqueKey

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
        lastRouteFailureReason = nil
        connectingStatusMessage = "正在解析连接路径…"
        defer {
            isConnectingOrPairing = false
            connectingStatusMessage = nil
        }

        guard let route = await resolveRouteForDevice(dev) else {
            showBanner(lastRouteFailureReason ?? "无法解析「\(dev.displayName)」的有效网络路径。", tone: .danger)
            return
        }

        if let peerInfo = route.peerInfo {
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

        var peerContext: AgentPeerSessionContext? = nil
        var lockContext: RemoteSessionLockContext? = nil

        if dev.isCloudSynced, let synced = dev.syncedDevice, let acct = settings.account, let mesh = acct.meshConfig {
            if !mesh.agentAuthKey.isEmpty {
                peerContext = AgentPeerSessionContext(agentPort: route.agentPort, agentAuthKey: mesh.agentAuthKey)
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

            // Pre-flight zero-PIN auto-pair or security PIN check
            if let peerCtx = peerContext {
                connectingStatusMessage = "正在核验设备配对状态…"
                let gsClient = makeGameStreamClient()
                let serverInfo: GameStreamServerInfo
                do {
                    serverInfo = try await gsClient.getServerInfo(host: route.targetHost)
                } catch {
                    let routeLabel = route.usingEasyTierTunnel
                        ? "\(route.targetHost) → \(route.targetVirtualIp ?? dev.primaryHost)"
                        : route.targetHost
                    let agentHint = route.peerInfo != nil ? "（守护端口 \(route.agentPort) 可达，Sunshine 未响应）" : "（守护端口与 Sunshine 均未响应）"
                    showBanner(
                        "无法连接「\(dev.displayName)」的 Sunshine 服务（\(routeLabel):47984/47989）\(agentHint)：\(error.localizedDescription)",
                        tone: .danger
                    )
                    return
                }
                if serverInfo.pairStatus != 1 {
                    connectingStatusMessage = "正在进行零 PIN 安全配对…"
                    let pairResult = await autoPairOrchestrator.nativeAutoPair(
                        gsClient: gsClient,
                        targetHost: route.targetHost,
                        agentPort: peerCtx.agentPort,
                        agentAuthKey: peerCtx.agentAuthKey,
                        clientName: localDisplayName,
                        securityPin: securityPin
                    )
                    switch pairResult.status {
                    case .needSecurityPin, .invalidSecurityPin:
                        securityPinPromptDevice = dev
                        securityPinPromptHint = pairResult.message
                        showBanner(pairResult.message, tone: .warning)
                        return
                    case .failed:
                        showBanner("自动配对失败：\(pairResult.message)", tone: .danger)
                        return
                    case .succeeded:
                        securityPinPromptDevice = nil
                        connectSecurityPinInput = ""
                    }
                }
            }
        }

        securityPinPromptDevice = nil
        connectSecurityPinInput = ""

        var profile = dev.toDeviceProfile(overrideHost: route.targetHost)
        if dev.isCloudSynced {
            profile = (try? DeviceProfile.create(
                name: dev.displayName,
                hostAddress: route.targetHost,
                stream: activeStreamOptions,
                streamAppName: dev.streamAppName
            )) ?? profile
        }

        activeSessionLaunch = ActiveMobileSessionLaunch(
            device: profile,
            targetHost: route.targetHost,
            linkHint: route.linkHint,
            usingEasyTierTunnel: route.usingEasyTierTunnel,
            targetVirtualIp: route.targetVirtualIp,
            targetSunshinePort: route.sunshinePort,
            targetAgentPort: route.agentPort,
            peerContext: peerContext,
            lockContext: lockContext
        )
    }

    public func pairDevice(_ dev: UnifiedDeviceItem) async {
        if isConnectingOrPairing { return }
        selectedDeviceKey = dev.uniqueKey
        isConnectingOrPairing = true
        connectingStatusMessage = "正在准备配对…"
        defer {
            isConnectingOrPairing = false
            connectingStatusMessage = nil
        }

        let gsClient = makeGameStreamClient()
        let route = await resolveRouteForDevice(dev)
        let host = route?.targetHost ?? dev.primaryHost

        if dev.isCloudSynced, let synced = dev.syncedDevice, let mesh = settings.account?.meshConfig, !mesh.agentAuthKey.isEmpty {
            let port = route?.agentPort ?? (synced.agentPort > 0 ? synced.agentPort : AgentIpcConstants.defaultAgentPort)
            let result = await autoPairOrchestrator.nativeAutoPair(
                gsClient: gsClient,
                targetHost: host,
                agentPort: port,
                agentAuthKey: mesh.agentAuthKey,
                clientName: localDisplayName,
                securityPin: connectSecurityPinInput.isEmpty ? nil : connectSecurityPinInput
            )
            switch result.status {
            case .succeeded:
                showBanner("「\(dev.displayName)」零 PIN 安全配对成功！", tone: .ready)
                return
            case .needSecurityPin, .invalidSecurityPin:
                securityPinPromptDevice = dev
                securityPinPromptHint = result.message
                showBanner(result.message, tone: .warning)
                return
            case .failed:
                break // Fall through to manual 4-digit PIN pairing
            }
        }

        let pin = String(format: "%04d", Int.random(in: 0..<10_000))
        manualPairPin = pin
        manualPairDeviceName = dev.displayName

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

    public func cancelManualPinDisplay() {
        manualPairPin = nil
        manualPairDeviceName = nil
    }

    // MARK: - Account Sync & TOFU TLS

    public func submitSyncAuth(trustObservedThumbprint: String? = nil) async {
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
            let existingThumbprint: String?
            if let trustObservedThumbprint {
                existingThumbprint = trustObservedThumbprint
            } else if settings.account?.serverUrl.caseInsensitiveCompare(normalizedUrl) == .orderedSame {
                existingThumbprint = settings.account?.serverCertThumbprint
            } else {
                existingThumbprint = nil
            }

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

            settings.easyTier = EasyTierConfig(
                enabled: true,
                networkName: authResult.meshConfig.networkName,
                networkSecret: authResult.meshConfig.networkSecret,
                virtualIpv4: settings.account?.assignedVirtualIpv4,
                autoAssignIpv4: settings.account?.assignedVirtualIpv4 == nil,
                peerUrl: authResult.meshConfig.peerUrl,
                fallbackPeerUrl: authResult.meshConfig.fallbackWsUrl,
                enableRelayFallback: true,
                autoStartWithApp: true
            )
            syncPasswordInput = ""
            syncInviteCodeInput = ""
            showResetTlsTrustButton = (thumbprint?.isEmpty == false)
            syncManualEasyTierFieldsFromSettings()
            try settingsStore.save(settings)

            await performCloudCheckin(silent: false)
            await startEasyTier(silent: true)

            syncAccountFeedback = "已登录账号「\(authResult.user.username)」，自动同步与 EasyTier no-tun 组网已就绪。"
            syncAccountFeedbackIsError = false
            showBanner("账号「\(authResult.user.username)」登录并同步成功。", tone: .ready)
        } catch let err as SyncApiError {
            if case let .certificateMismatch(expected, actual) = err {
                showResetTlsTrustButton = true
                pendingTlsMismatchPrompt = TlsFingerprintMismatchPrompt(expectedThumbprint: expected, actualThumbprint: actual)
            }
            syncAccountFeedback = err.localizedDescription
            syncAccountFeedbackIsError = true
        } catch {
            syncAccountFeedback = error.localizedDescription
            syncAccountFeedbackIsError = true
        }
    }

    public func trustPendingTlsFingerprintAndRetry() async {
        guard let prompt = pendingTlsMismatchPrompt else { return }
        pendingTlsMismatchPrompt = nil
        settings.account?.serverCertThumbprint = prompt.actualThumbprint
        persistSettingsQuietly()
        await submitSyncAuth(trustObservedThumbprint: prompt.actualThumbprint)
    }

    public func resetTlsTrust() {
        settings.account?.serverCertThumbprint = nil
        showResetTlsTrustButton = false
        pendingTlsMismatchPrompt = nil
        persistSettingsQuietly()
        syncAccountFeedback = "已清空本地服务器 TLS 指纹信任，下次登录将重新 TOFU 验证。"
        syncAccountFeedbackIsError = false
    }

    public func syncNow() async {
        await performCloudCheckin(silent: false)
        await refreshEasyTierStatus()
    }

    public func performCloudCheckin(silent: Bool) async {
        guard let acct = settings.account,
              let token = SecretProtector.tryUnprotect(acct.protectedSessionToken), !token.isEmpty else {
            return
        }
        if isSyncingDevices { return }
        isSyncingDevices = true
        let startMutationVersion = syncMutationVersion
        defer { isSyncingDevices = false }

        let v = ProcessInfo.processInfo.operatingSystemVersion
        let osStr = "iOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion) (arm64)"

        let req = SyncCheckinRequest(
            deviceKey: localDeviceKey,
            name: localDisplayName,
            hostname: UIDevice.current.name,
            lanIpv4: localNetworkInfo.ipv4Addresses.first,
            lanIpv6: localNetworkInfo.ipv6Addresses.first,
            sunshineReady: false,
            sunshinePort: 47989,
            agentPort: AgentIpcConstants.defaultAgentPort,
            securityPinRequired: false,
            gpuEncoder: nil,
            osVersion: osStr,
            controllable: false,
            deviceRole: "controller"
        )

        do {
            let assignedVirtualIp: String?
            let fetchedDevices: [SyncedDeviceInfo]
            let observedThumbprint: String?

            do {
                let result = try await syncApi.checkinController(
                    serverUrl: acct.serverUrl,
                    sessionToken: token,
                    requestBody: req,
                    expectedThumbprint: acct.serverCertThumbprint,
                    allowTrustOnFirstUse: acct.serverCertThumbprint == nil
                )
                assignedVirtualIp = result.device.virtualIpv4.isEmpty ? nil : result.device.virtualIpv4
                fetchedDevices = result.devices
                observedThumbprint = result.observedCertThumbprint
            } catch let SyncApiError.apiError(statusCode, _, _) where statusCode == 404 {
                // Legacy sync servers do not implement /api/v1/controllers/checkin.
                // Never fall back to POST /api/v1/devices/checkin from mobile clients,
                // as that would pollute the controllable desktop device list.
                let devicesResult = try await syncApi.getDevices(
                    serverUrl: acct.serverUrl,
                    sessionToken: token,
                    expectedThumbprint: acct.serverCertThumbprint,
                    allowTrustOnFirstUse: acct.serverCertThumbprint == nil
                )
                assignedVirtualIp = nil
                fetchedDevices = devicesResult.devices
                observedThumbprint = nil
            }

            if syncMutationVersion == startMutationVersion {
                syncedDevices = fetchedDevices
            }

            if let assignedVirtualIp {
                settings.account?.assignedVirtualIpv4 = assignedVirtualIp
                if var et = settings.easyTier {
                    et.virtualIpv4 = "\(assignedVirtualIp)/24"
                    et.autoAssignIpv4 = false
                    settings.easyTier = et
                    syncManualEasyTierFieldsFromSettings()
                }
            } else {
                // On legacy servers without controller IP leases, let EasyTier no-tun use DHCP.
                settings.account?.assignedVirtualIpv4 = nil
                if var et = settings.easyTier {
                    et.virtualIpv4 = nil
                    et.autoAssignIpv4 = true
                    settings.easyTier = et
                    syncManualEasyTierFieldsFromSettings()
                }
            }

            if let obs = observedThumbprint, settings.account?.serverCertThumbprint == nil {
                settings.account?.serverCertThumbprint = obs
            }
            persistSettingsQuietly()
            rebuildUnifiedDevices()
            await refreshEasyTierStatus()

            if !silent {
                let remoteCount = remoteSyncedDevices.count
                let onlineCount = onlineRemoteDeviceCount
                if let assignedVirtualIp {
                    syncAccountFeedback = "同步成功：控制端虚拟 IP \(assignedVirtualIp)，共 \(remoteCount) 台可控设备（\(onlineCount) 台在线）。"
                } else {
                    syncAccountFeedback = "同步成功：共 \(remoteCount) 台可控设备（\(onlineCount) 台在线）。"
                }
                syncAccountFeedbackIsError = false
                showBanner("已同步：\(onlineCount) 台在线 / 共 \(remoteCount) 台可控设备。", tone: .ready)
            }
        } catch let err as SyncApiError {
            if case let .certificateMismatch(expected, actual) = err {
                showResetTlsTrustButton = true
                pendingTlsMismatchPrompt = TlsFingerprintMismatchPrompt(expectedThumbprint: expected, actualThumbprint: actual)
            } else if case .apiError(let statusCode, _, _) = err, statusCode == 401 {
                settings.account?.protectedSessionToken = ""
                syncedDevices = []
                persistSettingsQuietly()
                rebuildUnifiedDevices()
                syncAccountFeedback = "账号会话已过期，请重新输入密码登录。"
                syncAccountFeedbackIsError = true
                showBanner("账号会话已过期，请前往「网络与账号」重新登录。", tone: .warning)
                return
            }
            if !silent {
                syncAccountFeedback = "同步失败：\(err.localizedDescription)"
                syncAccountFeedbackIsError = true
            }
        } catch {
            if !silent {
                syncAccountFeedback = "同步失败：\(error.localizedDescription)"
                syncAccountFeedbackIsError = true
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
        await stopEasyTier(silent: true)
        rebuildUnifiedDevices()
        showBanner("已退出同步账号。", tone: .neutral)
    }

    // MARK: - EasyTier No-Tun Control

    private func ensureEasyTierStartedIfConfigured() async {
        guard !easyTierRunning, !isStartingEasyTier else { return }
        guard let et = settings.easyTier, et.enabled, !et.networkName.isEmpty, !et.networkSecret.isEmpty else {
            return
        }
        let bridge = easyTierBridge
        let available = await Task.detached(priority: .utility) { bridge.isAvailable }.value
        guard available else { return }
        await startEasyTier(silent: true)
    }

    public func startEasyTier(silent: Bool = false) async {
        guard !isStartingEasyTier else { return }
        let bridge = easyTierBridge
        let available = await Task.detached(priority: .utility) { bridge.isAvailable }.value
        easyTierAvailable = available
        guard available else {
            easyTierDetailMessage = "未链接 libeasytier_ffi.a（等待原生库构建）"
            if !silent { showBanner("当前构建未包含 EasyTier FFI 原生库，请使用局域网直连或重新打包。", tone: .warning) }
            return
        }
        guard let config = settings.easyTier, !config.networkName.isEmpty, !config.networkSecret.isEmpty else {
            if !silent { showBanner("请先登录同步账号或展开填写手动组网参数。", tone: .warning) }
            return
        }

        isStartingEasyTier = true
        defer { isStartingEasyTier = false }

        do {
            let rawTargetIp = activeTunnelTargetIp ?? remoteSyncedDevices.first(where: { $0.isOnline && !$0.virtualIpv4.isEmpty })?.virtualIpv4
            let targetIp = rawTargetIp.map {
                EasyTierPeerHelpers.stripCidrSuffix($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }.flatMap { $0.isEmpty ? nil : $0 }
            let noTunCfg = try buildNoTunConfig(
                from: config,
                targetVirtualIp: targetIp,
                sunshinePort: activeTunnelSunshinePort,
                agentPort: activeTunnelAgentPort
            )
            // Offload Rust FFI startup (Tokio runtime + UDP sockets) off @MainActor so the UI
            // remains responsive and iOS can present Local Network permission prompts cleanly.
            // Use startOrHotPatch so a silent refresh never cold-restarts an already-running instance.
            try await Task.detached(priority: .utility) {
                try bridge.startOrHotPatch(config: noTunCfg)
            }.value
            activeTunnelTargetIp = targetIp
            easyTierRunning = true
            easyTierDetailMessage = "EasyTier no-tun 隧道运行中（无需 VPN 权限）"
            try? await Task.sleep(nanoseconds: 350_000_000)
            await refreshEasyTierStatus()
            if !silent {
                showBanner("EasyTier no-tun 虚拟组网已启动。", tone: .ready)
            }
        } catch {
            easyTierRunning = false
            easyTierDetailMessage = "EasyTier 启动失败：\(error.localizedDescription)"
            if !silent { showBanner(easyTierDetailMessage, tone: .danger) }
        }
    }

    public func stopEasyTier(silent: Bool = false) async {
        let bridge = easyTierBridge
        await Task.detached(priority: .utility) {
            try? bridge.stop()
        }.value
        easyTierRunning = false
        activeTunnelTargetIp = nil
        easyTierPeerRows = []
        easyTierDetailMessage = "EasyTier no-tun 隧道已停止"
        if !silent {
            showBanner("已停止 EasyTier 虚拟组网。", tone: .neutral)
        }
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
            autoStartWithApp: true
        )
        do {
            let validated = try EasyTierConfig.validate(draft)
            settings.easyTier = validated
            try settingsStore.save(settings)
            easyTierFeedback = "组网参数已保存。"
            showBanner("EasyTier no-tun 组网参数已保存。", tone: .ready)
        } catch {
            easyTierFeedback = error.localizedDescription
        }
    }

    public func refreshEasyTierStatus() async {
        let bridge = easyTierBridge
        let snapshot = await Task.detached(priority: .utility) { () -> (Bool, Bool, [EasyTierNetworkInstanceInfo]) in
            let available = bridge.isAvailable
            guard available else { return (false, false, []) }
            let infos = (try? bridge.collectNetworkInfos()) ?? []
            return (true, bridge.isRunning, infos)
        }.value

        let (available, bridgeRunning, infos) = snapshot
        easyTierAvailable = available
        guard available else {
            easyTierDetailMessage = "未链接 EasyTier FFI 原生库"
            return
        }
        let primary = infos.first
        let running = bridgeRunning || (primary?.running ?? false)
        easyTierRunning = running
        if let v4 = infos.compactMap(\.localVirtualIpv4).first(where: { !$0.isEmpty }) {
            easyTierVirtualIpv4 = v4
        }
        let allPeers = infos.flatMap(\.peers)
        if running {
            easyTierDetailMessage = "no-tun 运行中 · 已发现 \(allPeers.count) 个节点"
        } else if let err = primary?.errorMessage, !err.isEmpty {
            easyTierDetailMessage = "EasyTier 异常：\(err)"
        } else {
            easyTierDetailMessage = "EasyTier no-tun 未启动"
        }
        rebuildEasyTierPeerRows(from: allPeers)
        rebuildUnifiedDevices()
    }

    private func configureAndAwaitNoTunTunnel(
        targetVirtualIp: String,
        sunshinePort: Int,
        agentPort: Int
    ) async -> (ready: Bool, failureReason: String?) {
        let cleanTargetIp = EasyTierPeerHelpers.stripCidrSuffix(targetVirtualIp)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTargetIp.isEmpty else {
            return (false, "目标设备缺少有效的 EasyTier 虚拟 IP。")
        }

        let bridge = easyTierBridge
        let available = await Task.detached(priority: .utility) { bridge.isAvailable }.value
        guard available else {
            return (false, "当前构建未包含 EasyTier FFI 原生库，无法建立 no-tun 隧道。")
        }
        guard let config = settings.easyTier,
              !config.networkName.isEmpty,
              !config.networkSecret.isEmpty else {
            return (false, "尚未配置 EasyTier 组网参数，请先登录同步账号或手动填写组网信息。")
        }

        let needsReconfigure = !easyTierRunning ||
            activeTunnelTargetIp?.caseInsensitiveCompare(cleanTargetIp) != .orderedSame ||
            activeTunnelSunshinePort != sunshinePort ||
            activeTunnelAgentPort != agentPort

        if needsReconfigure {
            do {
                if let mesh = settings.account?.meshConfig {
                    let assignedIp = settings.account?.assignedVirtualIpv4
                    let displayName = localDisplayName
                    try await Task.detached(priority: .utility) {
                        try bridge.reconfigure(
                            forTargetVirtualIp: cleanTargetIp,
                            sunshinePort: sunshinePort,
                            agentPort: agentPort,
                            meshConfig: mesh,
                            assignedVirtualIp: assignedIp,
                            hostname: displayName
                        )
                    }.value
                } else {
                    let noTunCfg = try buildNoTunConfig(
                        from: config,
                        targetVirtualIp: cleanTargetIp,
                        sunshinePort: sunshinePort,
                        agentPort: agentPort
                    )
                    try await Task.detached(priority: .utility) {
                        try bridge.startOrHotPatch(config: noTunCfg)
                    }.value
                }
                activeTunnelTargetIp = cleanTargetIp
                activeTunnelSunshinePort = sunshinePort
                activeTunnelAgentPort = agentPort
                easyTierRunning = true
            } catch {
                return (false, "EasyTier no-tun 端口转发配置失败：\(error.localizedDescription)")
            }
        }

        // Verify BOTH local virtual IPv4 (required for EasyTier smoltcp DataPlaneRuntime readiness)
        // AND the target peer route are present. When hot-patched on an already-running instance,
        // this succeeds on iteration 0 (~1ms). On a cold DHCP start, wait up to 12 seconds.
        var lastLocalIp: String? = nil
        var lastPeerCount = 0
        for attempt in 0..<48 {
            let infos = await Task.detached(priority: .utility) {
                (try? bridge.collectNetworkInfos()) ?? []
            }.value
            let localIpv4 = infos.compactMap(\.localVirtualIpv4)
                .map { EasyTierPeerHelpers.stripCidrSuffix($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty })
            if let localIpv4 {
                lastLocalIp = localIpv4
                easyTierVirtualIpv4 = localIpv4
            }
            let peers = infos.flatMap(\.peers)
            lastPeerCount = peers.count
            let hasPeer = peers.contains {
                !$0.isSelf && EasyTierPeerHelpers.stripCidrSuffix($0.virtualIpv4).caseInsensitiveCompare(cleanTargetIp) == .orderedSame
            }
            if localIpv4 != nil && hasPeer {
                easyTierDetailMessage = "no-tun 运行中 · 已发现 \(peers.count) 个节点"
                rebuildEasyTierPeerRows(from: peers)
                return (true, nil)
            }
            if attempt >= 2 {
                if localIpv4 == nil {
                    connectingStatusMessage = "正在等待 EasyTier 分配本机虚拟 IP…"
                } else {
                    connectingStatusMessage = "虚拟 IP \(localIpv4!) 已就绪，正在等待发现节点 \(cleanTargetIp)…"
                }
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        if let lastLocalIp {
            return (
                false,
                "EasyTier 隧道尚未发现目标节点 \(cleanTargetIp) 的路由（本机虚拟 IP：\(lastLocalIp)，已发现 \(lastPeerCount) 个节点），请确认目标主机在线并重试。"
            )
        }
        return (
            false,
            "EasyTier 尚未分配本机虚拟 IP（DHCP 初始化中，已发现 \(lastPeerCount) 个节点），请等待数秒后重试连接。"
        )
    }

    private func buildNoTunConfig(
        from config: EasyTierConfig,
        targetVirtualIp: String?,
        sunshinePort: Int,
        agentPort: Int
    ) throws -> EasyTierNoTunConfig {
        let assignedOrStatic = config.autoAssignIpv4
            ? settings.account?.assignedVirtualIpv4
            : (config.virtualIpv4 ?? settings.account?.assignedVirtualIpv4)

        return try EasyTierNoTunConfigBuilder.build(
            networkName: config.networkName,
            networkSecret: config.networkSecret,
            peerUrls: config.getEffectivePeerUrls(),
            assignedVirtualIp: assignedOrStatic,
            targetVirtualIp: targetVirtualIp,
            sunshinePort: sunshinePort,
            agentPort: agentPort,
            hostname: localDisplayName
        )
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
            rebuildEasyTierPeerRows(from: easyTierPeerRows.map(\.peer))
            showBanner("已将节点「\(name)」(\(host)) 添加至我的设备。", tone: .ready)
        } catch {
            showBanner("添加节点失败：\(error.localizedDescription)", tone: .danger)
        }
    }

    private func rebuildEasyTierPeerRows(from peers: [EasyTierPeerInfo]) {
        let localV4 = effectiveLocalVirtualIpv4
        let assignedV4 = settings.account?.assignedVirtualIpv4
        let localHost = UIDevice.current.name

        easyTierPeerRows = peers.enumerated().map { idx, peer in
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
                if isSelf { return (EasyTierPeerHelpers.connectionTypeSelf, .accent) }
                if peer.connectionType == EasyTierPeerHelpers.connectionTypeP2P { return (EasyTierPeerHelpers.connectionTypeP2P, .ready) }
                if peer.connectionType == EasyTierPeerHelpers.connectionTypeRelay { return (EasyTierPeerHelpers.connectionTypeRelay, .warning) }
                return (peer.connectionType.isEmpty ? EasyTierPeerHelpers.connectionTypeUnknown : peer.connectionType, .neutral)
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
    }

    // MARK: - Helpers

    public func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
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

    private func isPrivateMeshIp(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 100 && parts[1] >= 64 && parts[1] <= 127)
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
            if peer.connectionType == EasyTierPeerHelpers.connectionTypeP2P {
                return ("直连 P2P", .ready, false, nil)
            }
            if peer.connectionType == EasyTierPeerHelpers.connectionTypeRelay {
                return ("中继 Relay", .warning, false, nil)
            }
        }
        return (synced.sunshineReady ? "在线就绪" : "在线", synced.sunshineReady ? .ready : .accent, false, nil)
    }
}
