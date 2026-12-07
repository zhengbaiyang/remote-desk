import SwiftUI
import RemoteDeskCore

public struct RemoteControlView: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.palette) private var palette

    private static let resolutionChoices: [(label: String, width: Int, height: Int)] = [
        ("1280 × 720", 1280, 720),
        ("1920 × 1080", 1920, 1080),
        ("2560 × 1440", 2560, 1440),
        ("2560 × 1600", 2560, 1600),
        ("3840 × 2160", 3840, 2160),
    ]

    private static let fpsChoices: [Int] = [30, 60, 90, 120, 144, 240]

    public init() {}

    public var body: some View {
        HStack(spacing: 16) {
            // Left Unified Device List Pane
            deviceListPane
                .frame(width: 306)

            // Right Detail & Stream Quality Pane
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let device = vm.selectedDevice {
                        deviceHeaderCard(device)
                        streamQualityCard
                    } else {
                        emptyDevicePlaceholder
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .sheet(isPresented: $vm.isPresentingDeviceSheet) {
            ManualDeviceEditorSheet(editingDevice: vm.editingManualDevice)
                .environmentObject(vm)
                .environment(\.palette, palette)
        }
        .alert(
            "确认移除设备",
            isPresented: Binding(
                get: { vm.pendingDeleteDevice != nil },
                set: { if !$0 { vm.pendingDeleteDevice = nil } }
            ),
            presenting: vm.pendingDeleteDevice
        ) { item in
            Button("确认移除", role: .destructive) {
                Task { await vm.confirmDeleteDevice(item) }
            }
            Button("保留设备", role: .cancel) {
                vm.pendingDeleteDevice = nil
            }
        } message: { item in
            Text(item.isCloudSynced
                 ? "确定要从云端同步账号中移除「\(item.displayName)」吗？"
                 : "确定要从本地设备列表中移除「\(item.displayName)」(\(item.primaryHost)) 吗？")
        }
    }

    // MARK: - Left Device List Pane

    private var deviceListPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("我的设备")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text(vm.isLoggedIn
                         ? "云同步 \(vm.onlineRemoteDeviceCount) 在线 · 共 \(vm.unifiedDevices.count) 台"
                         : "云同步设备 + 手动主机")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                }
                Spacer()
                if vm.isLoggedIn {
                    Button {
                        Task { await vm.syncNow() }
                    } label: {
                        if vm.isSyncingDevices {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    .buttonStyle(RDQuietButtonStyle(horizontalPadding: 7, verticalPadding: 6))
                    .help("刷新云同步在线设备状态")
                    .disabled(vm.isSyncingDevices)
                }
                Button {
                    vm.presentAddDeviceSheet()
                } label: {
                    Label("新增", systemImage: "plus")
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 10, verticalPadding: 6))
            }

            if vm.hasUnreadableLegacySession {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.warning)
                    Text("本地登录凭据已升级，请重新登录以同步在线设备。")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.ink)
                    Spacer(minLength: 4)
                    Button("去登录") {
                        vm.selectedTab = .network
                    }
                    .buttonStyle(RDQuietButtonStyle(horizontalPadding: 8, verticalPadding: 4))
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.warningSoft))
            }

            // Search Field
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.muted)
                TextField("搜索设备名称或 IP…", text: $vm.deviceSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.ink)
                if !vm.deviceSearchText.isEmpty {
                    Button {
                        vm.deviceSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.muted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.surfaceElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.line, lineWidth: 1)
            )

            if vm.filteredDevices.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                        .font(.system(size: 26))
                        .foregroundStyle(palette.muted.opacity(0.6))
                    Text(vm.unifiedDevices.isEmpty
                         ? "暂无设备，点击「+ 新增」添加局域网/公网主机，或在「网络节点」登录账号云同步。"
                         : "未找到匹配「\(vm.deviceSearchText)」的设备。")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 12)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(vm.filteredDevices) { item in
                            deviceRow(item)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .rdCard(padding: 12, cornerRadius: 14)
    }

    @ViewBuilder
    private func deviceRow(_ item: UnifiedDeviceItem) -> some View {
        let selected = vm.selectedDeviceKey == item.uniqueKey
        Button {
            vm.selectDevice(item.uniqueKey)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(item.isOnline ? palette.ready : palette.muted.opacity(0.45))
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(item.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)

                        if let os = item.osBadge {
                            Text(os)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(palette.muted)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 4).fill(palette.surfaceSubtle))
                        }
                    }

                    Text(item.targetSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                RDStatusBadge(item.linkBadgeText, tone: item.linkBadgeTone)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? palette.deviceSelected : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? palette.accentBorder : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("重命名") {
                vm.selectDevice(item.uniqueKey)
                vm.beginRenameSelectedDevice()
            }
            if !item.isCloudSynced {
                Button("编辑") {
                    vm.selectDevice(item.uniqueKey)
                    vm.presentEditSelectedDeviceSheet()
                }
            }
            Divider()
            Button("移除设备", role: .destructive) {
                vm.pendingDeleteDevice = item
            }
        }
    }

    // MARK: - Right Empty View

    private var emptyDevicePlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(palette.accent)
            Text("选择或添加一台远程设备")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.ink)
            Text("支持同账号 EasyTier 跨网自动发现、零 PIN 静默配对与 Apple Silicon VideoToolbox / Metal 高刷低延迟远控。")
                .font(.system(size: 12.5))
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button {
                    vm.presentAddDeviceSheet()
                } label: {
                    Label("添加远程设备", systemImage: "plus")
                }
                .buttonStyle(RDPrimaryButtonStyle())

                if !vm.isLoggedIn {
                    Button("登录云同步账号") {
                        vm.selectedTab = .network
                    }
                    .buttonStyle(RDQuietButtonStyle())
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .rdCard()
    }

    // MARK: - Selected Device Header Card

    @ViewBuilder
    private func deviceHeaderCard(_ device: UnifiedDeviceItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(device.displayName)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(palette.ink)

                        RDStatusBadge(device.linkBadgeText, tone: device.linkBadgeTone)

                        if let os = device.osBadge {
                            RDStatusBadge(os, tone: .neutral)
                        }

                        if device.securityPinRequired {
                            RDStatusBadge("需安全密码", tone: .warning)
                        }
                    }

                    HStack(spacing: 12) {
                        Label(device.primaryHost, systemImage: "network")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(palette.muted)
                        Text(device.isCloudSynced ? "自动选路 (EasyTier / LAN)" : "应用：\(device.streamAppName)")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                        if let busy = device.busyDetail {
                            Text(busy)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.warning)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    Button("重命名") {
                        vm.beginRenameSelectedDevice()
                    }
                    .buttonStyle(RDQuietButtonStyle(horizontalPadding: 10, verticalPadding: 6))

                    if !device.isCloudSynced {
                        Button("编辑") {
                            vm.presentEditSelectedDeviceSheet()
                        }
                        .buttonStyle(RDQuietButtonStyle(horizontalPadding: 10, verticalPadding: 6))
                    }

                    Button("移除") {
                        vm.pendingDeleteDevice = device
                    }
                    .buttonStyle(RDDangerButtonStyle(horizontalPadding: 10, verticalPadding: 6))
                    .disabled(vm.isDeletingDevice)
                }
            }

            // Inline Rename Row
            if vm.isRenamingSelectedDevice {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("输入新的设备名称（1~40 字符）", text: $vm.renameDeviceInput)
                            .textFieldStyle(RDTextFieldStyle())
                            .onSubmit { Task { await vm.confirmRenameSelectedDevice() } }

                        Button("保存") {
                            Task { await vm.confirmRenameSelectedDevice() }
                        }
                        .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 12, verticalPadding: 7))

                        Button("取消") {
                            vm.isRenamingSelectedDevice = false
                            vm.renameDeviceFeedback = nil
                        }
                        .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))
                    }
                    if let fb = vm.renameDeviceFeedback {
                        Text(fb)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.warning)
                    }
                }
                .rdSubtleCard()
            }

            // Inline Security PIN Prompt Card
            if vm.securityPinPromptDeviceKey == device.uniqueKey {
                VStack(alignment: .leading, spacing: 8) {
                    Text(vm.securityPinPromptHint)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.ink)
                    HStack(spacing: 8) {
                        SecureField("输入目标电脑独立安全密码", text: $vm.connectSecurityPinInput)
                            .textFieldStyle(RDTextFieldStyle())
                            .onSubmit {
                                Task { await vm.connectSelectedDevice(securityPin: vm.connectSecurityPinInput) }
                            }
                        Button("验证并连接") {
                            Task { await vm.connectSelectedDevice(securityPin: vm.connectSecurityPinInput) }
                        }
                        .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 14, verticalPadding: 7))
                        Button("取消") {
                            vm.securityPinPromptDeviceKey = nil
                            vm.connectSecurityPinInput = ""
                        }
                        .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))
                    }
                }
                .rdSubtleCard()
            }

            // Manual 4-Digit PIN Pair Display Card
            if let pin = vm.manualPairPin {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("手动配对进行中\(vm.manualPairDeviceName.map { " · \($0)" } ?? "")")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.ink)
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text("PIN: \(pin)")
                        .font(.system(size: 22, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                    Text("请在目标电脑 RemoteDesk「本机被控」或 Sunshine 面板中输入上述 4 位 PIN 码。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                }
                .rdSubtleCard()
            }

            // Primary Action Bar
            HStack(spacing: 10) {
                Button {
                    Task { await vm.connectSelectedDevice() }
                } label: {
                    HStack(spacing: 6) {
                        if vm.isConnectingOrPairing {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11))
                        }
                        Text("一键高刷连接")
                    }
                }
                .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 20, verticalPadding: 10))
                .disabled(vm.isConnectingOrPairing || device.isBusy)

                Button {
                    Task { await vm.pairSelectedDevice() }
                } label: {
                    Label("配对设备", systemImage: "link.badge.plus")
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 15, verticalPadding: 10))
                .disabled(vm.isConnectingOrPairing)

                Spacer()

                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.streamCoreAvailable ? palette.ready : palette.warning)
                        .frame(width: 8, height: 8)
                    Text(vm.streamCoreAvailable ? "内置原生 Metal / VideoToolbox 引擎就绪" : "原生串流核心待加载")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
            }
        }
        .rdCard()
    }

    // MARK: - Stream Quality Card

    private var streamQualityCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("串流画质与编码")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text(vm.codecCapabilityHint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                }

                Spacer()

                // Segmented Preset Selector
                HStack(spacing: 2) {
                    presetSegment("1080p120", preset: .ultra120)
                    presetSegment("2K60", preset: .high2K)
                    presetSegment("省流", preset: .saver)
                    presetSegment("自定义", preset: .custom)
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(palette.surfaceSubtle)
                )
            }

            // Pickers Row
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("目标分辨率")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                    Picker("", selection: Binding(
                        get: { "\(vm.activeStreamOptions.width)x\(vm.activeStreamOptions.height)" },
                        set: { raw in
                            let parts = raw.split(separator: "x").compactMap { Int($0) }
                            guard parts.count == 2 else { return }
                            var next = vm.activeStreamOptions
                            next.preset = .custom
                            next.width = parts[0]
                            next.height = parts[1]
                            vm.updateActiveStreamOptions(next)
                        }
                    )) {
                        ForEach(Self.resolutionChoices, id: \.label) { item in
                            Text(item.label).tag("\(item.width)x\(item.height)")
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("目标帧率")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                    Picker("", selection: Binding(
                        get: { vm.activeStreamOptions.fps },
                        set: { fps in
                            var next = vm.activeStreamOptions
                            next.preset = .custom
                            next.fps = fps
                            vm.updateActiveStreamOptions(next)
                        }
                    )) {
                        ForEach(Self.fpsChoices, id: \.self) { fps in
                            Text("\(fps) FPS").tag(fps)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("视频编码")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                    Picker("", selection: Binding(
                        get: { vm.activeStreamOptions.codec },
                        set: { codec in
                            var next = vm.activeStreamOptions
                            next.preset = .custom
                            next.codec = codec
                            vm.updateActiveStreamOptions(next)
                        }
                    )) {
                        Text("自动协商").tag(VideoCodecPreference.auto)
                        Text("HEVC (H.265)").tag(VideoCodecPreference.h265)
                        Text("H.264").tag(VideoCodecPreference.h264)
                        Text("AV1").tag(VideoCodecPreference.av1)
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }
            }

            // Sliders Row (Bitrate 2-150 Mbps & CAS Sharpening 0-100%)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("视频码率")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.muted)
                        Spacer()
                        Text("\(vm.activeStreamOptions.bitrateMbps) Mbps")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.ink)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(vm.activeStreamOptions.bitrateMbps) },
                            set: { val in
                                var next = vm.activeStreamOptions
                                next.preset = .custom
                                next.bitrateMbps = Int(val.rounded())
                                vm.updateActiveStreamOptions(next)
                            }
                        ),
                        in: Double(StreamOptions.minBitrateMbps)...Double(StreamOptions.maxBitrateMbps),
                        step: 1
                    )
                    .tint(palette.accent)
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Metal GPU CAS 锐化")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.muted)
                        Spacer()
                        Text("\(vm.activeStreamOptions.sharpeningPercent)%")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.ink)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(vm.activeStreamOptions.sharpeningPercent) },
                            set: { val in
                                var next = vm.activeStreamOptions
                                next.sharpeningPercent = Int(val.rounded())
                                vm.updateActiveStreamOptions(next)
                            }
                        ),
                        in: 0...100,
                        step: 1
                    )
                    .tint(palette.accent)
                }
                .frame(width: 230)
            }

            Divider().overlay(palette.line)

            // Advanced Codec Toggles
            HStack(spacing: 18) {
                Toggle("硬件解码 (VideoToolbox)", isOn: Binding(
                    get: { vm.activeStreamOptions.hardwareDecoding },
                    set: { v in
                        var next = vm.activeStreamOptions
                        next.hardwareDecoding = v
                        vm.updateActiveStreamOptions(next)
                    }
                ))

                Toggle("Full Range (0-255)", isOn: Binding(
                    get: { vm.activeStreamOptions.fullColorRange },
                    set: { v in
                        var next = vm.activeStreamOptions
                        next.fullColorRange = v
                        vm.updateActiveStreamOptions(next)
                    }
                ))

                Toggle("10-bit 色彩", isOn: Binding(
                    get: { vm.activeStreamOptions.enable10Bit },
                    set: { v in
                        var next = vm.activeStreamOptions
                        next.enable10Bit = v
                        vm.updateActiveStreamOptions(next)
                    }
                ))

                Toggle("YUV 4:4:4", isOn: Binding(
                    get: { vm.activeStreamOptions.enableYuv444 },
                    set: { v in
                        var next = vm.activeStreamOptions
                        next.enableYuv444 = v
                        vm.updateActiveStreamOptions(next)
                    }
                ))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 12))
            .foregroundStyle(palette.ink)
        }
        .rdCard()
    }

    @ViewBuilder
    private func presetSegment(_ title: String, preset: StreamQualityPreset) -> some View {
        let selected = vm.activeStreamOptions.preset == preset
        Button {
            vm.applyStreamPreset(preset)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? palette.ink : palette.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? palette.segmentThumb : Color.clear)
                        .shadow(color: selected ? Color.black.opacity(0.08) : .clear, radius: 2, x: 0, y: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Add / Edit Manual Device Sheet

private struct ManualDeviceEditorSheet: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    let editingDevice: DeviceProfile?

    @State private var name: String = ""
    @State private var hostAddress: String = ""
    @State private var streamAppName: String = "Desktop"
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(editingDevice == nil ? "新增远程设备" : "编辑远程设备")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(palette.ink)

            VStack(alignment: .leading, spacing: 5) {
                Text("电脑名称")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                TextField("例如：实验室工作站", text: $name)
                    .textFieldStyle(RDTextFieldStyle())
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("主机 IP / 域名")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                TextField("例如：192.168.1.100 或 10.126.126.2", text: $hostAddress)
                    .textFieldStyle(RDTextFieldStyle())
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("串流应用名称（默认 Desktop）")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                TextField("Desktop", text: $streamAppName)
                    .textFieldStyle(RDTextFieldStyle())
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.danger)
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .buttonStyle(RDQuietButtonStyle())
                Button("保存设备") {
                    if let err = vm.saveManualDevice(name: name, hostAddress: hostAddress, streamAppName: streamAppName) {
                        errorMessage = err
                    } else {
                        dismiss()
                    }
                }
                .buttonStyle(RDPrimaryButtonStyle())
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 420)
        .background(palette.card)
        .onAppear {
            if let editingDevice {
                name = editingDevice.name
                hostAddress = editingDevice.hostAddress
                streamAppName = editingDevice.streamAppName
            }
        }
    }
}
