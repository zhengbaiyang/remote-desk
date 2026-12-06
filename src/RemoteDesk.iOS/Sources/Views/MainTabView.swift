import SwiftUI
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
        case .settings: return "gearshape.fill"
        }
    }
}

public struct MainTabView: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTab: MobileTab = .devices

    public init() {}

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

            if let banner = vm.bannerMessage, !banner.isEmpty {
                globalBanner(message: banner, palette: palette)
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
        .animation(.easeOut(duration: 0.2), value: vm.bannerMessage)
        .onChange(of: selectedTab) { newTab in
            if (newTab == .devices || newTab == .network) && vm.isLoggedIn && vm.syncedDevices.isEmpty {
                Task { await vm.performCloudCheckin(silent: true) }
            }
        }
    }

    // MARK: - iPhone Compact TabView

    @ViewBuilder
    private func iPhoneTabView(palette: MobilePalette) -> some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                DevicesView(onSwitchToNetworkTab: { selectedTab = .network })
                    .background(palette.windowSurface.ignoresSafeArea())
            }
            .tabItem {
                Label(MobileTab.devices.title, systemImage: MobileTab.devices.iconName)
            }
            .tag(MobileTab.devices)

            NavigationStack {
                NetworkAccountView(onSwitchToDevicesTab: { selectedTab = .devices })
                    .background(palette.windowSurface.ignoresSafeArea())
            }
            .tabItem {
                Label(MobileTab.network.title, systemImage: MobileTab.network.iconName)
            }
            .tag(MobileTab.network)

            NavigationStack {
                SettingsView()
                    .background(palette.windowSurface.ignoresSafeArea())
            }
            .tabItem {
                Label(MobileTab.settings.title, systemImage: MobileTab.settings.iconName)
            }
            .tag(MobileTab.settings)
        }
        .tint(palette.accent)
    }

    // MARK: - iPad Regular NavigationSplitView

    @ViewBuilder
    private func iPadSplitView(palette: MobilePalette) -> some View {
        NavigationSplitView {
            List(selection: Binding<MobileTab?>(
                get: { selectedTab },
                set: { if let val = $0 { selectedTab = val } }
            )) {
                Section("RemoteDesk 2.1") {
                    ForEach(MobileTab.allCases) { tab in
                        NavigationLink(value: tab) {
                            Label(tab.title, systemImage: tab.iconName)
                                .font(.system(size: 15, weight: .medium))
                        }
                    }
                }

                Section("状态概览") {
                    HStack {
                        Text("同步账号")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.muted)
                        Spacer()
                        RDStatusBadge(vm.isLoggedIn ? "已登录" : "未登录", tone: vm.isLoggedIn ? .ready : .neutral)
                    }
                    HStack {
                        Text("虚拟组网")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.muted)
                        Spacer()
                        RDStatusBadge(vm.easyTierRunning ? "no-tun" : "待命", tone: vm.easyTierRunning ? .ready : .neutral)
                    }
                    if let vip = vm.effectiveLocalVirtualIpv4 {
                        HStack {
                            Text("虚拟 IP")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.muted)
                            Spacer()
                            Text(vip)
                                .font(.system(size: 12, design: .monospaced))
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
                .background(palette.windowSurface.ignoresSafeArea())
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(palette.accent)
    }

    // MARK: - Global Status Banner

    @ViewBuilder
    private func globalBanner(message: String, palette: MobilePalette) -> some View {
        let dotColor: Color = {
            switch vm.bannerTone {
            case .ready: return palette.ready
            case .warning: return palette.warning
            case .danger: return palette.danger
            case .purple: return palette.purple
            case .accent: return palette.accent
            case .neutral: return palette.muted
            }
        }()

        HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.ink)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                vm.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.muted)
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.card)
                .shadow(color: Color.black.opacity(0.14), radius: 12, x: 0, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func connectingOverlay(message: String, palette: MobilePalette) -> some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                    .tint(palette.accent)
                Text(message)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 22)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(palette.card)
                    .shadow(color: Color.black.opacity(0.25), radius: 18, x: 0, y: 6)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            )
            .padding(32)
        }
    }
}
