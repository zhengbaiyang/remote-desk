import SwiftUI
import UIKit
import RemoteDeskCore

public enum MobileTab: String, CaseIterable, Identifiable, Sendable {
    case devices
    case network
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .devices: return "我的设备"
        case .network: return "网络与账号"
        case .settings: return "设置"
        }
    }

    public var iconName: String {
        switch self {
        case .devices: return "desktopcomputer"
        case .network: return "network"
        case .settings: return "gearshape"
        }
    }
}

public struct MainTabView: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTab: MobileTab

    public init() {
        #if targetEnvironment(simulator)
        if let raw = ProcessInfo.processInfo.environment["REMOTEDESK_INITIAL_TAB"],
           let tab = MobileTab(rawValue: raw) {
            _selectedTab = State(initialValue: tab)
            return
        }
        #endif
        _selectedTab = State(initialValue: .devices)
    }

    private var activePalette: MobilePalette {
        switch vm.themeMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return MobilePalette.forScheme(systemColorScheme)
        }
    }

    private var preferredScheme: ColorScheme? {
        switch vm.themeMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    private var hasActiveBanner: Bool {
        guard let msg = vm.bannerMessage else { return false }
        return !msg.isEmpty
    }

    private var usesBottomAccessoryBanner: Bool {
        if #available(iOS 26.1, *) {
            return horizontalSizeClass != .regular
        }
        return false
    }

    public var body: some View {
        let palette = activePalette
        let metrics = MobileLayoutMetrics(horizontalSizeClass: horizontalSizeClass)

        ZStack(alignment: .top) {
            Group {
                if horizontalSizeClass == .regular {
                    iPadSplitView(palette: palette)
                } else {
                    iPhoneTabView(palette: palette)
                }
            }

            if !usesBottomAccessoryBanner, let banner = vm.bannerMessage, !banner.isEmpty {
                floatingBannerPill(message: banner, palette: palette)
                    .padding(.horizontal, metrics.horizontalPadding)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }

            if vm.isConnectingOrPairing, let msg = vm.connectingStatusMessage {
                connectingOverlay(message: msg, palette: palette)
                    .zIndex(20)
            }
        }
        .environment(\.palette, palette)
        .environment(\.layoutMetrics, metrics)
        .preferredColorScheme(preferredScheme)
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: vm.bannerMessage)
        .task(id: vm.bannerMessage) {
            guard let msg = vm.bannerMessage, !msg.isEmpty else { return }
            guard vm.bannerTone != .danger else { return }
            do {
                try await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                if vm.bannerMessage == msg {
                    vm.dismissBanner()
                }
            } catch {
                // Cancelled when banner is dismissed or replaced.
            }
        }
        .onChange(of: selectedTab) { newTab in
            if (newTab == .devices || newTab == .network) && vm.isLoggedIn && vm.syncedDevices.isEmpty {
                Task { await vm.performCloudCheckin(silent: true) }
            }
        }
    }

    // MARK: - iPhone Native Liquid Glass TabView

    @ViewBuilder
    private func iPhoneTabView(palette: MobilePalette) -> some View {
        if #available(iOS 26.1, *) {
            modernLiquidGlassTabView
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: hasActiveBanner) {
                    if let banner = vm.bannerMessage, !banner.isEmpty {
                        bannerAccessoryContent(message: banner, palette: palette)
                    }
                }
                .tint(palette.accent)
        } else if #available(iOS 26.0, *) {
            modernLiquidGlassTabView
                .tabBarMinimizeBehavior(.onScrollDown)
                .tint(palette.accent)
        } else {
            legacyTabView
                .tint(palette.accent)
        }
    }

    @available(iOS 26.0, *)
    private var modernLiquidGlassTabView: some View {
        TabView(selection: $selectedTab) {
            Tab(MobileTab.devices.title, systemImage: MobileTab.devices.iconName, value: MobileTab.devices) {
                NavigationStack {
                    DevicesView(onSwitchToNetworkTab: { selectedTab = .network })
                }
            }

            Tab(MobileTab.network.title, systemImage: MobileTab.network.iconName, value: MobileTab.network) {
                NavigationStack {
                    NetworkAccountView(onSwitchToDevicesTab: { selectedTab = .devices })
                }
            }

            Tab(MobileTab.settings.title, systemImage: MobileTab.settings.iconName, value: MobileTab.settings) {
                NavigationStack {
                    SettingsView()
                }
            }
        }
    }

    private var legacyTabView: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                DevicesView(onSwitchToNetworkTab: { selectedTab = .network })
            }
            .tabItem {
                Label(MobileTab.devices.title, systemImage: MobileTab.devices.iconName)
            }
            .tag(MobileTab.devices)

            NavigationStack {
                NetworkAccountView(onSwitchToDevicesTab: { selectedTab = .devices })
            }
            .tabItem {
                Label(MobileTab.network.title, systemImage: MobileTab.network.iconName)
            }
            .tag(MobileTab.network)

            NavigationStack {
                SettingsView()
            }
            .tabItem {
                Label(MobileTab.settings.title, systemImage: MobileTab.settings.iconName)
            }
            .tag(MobileTab.settings)
        }
    }

    // MARK: - iPad Native NavigationSplitView (Liquid Glass Floating Sidebar on iOS 26+)

    @ViewBuilder
    private func iPadSplitView(palette: MobilePalette) -> some View {
        NavigationSplitView {
            List(selection: Binding<MobileTab?>(
                get: { selectedTab },
                set: { if let val = $0 { selectedTab = val } }
            )) {
                Section("RemoteDesk") {
                    ForEach(MobileTab.allCases) { tab in
                        NavigationLink(value: tab) {
                            Label(tab.title, systemImage: tab.iconName)
                        }
                    }
                }

                Section("状态概览") {
                    LabeledContent("同步账号") {
                        RDStatusBadge(vm.isLoggedIn ? "已登录" : "未登录", tone: vm.isLoggedIn ? .ready : .neutral)
                    }
                    LabeledContent("虚拟组网") {
                        RDStatusBadge(vm.easyTierRunning ? "no-tun" : "待命", tone: vm.easyTierRunning ? .ready : .neutral)
                    }
                    if let vip = vm.effectiveLocalVirtualIpv4 {
                        LabeledContent("虚拟 IP") {
                            Text(vip)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.accent)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("RemoteDesk")
        } detail: {
            NavigationStack {
                Group {
                    switch selectedTab {
                    case .devices:
                        DevicesView(onSwitchToNetworkTab: { selectedTab = .network })
                    case .network:
                        NetworkAccountView(onSwitchToDevicesTab: { selectedTab = .devices })
                    case .settings:
                        SettingsView()
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(palette.accent)
    }

    // MARK: - Native Liquid Glass Status Banner & Connecting HUD

    private func bannerToneColor(palette: MobilePalette) -> Color {
        switch vm.bannerTone {
        case .ready: return palette.ready
        case .warning: return palette.warning
        case .danger: return palette.danger
        case .purple: return palette.purple
        case .accent: return palette.accent
        case .neutral: return palette.muted
        }
    }

    @ViewBuilder
    private func bannerAccessoryContent(message: String, palette: MobilePalette) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(bannerToneColor(palette: palette))
                .frame(width: 8, height: 8)
            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                vm.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func floatingBannerPill(message: String, palette: MobilePalette) -> some View {
        bannerAccessoryContent(message: message, palette: palette)
            .padding(.vertical, 4)
            .rdLiquidGlass(in: Capsule(style: .continuous), interactive: true)
    }

    @ViewBuilder
    private func connectingOverlay(message: String, palette: MobilePalette) -> some View {
        ZStack {
            Color.black.opacity(0.28).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                    .tint(palette.accent)
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .rdLiquidGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
