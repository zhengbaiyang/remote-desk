import SwiftUI
import RemoteDeskCore

public struct EnginesSettingsView: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.palette) private var palette

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                engineHubCard
                preferencesAndMirrorCard
                appUpdateCard
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }

    // MARK: - Core Engines Hub

    private var engineHubCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("核心运行引擎管理")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(palette.ink)
                        RDStatusBadge("macOS \(MacCpuArchitecture.current.rawValue)", tone: .accent)
                    }
                    Text("一键从 GitHub 拉取适配当前 Mac 架构的发行版，或导入本地 .zip / .tar.gz / .dmg / 二进制部署 Sunshine 与 EasyTier")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                }
                Spacer()
                Button {
                    vm.rescanAllEngines()
                    vm.refreshStreamCoreCapabilities()
                    vm.showBanner("已完成本机引擎与 StreamCore 状态扫描。", tone: .ready)
                } label: {
                    Label("重新检测", systemImage: "arrow.clockwise")
                }
                .buttonStyle(RDQuietButtonStyle())
            }

            engineCard(vm.sunshineEngineStatus)
            engineCard(vm.easyTierEngineStatus)
        }
        .rdCard()
    }

    @ViewBuilder
    private func engineCard(_ status: EngineStatus) -> some View {
        let kind = status.descriptor.kind
        let progress = vm.engineProgress[kind] ?? EngineCardProgressState()
        let stateLabel: String = {
            if progress.isInstalling { return "安装中…" }
            switch status.state {
            case .managedInstalled: return "托管已安装"
            case .systemInstalled: return "系统已安装"
            case .installing: return "安装中…"
            case .notInstalled: return "未安装"
            case .plannedPhase2: return "规划中"
            }
        }()
        let stateTone: RDStatusBadge.Tone = {
            if progress.isInstalling { return .accent }
            switch status.state {
            case .managedInstalled, .systemInstalled: return .ready
            case .installing: return .accent
            default: return .neutral
            }
        }()

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 8) {
                    Text(status.descriptor.displayName)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(palette.ink)
                    RDStatusBadge(status.descriptor.roleTag, tone: .accent)
                    if let ver = status.installedVersion, !ver.isEmpty {
                        Text(ver)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.muted)
                    }
                }
                Spacer()
                RDStatusBadge(stateLabel, tone: stateTone)
            }

            Text(status.descriptor.description)
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)

            Text(status.executablePath ?? (status.detailMessage ?? "尚未安装"))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.muted)
                .lineLimit(1)

            if progress.isInstalling {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(progress.stage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.ink)
                        Spacer()
                        if let pct = progress.percentage {
                            Text(String(format: "%.0f%%", pct))
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.accent)
                        }
                    }
                    if let pct = progress.percentage {
                        ProgressView(value: pct, total: 100)
                            .tint(palette.accent)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 8) {
                Button("一键安装 (GitHub)") {
                    Task { await vm.installEngineFromGitHub(kind) }
                }
                .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 12, verticalPadding: 6))
                .disabled(progress.isInstalling)

                Button("导入本地包") {
                    vm.importEngineFromLocalFile(kind)
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 11, verticalPadding: 6))
                .disabled(progress.isInstalling)

                Button("指定可执行文件") {
                    vm.selectCustomEngineExecutable(kind)
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 11, verticalPadding: 6))

                if status.state == .managedInstalled {
                    Button("卸载托管版") {
                        vm.uninstallManagedEngine(kind)
                    }
                    .buttonStyle(RDDangerButtonStyle(horizontalPadding: 11, verticalPadding: 6))
                }

                Spacer()

                Button("打开发布页") {
                    vm.openEngineReleases(kind)
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 11, verticalPadding: 6))
            }
        }
        .rdSubtleCard(padding: 14, cornerRadius: 11)
    }

    // MARK: - Appearance, Session Preferences & Mirror Card

    private var preferencesAndMirrorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("外观、远控偏好与下载镜像")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(palette.ink)

            HStack(spacing: 12) {
                // Theme Mode Picker (Light / Dark / System)
                VStack(alignment: .leading, spacing: 6) {
                    Text("外观主题")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("Oink 浅色 / Graphite 深色 / 跟随系统")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                    Picker("", selection: $vm.themeMode) {
                        ForEach(AppThemeMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .rdSubtleCard()

                // Auto Match Resolution
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动匹配远程分辨率")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Text("连接前自动调整被控端分辨率")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { vm.settings.autoMatchResolution },
                        set: { v in vm.updateSessionPreferences(autoMatch: v, autoClipboard: vm.settings.autoSyncClipboard) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .rdSubtleCard()

                // Bidirectional Clipboard
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("双向剪贴板同步")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Text("自动同步远控文本与截图")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { vm.settings.autoSyncClipboard },
                        set: { v in vm.updateSessionPreferences(autoMatch: vm.settings.autoMatchResolution, autoClipboard: v) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .rdSubtleCard()
            }

            HStack(spacing: 8) {
                TextField("GitHub 加速镜像前缀（可选，例如 https://gh-proxy.com/）", text: $vm.mirrorPrefixInput)
                    .textFieldStyle(RDTextFieldStyle())
                Button("保存镜像") {
                    vm.saveMirrorPrefix()
                }
                .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 14, verticalPadding: 7))
                Button("清空") {
                    vm.clearMirrorPrefix()
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))
            }

            if let fb = vm.mirrorFeedback, !fb.isEmpty {
                Text(fb)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
            }
        }
        .rdCard()
    }

    // MARK: - GitHub Release Updater Card

    private var appUpdateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 10) {
                    Text("RemoteDesk \(AppViewModel.appVersion)")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(palette.ink)
                    RDStatusBadge("GitHub Release (.dmg / .zip)", tone: .accent)
                }
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        Task { await vm.checkForUpdates() }
                    } label: {
                        HStack(spacing: 6) {
                            if vm.isCheckingUpdate {
                                ProgressView().controlSize(.small).tint(.white)
                            }
                            Text("检查更新")
                        }
                    }
                    .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 14, verticalPadding: 7))
                    .disabled(vm.isCheckingUpdate || vm.isDownloadingUpdate)

                    if let rel = vm.latestReleaseResult, rel.isUpdateAvailable, rel.setupAsset != nil {
                        Button("下载更新") {
                            Task { await vm.downloadLatestUpdate() }
                        }
                        .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))
                        .disabled(vm.isDownloadingUpdate)
                    }

                    if vm.downloadedInstallerURL != nil {
                        Button("在 Finder 中显示") {
                            vm.openDownloadedInstaller()
                        }
                        .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))
                    }

                    Button("打开发布页") {
                        vm.openUpdateReleasePage()
                    }
                    .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))
                }
            }

            HStack(spacing: 8) {
                TextField("zhengbaiyang/remote-desk", text: $vm.updateRepoInput)
                    .textFieldStyle(RDTextFieldStyle())
                Button("保存仓库") {
                    vm.saveUpdateRepository()
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))
                Button("默认") {
                    vm.resetUpdateRepository()
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))
            }

            Text(vm.updateStatusText)
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)

            if vm.isDownloadingUpdate, let prog = vm.updateDownloadProgress {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(prog.stage)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.ink)
                        Spacer()
                        if let pct = prog.percentage {
                            Text(String(format: "%.1f%%", pct))
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.accent)
                        }
                    }
                    if let pct = prog.percentage {
                        ProgressView(value: pct, total: 100)
                            .tint(palette.accent)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }

            if let rel = vm.latestReleaseResult, !rel.releaseNotes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(rel.releaseName) 更新说明")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text(rel.releaseNotes)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                        .lineLimit(8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .rdSubtleCard()
            }
        }
        .rdCard()
    }
}
