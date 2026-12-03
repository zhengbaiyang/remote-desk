import SwiftUI
import RemoteDeskCore

public struct SidebarView: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.palette) private var palette

    public init() {}

    public var body: some View {
        ZStack {
            VisualEffectView(material: .sidebar, blendingMode: .behindWindow)
                .ignoresSafeArea()

            palette.rail.opacity(palette.isDark ? 0.45 : 0.35)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 14) {
                // Brand Header
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [palette.accentGradientTop, palette.accentGradientBottom],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 32, height: 32)
                            .shadow(color: palette.accent.opacity(0.28), radius: 5, x: 0, y: 2)

                        Image(systemName: "display.2")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text("RemoteDesk")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.ink)
                        Text("v\(AppViewModel.appVersion) · macOS")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.muted)
                    }

                    Spacer()

                    Button {
                        vm.toggleLightDarkTheme()
                    } label: {
                        Image(systemName: palette.isDark ? "sun.max.fill" : "moon.fill")
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(RDQuietButtonStyle(horizontalPadding: 7, verticalPadding: 6))
                    .help("切换浅色 / Graphite 深色主题")
                }
                .padding(.horizontal, 4)
                .padding(.top, 2)

                // 4-Tab Navigation Pills
                VStack(spacing: 4) {
                    ForEach(SidebarTab.allCases) { tab in
                        navPillButton(for: tab)
                    }
                }

                Spacer(minLength: 10)

                // Bottom Compact Status Cards
                VStack(spacing: 8) {
                    // Local Identity Card
                    Button {
                        vm.selectedTab = .host
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("本机设备")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(palette.muted)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(palette.muted.opacity(0.7))
                            }
                            Text(vm.localDisplayName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Text(vm.localPrimaryIpDisplay)
                                .font(.system(size: 11))
                                .foregroundStyle(palette.muted)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.card.opacity(palette.isDark ? 0.65 : 0.72))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(palette.line, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    // Account Sync Card
                    Button {
                        vm.selectedTab = .network
                    } label: {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(vm.isLoggedIn ? palette.ready : (vm.hasUnreadableLegacySession ? palette.warning : palette.muted.opacity(0.45)))
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.isLoggedIn
                                     ? (vm.settings.account?.username ?? "已登录")
                                     : (vm.hasUnreadableLegacySession ? "需重新登录" : "登录同步账号"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                Text(vm.isLoggedIn
                                     ? (vm.onlineRemoteDeviceCount > 0
                                        ? "\(vm.onlineRemoteDeviceCount) 台在线 · \(vm.effectiveLocalVirtualIpv4 ?? "已同步")"
                                        : (vm.effectiveLocalVirtualIpv4 ?? "自动组网已开启"))
                                     : (vm.hasUnreadableLegacySession ? "凭据已升级，点击重登" : "免配置自动组网"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(vm.hasUnreadableLegacySession ? palette.warning : palette.muted)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.card.opacity(palette.isDark ? 0.65 : 0.72))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(palette.line, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)

                    // 3-Dot Engine Readiness Card (StreamCore · Sunshine · EasyTier)
                    Button {
                        vm.selectedTab = .engines
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(readinessDotColor)
                                    .frame(width: 7, height: 7)
                                Text("核心就绪 \(vm.readyEngineCount)/3")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                Spacer()
                                Text(MacCpuArchitecture.current.rawValue)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(palette.muted)
                            }

                            HStack(spacing: 10) {
                                readinessSubDot("Core", ready: vm.streamCoreAvailable, critical: true)
                                readinessSubDot("Sunshine", ready: vm.isSunshineReady, critical: false)
                                readinessSubDot("EasyTier", ready: vm.isEasyTierReady, critical: false)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.card.opacity(palette.isDark ? 0.65 : 0.72))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(palette.line, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 14)
        }
        .frame(width: 236)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(palette.line)
                .frame(width: 1)
        }
    }

    private var readinessDotColor: Color {
        if vm.readyEngineCount == 3 { return palette.ready }
        if vm.readyEngineCount >= 1 { return palette.warning }
        return palette.danger
    }

    @ViewBuilder
    private func readinessSubDot(_ label: String, ready: Bool, critical: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(ready ? palette.ready : (critical ? palette.danger : palette.warning))
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.muted)
        }
    }

    @ViewBuilder
    private func navPillButton(for tab: SidebarTab) -> some View {
        let isSelected = vm.selectedTab == tab
        Button {
            withAnimation(.easeOut(duration: 0.14)) {
                vm.selectedTab = tab
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? palette.accent : palette.muted)
                    .frame(width: 18)

                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? palette.ink : palette.ink.opacity(0.84))

                Spacer()

                navAccessory(for: tab)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? palette.navActivePill : Color.clear)
                    .shadow(color: isSelected ? Color.black.opacity(palette.isDark ? 0.20 : 0.05) : .clear, radius: 4, x: 0, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? palette.navActivePillBorder : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func navAccessory(for tab: SidebarTab) -> some View {
        switch tab {
        case .remote:
            Text("\(vm.unifiedDevices.count) 台")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.muted)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(palette.surfaceSubtle))
        case .network:
            Circle()
                .fill(vm.easyTierStatus.running ? palette.ready : (vm.isLoggedIn ? palette.accent : palette.muted.opacity(0.4)))
                .frame(width: 7, height: 7)
        case .host:
            Circle()
                .fill(vm.sunshineRunning ? palette.ready : (vm.hostModeEnabled ? palette.warning : palette.muted.opacity(0.4)))
                .frame(width: 7, height: 7)
        case .engines:
            Text("\(vm.readyEngineCount)/3")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(palette.muted)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(palette.surfaceSubtle))
        }
    }
}
