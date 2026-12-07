import SwiftUI
import RemoteDeskCore

public struct SettingsView: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.layoutMetrics) private var metrics

    private static let resolutionChoices: [(label: String, width: Int, height: Int)] = [
        ("1280 × 720", 1280, 720),
        ("1920 × 1080", 1920, 1080),
        ("2560 × 1440", 2560, 1440),
        ("2560 × 1600", 2560, 1600),
        ("3840 × 2160", 3840, 2160),
    ]

    private static let fpsChoices: [Int] = [30, 60, 90, 120]

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.cardSpacing) {
                appearanceCard
                defaultStreamQualityCard
                touchAndSessionCard
                deviceIdentityCard
                aboutCard
            }
            .padding(.horizontal, metrics.horizontalPadding)
            .padding(.top, metrics.verticalPadding)
            .padding(.bottom, metrics.isCompact ? 96 : metrics.verticalPadding)
        }
        .scrollContentBackground(.hidden)
        .background(LiquidGlassBackdrop())
        .navigationTitle("设置")
    }

    // MARK: - Appearance Card

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("外观主题")
                .font(.system(size: metrics.sectionTitleSize, weight: .bold))
                .foregroundStyle(palette.ink)
            Text("RemoteDesk 2.1 柔和浅色默认 / Graphite 深色模式")
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)

            Picker("主题模式", selection: $vm.themeMode) {
                ForEach(AppThemeMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
        .rdCard(padding: metrics.cardPadding)
    }

    // MARK: - Default Stream Quality Card

    private var defaultStreamQualityCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("默认串流画质与编码")
                    .font(.system(size: metrics.sectionTitleSize, weight: .bold))
                    .foregroundStyle(palette.ink)
                Text(vm.codecCapabilityHint)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
            }

            // 5 Presets: 1080p60 / 1080p120 / 2K60 / 省流 / 自定义
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    presetChip("1080p60", isSelected: is1080p60Selected) {
                        vm.applyPreset1080p60()
                    }
                    presetChip("1080p120", isSelected: vm.activeStreamOptions.preset == .ultra120) {
                        vm.applyStreamPreset(.ultra120)
                    }
                    presetChip("2K60", isSelected: vm.activeStreamOptions.preset == .high2K) {
                        vm.applyStreamPreset(.high2K)
                    }
                    presetChip("省流", isSelected: vm.activeStreamOptions.preset == .saver) {
                        vm.applyStreamPreset(.saver)
                    }
                    presetChip("自定义", isSelected: vm.activeStreamOptions.preset == .custom && !is1080p60Selected) {
                        vm.applyStreamPreset(.custom)
                    }
                }
            }

            VStack(spacing: 10) {
                HStack {
                    Text("分辨率")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Picker("分辨率", selection: Binding(
                        get: { "\(vm.activeStreamOptions.width)x\(vm.activeStreamOptions.height)" },
                        set: { raw in
                            let parts = raw.split(separator: "x").compactMap { Int($0) }
                            guard parts.count == 2 else { return }
                            var next = vm.activeStreamOptions
                            next.preset = .custom
                            next.width = parts[0]
                            next.height = parts[1]
                            vm.updateDefaultStreamOptions(next)
                        }
                    )) {
                        ForEach(Self.resolutionChoices, id: \.label) { r in
                            Text(r.label).tag("\(r.width)x\(r.height)")
                        }
                    }
                    .pickerStyle(.menu)
                }

                Divider().overlay(palette.line)

                HStack {
                    Text("目标帧率")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Picker("帧率", selection: Binding(
                        get: { vm.activeStreamOptions.fps },
                        set: { fps in
                            var next = vm.activeStreamOptions
                            next.preset = .custom
                            next.fps = fps
                            vm.updateDefaultStreamOptions(next)
                        }
                    )) {
                        ForEach(Self.fpsChoices, id: \.self) { f in
                            Text("\(f) FPS").tag(f)
                        }
                    }
                    .pickerStyle(.menu)
                }

                Divider().overlay(palette.line)

                HStack {
                    Text("视频编码")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Picker("编码", selection: Binding(
                        get: { vm.activeStreamOptions.codec },
                        set: { codec in
                            var next = vm.activeStreamOptions
                            next.preset = .custom
                            next.codec = codec
                            vm.updateDefaultStreamOptions(next)
                        }
                    )) {
                        Text("自动协商").tag(VideoCodecPreference.auto)
                        Text("H.264").tag(VideoCodecPreference.h264)
                        Text("HEVC (H.265)").tag(VideoCodecPreference.h265)
                        Text("AV1").tag(VideoCodecPreference.av1)
                    }
                    .pickerStyle(.menu)
                }
            }
            .rdSubtleCard()

            // Bitrate & CAS Sliders
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("视频码率")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Text("\(vm.activeStreamOptions.bitrateMbps) Mbps")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                }
                Slider(
                    value: Binding(
                        get: { Double(vm.activeStreamOptions.bitrateMbps) },
                        set: { val in
                            var next = vm.activeStreamOptions
                            next.preset = .custom
                            next.bitrateMbps = Int(val.rounded())
                            vm.updateDefaultStreamOptions(next)
                        }
                    ),
                    in: Double(StreamOptions.minBitrateMbps)...Double(StreamOptions.maxBitrateMbps),
                    step: 1
                )
                .tint(palette.accent)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Metal GPU CAS 锐化")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Text("\(vm.activeStreamOptions.sharpeningPercent)%")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                }
                Slider(
                    value: Binding(
                        get: { Double(vm.activeStreamOptions.sharpeningPercent) },
                        set: { val in
                            var next = vm.activeStreamOptions
                            next.sharpeningPercent = Int(val.rounded())
                            vm.updateDefaultStreamOptions(next)
                        }
                    ),
                    in: 0...100,
                    step: 1
                )
                .tint(palette.accent)
            }

            VStack(spacing: 10) {
                Toggle("硬件解码 (VideoToolbox)", isOn: Binding(
                    get: { vm.activeStreamOptions.hardwareDecoding },
                    set: { v in
                        var next = vm.activeStreamOptions
                        next.hardwareDecoding = v
                        vm.updateDefaultStreamOptions(next)
                    }
                ))
                Toggle("Full Range (0-255)", isOn: Binding(
                    get: { vm.activeStreamOptions.fullColorRange },
                    set: { v in
                        var next = vm.activeStreamOptions
                        next.fullColorRange = v
                        vm.updateDefaultStreamOptions(next)
                    }
                ))
                Toggle("10-bit HDR 色彩", isOn: Binding(
                    get: { vm.activeStreamOptions.enable10Bit },
                    set: { v in
                        var next = vm.activeStreamOptions
                        next.enable10Bit = v
                        vm.updateDefaultStreamOptions(next)
                    }
                ))
                Toggle("YUV 4:4:4 高清色度", isOn: Binding(
                    get: { vm.activeStreamOptions.enableYuv444 },
                    set: { v in
                        var next = vm.activeStreamOptions
                        next.enableYuv444 = v
                        vm.updateDefaultStreamOptions(next)
                    }
                ))
            }
            .font(.system(size: 13.5))
            .tint(palette.accent)
        }
        .rdCard(padding: metrics.cardPadding)
    }

    // MARK: - Touch & Session Preferences

    private var touchAndSessionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("触控与会话默认设置")
                .font(.system(size: metrics.sectionTitleSize, weight: .bold))
                .foregroundStyle(palette.ink)

            VStack(alignment: .leading, spacing: 6) {
                Text("默认触控交互模式")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)
                Picker("触控模式", selection: $vm.defaultTouchMode) {
                    ForEach(IOSTouchMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("鼠标模式指针灵敏度")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.ink)
                    Spacer()
                    Text(String(format: "%.2fx", vm.trackpadSensitivity))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                }
                Slider(value: $vm.trackpadSensitivity, in: 0.5...2.5, step: 0.05)
                    .tint(palette.accent)
            }

            Divider().overlay(palette.line)

            Toggle("进入远控默认横屏显示", isOn: $vm.preferLandscapeSession)
                .font(.system(size: 13.5))
                .tint(palette.accent)

            Toggle("默认显示性能 HUD 仪表盘", isOn: $vm.hudVisibleByDefault)
                .font(.system(size: 13.5))
                .tint(palette.accent)

            Toggle("自动匹配远程桌面分辨率", isOn: Binding(
                get: { vm.settings.autoMatchResolution },
                set: { vm.updateSessionPreferences(autoMatch: $0, autoClipboard: vm.settings.autoSyncClipboard) }
            ))
            .font(.system(size: 13.5))
            .tint(palette.accent)

            Toggle("开启双向剪贴板同步", isOn: Binding(
                get: { vm.settings.autoSyncClipboard },
                set: { vm.updateSessionPreferences(autoMatch: vm.settings.autoMatchResolution, autoClipboard: $0) }
            ))
            .font(.system(size: 13.5))
            .tint(palette.accent)
        }
        .rdCard(padding: metrics.cardPadding)
    }

    // MARK: - Device Identity Card

    private var deviceIdentityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本机主控端标识")
                .font(.system(size: metrics.sectionTitleSize, weight: .bold))
                .foregroundStyle(palette.ink)

            HStack(spacing: 8) {
                TextField("设备显示名称", text: $vm.localHostRenameInput)
                    .textFieldStyle(RDTextFieldStyle())
                Button("保存名称") {
                    vm.saveLocalDeviceName()
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 14, verticalPadding: 10))
            }

            Text("设备密钥：\(vm.localDeviceKey)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.muted)
                .lineLimit(1)
        }
        .rdCard(padding: metrics.cardPadding)
    }

    // MARK: - About Card

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("关于 RemoteDesk iOS")
                    .font(.system(size: metrics.sectionTitleSize, weight: .bold))
                    .foregroundStyle(palette.ink)
                Spacer()
                RDStatusBadge("v\(MobileAppViewModel.appVersion)", tone: .accent)
            }

            HStack(spacing: 8) {
                RDStatusBadge(vm.streamCoreAvailable ? "StreamCore 就绪" : "StreamCore 待链接", tone: vm.streamCoreAvailable ? .ready : .warning)
                RDStatusBadge(vm.easyTierAvailable ? "EasyTier no-tun 就绪" : "EasyTier 待链接", tone: vm.easyTierAvailable ? .ready : .warning)
            }

            Text("手势指南：触控模式支持单指轻触左键、单指直接按住拖拽/框选、原地长按或双指轻触右键、双指滑动滚轮、双指捏合缩放、三指拖动平移缩放画面；鼠标模式支持单指移动指针、轻触左键、双击按住拖拽。")
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .rdCard(padding: metrics.cardPadding)
    }

    // MARK: - Helpers

    private var is1080p60Selected: Bool {
        vm.activeStreamOptions.preset == .custom &&
        vm.activeStreamOptions.width == 1920 &&
        vm.activeStreamOptions.height == 1080 &&
        vm.activeStreamOptions.fps == 60 &&
        vm.activeStreamOptions.bitrateMbps == 22
    }

    @ViewBuilder
    private func presetChip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(RDQuietButtonStyle(horizontalPadding: 13, verticalPadding: 7, isSelected: isSelected))
    }
}
