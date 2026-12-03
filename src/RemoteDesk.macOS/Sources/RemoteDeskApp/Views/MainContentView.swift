import SwiftUI

public struct MainContentView: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    private var activePalette: AppPalette {
        switch vm.themeMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return AppPalette.forScheme(colorScheme)
        }
    }

    public var body: some View {
        let palette = activePalette
        HStack(spacing: 0) {
            SidebarView()

            VStack(spacing: 0) {
                if let banner = vm.bannerMessage, !banner.isEmpty {
                    globalStatusBanner(message: banner, palette: palette)
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                Group {
                    switch vm.selectedTab {
                    case .remote:
                        RemoteControlView()
                    case .network:
                        NetworkNodeView()
                    case .host:
                        HostControlView()
                    case .engines:
                        EnginesSettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.windowSurface)
        }
        .environment(\.palette, palette)
        .frame(minWidth: 960, minHeight: 640)
        .preferredColorScheme(preferredScheme)
        .animation(.easeOut(duration: 0.18), value: vm.bannerMessage)
        .onChange(of: vm.selectedTab) { newTab in
            if (newTab == .remote || newTab == .network) && vm.isLoggedIn && vm.syncedDevices.isEmpty {
                Task { await vm.performCloudCheckin(silent: true) }
            }
        }
    }

    private var preferredScheme: ColorScheme? {
        switch vm.themeMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    @ViewBuilder
    private func globalStatusBanner(message: String, palette: AppPalette) -> some View {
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
                .font(.system(size: 12.5))
                .foregroundStyle(palette.ink)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("关闭") {
                vm.dismissBanner()
            }
            .buttonStyle(RDQuietButtonStyle(horizontalPadding: 9, verticalPadding: 4))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }
}
