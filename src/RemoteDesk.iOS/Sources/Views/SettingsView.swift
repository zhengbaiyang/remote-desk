import SwiftUI
import RemoteDeskCore

public struct SettingsView: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette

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
        Form {
            appearanceSection
            defaultStreamQualitySection
            touchAndSessionSection
            deviceIdentitySection
            aboutSection
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
    }

    // MARK: - Appearance Section

    private var appearanceSection: some View {
        Section {
            Picker("主题模式", selection: $vm.themeMode) {
                ForEach(AppThemeMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("外观主题")
        } footer: {
            Text("支持浅色、深色或自动跟随系统外观。")
        }
    }

    // MARK: - Default Stream Quality Section

    private var defaultStreamQualitySection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                RDGlassContainer(spacing: 8) {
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
                    .padding(.vertical, 4)
                }
            }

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

            Picker("目标帧率", selection: Binding(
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

            Picker("视频编码", selection: Binding(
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

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("视频码率")
                    Spacer()
                    Text("\(vm.activeStreamOptions.bitrateMbps) Mbps")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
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
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Metal GPU CAS 锐化")
                    Spacer()
                    Text("\(vm.activeStreamOptions.sharpeningPercent)%")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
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
            }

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
        } header: {
            Text("默认串流画质与编码")
        } footer: {
            Text(vm.codecCapabilityHint)
        }
    }

    // MARK: - Touch & Session Preferences Section

    private var touchAndSessionSection: some View {
        Section("触控与会话默认设置") {
            VStack(alignment: .leading, spacing: 8) {
                Text("默认触控交互模式")
                    .font(.subheadline)
                    .foregroundStyle(palette.muted)
                Picker("触控模式", selection: $vm.defaultTouchMode) {
                    ForEach(IOSTouchMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("鼠标模式指针灵敏度")
                    Spacer()
                    Text(String(format: "%.2fx", vm.trackpadSensitivity))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.accent)
                }
                Slider(value: $vm.trackpadSensitivity, in: 0.5...2.5, step: 0.05)
            }

            Toggle("进入远控默认横屏显示", isOn: $vm.preferLandscapeSession)

            Toggle("默认显示性能 HUD 仪表盘", isOn: $vm.hudVisibleByDefault)

            Toggle("自动匹配远程桌面分辨率", isOn: Binding(
                get: { vm.settings.autoMatchResolution },
                set: { vm.updateSessionPreferences(autoMatch: $0, autoClipboard: vm.settings.autoSyncClipboard) }
            ))

            Toggle("开启双向剪贴板同步", isOn: Binding(
                get: { vm.settings.autoSyncClipboard },
                set: { vm.updateSessionPreferences(autoMatch: vm.settings.autoMatchResolution, autoClipboard: $0) }
            ))
        }
    }

    // MARK: - Device Identity Section

    private var deviceIdentitySection: some View {
        Section {
            HStack(spacing: 10) {
                TextField("设备显示名称", text: $vm.localHostRenameInput)
                Button {
                    vm.saveLocalDeviceName()
                } label: {
                    Text("保存名称")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                }
                .rdGlassButton(tint: palette.accent)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
            }

            LabeledContent("设备密钥") {
                Text(vm.localDeviceKey)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
        } header: {
            Text("本机主控端标识")
        }
    }

    // MARK: - About Section

    private var aboutSection: some View {
        Section {
            LabeledContent("版本") {
                RDStatusBadge("v\(MobileAppViewModel.appVersion)", tone: .accent)
            }

            LabeledContent("StreamCore 引擎") {
                RDStatusBadge(
                    vm.streamCoreAvailable ? "就绪" : "待链接",
                    tone: vm.streamCoreAvailable ? .ready : .warning
                )
            }

            LabeledContent("EasyTier no-tun") {
                RDStatusBadge(
                    vm.easyTierAvailable ? "就绪" : "待链接",
                    tone: vm.easyTierAvailable ? .ready : .warning
                )
            }
        } header: {
            Text("关于 RemoteDesk iOS")
        } footer: {
            Text("手势指南：触控模式支持单指轻触左键、单指直接按住拖拽/框选、原地长按或双指轻触右键、双指滑动滚轮、双指捏合缩放、三指拖动平移缩放画面；鼠标模式支持单指移动指针、轻触左键、双击按住拖拽。")
        }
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
        if isSelected {
            Button(action: action) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .rdGlassProminentButton(tint: palette.accent)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        } else {
            Button(action: action) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            .rdGlassButton()
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}
