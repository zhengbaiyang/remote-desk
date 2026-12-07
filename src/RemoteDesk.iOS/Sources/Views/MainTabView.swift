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
        case .settings: return "gearshape.fill"
        }
    }
}

public struct MainTabView: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTab: MobileTab = .devices
    @Namespace private var tabGlassNamespace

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

        ZStack(alignment: .bottom) {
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
                    .padding(.bottom, metrics.isCompact ? 76 : 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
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
        .animation(.spring(response: 0.30, dampingFraction: 0.84), value: vm.bannerMessage)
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

    // MARK: - iPhone Compact Floating Liquid Glass Tab Bar

    @ViewBuilder
    private func iPhoneTabView(palette: MobilePalette) -> some View {
        ZStack(alignment: .bottom) {
            LiquidGlassBackdrop()

            Group {
                switch selectedTab {
                case .devices:
                    NavigationStack {
                        DevicesView(onSwitchToNetworkTab: { selectedTab = .network })
                    }
                case .network:
                    NavigationStack {
                        NetworkAccountView(onSwitchToDevicesTab: { selectedTab = .devices })
                    }
                case .settings:
                    NavigationStack {
                        SettingsView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            floatingLiquidGlassTabBar(palette: palette)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
        }
        .tint(palette.accent)
    }

    @ViewBuilder
    private func floatingLiquidGlassTabBar(palette: MobilePalette) -> some View {
        HStack(spacing: 4) {
            ForEach(MobileTab.allCases) { tab in
                let isSelected = (selectedTab == tab)
                Button {
                    if selectedTab != tab {
                        let generator = UISelectionFeedbackGenerator()
                        generator.prepare()
                        generator.selectionChanged()
                    }
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                        selectedTab = tab
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.iconName)
                            .font(.system(size: 17, weight: isSelected ? .semibold : .regular))
                        Text(tab.title)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(
                        isSelected
                            ? (palette.isDark ? Color(hex: 0x5AC8FA) : palette.accent)
                            : palette.muted
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if isSelected {
                            let lensShape = Capsule(style: .continuous)
                            ZStack {
                                lensShape.fill(.ultraThinMaterial)
                                lensShape.fill(palette.accent.opacity(palette.isDark ? 0.22 : 0.13))
                                lensShape.fill(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(palette.isDark ? 0.16 : 0.55),
                                            Color.clear
                                        ],
                                        startPoint: .top,
                                        endPoint: .center
                                    )
                                )
                            }
                            .overlay(
                                lensShape.strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            palette.isDark ? Color.white.opacity(0.42) : Color.white.opacity(0.88),
                                            palette.accent.opacity(palette.isDark ? 0.25 : 0.18),
                                            palette.isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.42)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 0.85
                                )
                            )
                            .matchedGeometryEffect(id: "rdTabGlassLens", in: tabGlassNamespace)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .liquidGlassCapsule()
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
            .scrollContentBackground(.hidden)
            .background(LiquidGlassBackdrop())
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
        .liquidGlassCapsule()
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
            .modifier(LiquidGlassCardModifier(padding: 0, cornerRadius: 24))
            .padding(32)
        }
    }
}
