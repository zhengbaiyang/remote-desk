import SwiftUI
import RemoteDeskCore

public struct DevicesView: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.layoutMetrics) private var metrics

    public var onSwitchToNetworkTab: (() -> Void)?

    public init(onSwitchToNetworkTab: (() -> Void)? = nil) {
        self.onSwitchToNetworkTab = onSwitchToNetworkTab
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.cardSpacing) {
                headerStatusCard
                searchBar

                if vm.filteredDevices.isEmpty {
                    emptyStateCard
                } else {
                    deviceGrid
                }
            }
            .padding(.horizontal, metrics.horizontalPadding)
            .padding(.top, metrics.verticalPadding)
            .padding(.bottom, metrics.isCompact ? 96 : metrics.verticalPadding)
        }
        .scrollContentBackground(.hidden)
        .background(LiquidGlassBackdrop())
        .refreshable {
            await vm.refreshAllRuntimeState(includeCloudSync: true)
        }
        .navigationTitle("我的设备")
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if vm.isLoggedIn {
                    Button {
                        Task { await vm.syncNow() }
                    } label: {
                        if vm.isSyncingDevices {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(vm.isSyncingDevices)
                }

                Button {
                    vm.presentAddDeviceSheet()
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $vm.isPresentingDeviceSheet) {
            ManualHostEditorSheet(editingDevice: vm.editingManualDevice)
                .environmentObject(vm)
                .environment(\.palette, palette)
        }
        .sheet(item: $vm.securityPinPromptDevice) { item in
            SecurityPinPromptSheet(device: item)
                .environmentObject(vm)
                .environment(\.palette, palette)
        }
        .sheet(isPresented: Binding(
            get: { vm.manualPairPin != nil },
            set: { if !$0 { vm.cancelManualPinDisplay() } }
        )) {
            ManualPinPairingSheet()
                .environmentObject(vm)
                .environment(\.palette, palette)
        }
        .sheet(item: $vm.renamingDeviceItem) { item in
            RenameDeviceSheet(item: item)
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
            Button("取消", role: .cancel) {
                vm.pendingDeleteDevice = nil
            }
        } message: { item in
            Text(item.isCloudSynced
                 ? "确定要从云端同步账号中移除「\(item.displayName)」吗？"
                 : "确定要从本地列表中移除「\(item.displayName)」(\(item.primaryHost)) 吗？")
        }
    }

    // MARK: - Header Status Card

    private var headerStatusCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(vm.localDisplayName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    RDStatusBadge("主控端", tone: .accent)
                    if vm.easyTierRunning {
                        RDStatusBadge("no-tun", tone: .ready)
                    }
                }
                Text(vm.isLoggedIn
                     ? "在线 \(vm.onlineRemoteDeviceCount) 台 · 共 \(vm.unifiedDevices.count) 台设备 · \(vm.activeStreamOptions.width)×\(vm.activeStreamOptions.height) @ \(vm.activeStreamOptions.fps)fps"
                     : "支持局域网直连或登录账号跨网组网 · \(vm.activeStreamOptions.width)×\(vm.activeStreamOptions.height) @ \(vm.activeStreamOptions.fps)fps")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .lineLimit(2)
            }
            Spacer()
        }
        .rdCard(padding: metrics.cardPadding)
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(palette.muted)
            TextField("搜索设备名称、IP 或系统…", text: $vm.deviceSearchText)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(palette.ink)
                .autocorrectionDisabled()
            if !vm.deviceSearchText.isEmpty {
                Button {
                    vm.deviceSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.muted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .liquidGlassCapsule()
    }

    // MARK: - Device Grid

    private var deviceGrid: some View {
        let columns = metrics.isCompact
            ? [GridItem(.flexible(), spacing: 12)]
            : [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

        return LazyVGrid(columns: columns, spacing: metrics.cardSpacing) {
            ForEach(vm.filteredDevices) { item in
                deviceCard(item)
            }
        }
    }

    @ViewBuilder
    private func deviceCard(_ item: UnifiedDeviceItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(item.isOnline ? palette.ready : palette.muted.opacity(0.45))
                    .frame(width: 10, height: 10)
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.displayName)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)

                        if let os = item.osBadge {
                            RDStatusBadge(os, tone: .neutral)
                        }

                        if item.securityPinRequired {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.warning)
                        }
                    }

                    Text(item.targetSubtitle)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.muted)
                        .lineLimit(2)

                    if let busy = item.busyDetail {
                        Text(busy)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.warning)
                    }
                }

                Spacer(minLength: 4)

                RDStatusBadge(item.linkBadgeText, tone: item.linkBadgeTone)
            }

            Divider().overlay(palette.line)

            HStack(spacing: 8) {
                Button {
                    Task { await vm.connectDevice(item) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11))
                        Text("连接")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 14, verticalPadding: 9))
                .disabled(vm.isConnectingOrPairing || item.isBusy)

                Button {
                    Task { await vm.pairDevice(item) }
                } label: {
                    Label("配对", systemImage: "link.badge.plus")
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 9))
                .disabled(vm.isConnectingOrPairing)

                Menu {
                    Button {
                        vm.beginRenameDevice(item)
                    } label: {
                        Label("重命名", systemImage: "pencil")
                    }

                    if !item.isCloudSynced {
                        Button {
                            vm.presentEditDeviceSheet(item)
                        } label: {
                            Label("编辑主机地址", systemImage: "slider.horizontal.3")
                        }
                    }

                    Divider()

                    Button(role: .destructive) {
                        vm.pendingDeleteDevice = item
                    } label: {
                        Label("移除设备", systemImage: "trash")
                    }
                } label: {
                    let shape = Capsule(style: .continuous)
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .frame(width: 34, height: 34)
                        .background {
                            ZStack {
                                shape.fill(.ultraThinMaterial)
                                shape.fill(Color.white.opacity(palette.isDark ? 0.07 : 0.38))
                                shape.fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(palette.isDark ? 0.10 : 0.42), Color.clear],
                                        startPoint: .top,
                                        endPoint: .center
                                    )
                                )
                            }
                        }
                        .overlay(
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [palette.glassRimTop, palette.glassRimBottom],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.9
                            )
                        )
                        .shadow(
                            color: Color.black.opacity(palette.isDark ? 0.16 : 0.04),
                            radius: 5,
                            x: 0,
                            y: 2
                        )
                }
            }
        }
        .rdCard(padding: metrics.cardPadding)
    }

    // MARK: - Empty State

    private var emptyStateCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(palette.accent)

            Text(vm.unifiedDevices.isEmpty ? "暂无远程设备" : "未找到匹配的设备")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(palette.ink)

            Text(vm.unifiedDevices.isEmpty
                 ? "您可以手动添加局域网主机，或前往「网络与账号」登录云同步账号以自动发现所有在线设备并支持零 PIN 静默配对。"
                 : "未找到包含「\(vm.deviceSearchText)」的设备。")
                .font(.system(size: 13))
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)

            if vm.unifiedDevices.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        vm.presentAddDeviceSheet()
                    } label: {
                        Label("添加局域网主机", systemImage: "plus")
                    }
                    .buttonStyle(RDPrimaryButtonStyle())

                    if !vm.isLoggedIn {
                        Button("登录云同步") {
                            onSwitchToNetworkTab?()
                        }
                        .buttonStyle(RDQuietButtonStyle())
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .rdCard(padding: metrics.cardPadding)
    }
}

// MARK: - Manual Host Add/Edit Sheet

private struct ManualHostEditorSheet: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    let editingDevice: DeviceProfile?

    @State private var name: String = ""
    @State private var hostAddress: String = ""
    @State private var streamAppName: String = "Desktop"
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    fieldBlock("电脑名称") {
                        TextField("例如：家里的台式机", text: $name)
                            .textFieldStyle(RDTextFieldStyle())
                    }

                    fieldBlock("主机 IP 或域名") {
                        TextField("例如：192.168.1.100 或 10.126.126.2", text: $hostAddress)
                            .textFieldStyle(RDTextFieldStyle())
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    fieldBlock("串流应用名称（默认 Desktop）") {
                        TextField("Desktop", text: $streamAppName)
                            .textFieldStyle(RDTextFieldStyle())
                            .autocorrectionDisabled()
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(palette.danger)
                    }
                }
                .padding(20)
            }
            .background(LiquidGlassBackdrop())
            .navigationTitle(editingDevice == nil ? "添加主机" : "编辑主机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let err = vm.saveManualDevice(name: name, hostAddress: hostAddress, streamAppName: streamAppName) {
                            errorMessage = err
                        } else {
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if let editingDevice {
                    name = editingDevice.name
                    hostAddress = editingDevice.hostAddress
                    streamAppName = editingDevice.streamAppName
                }
            }
        }
        .presentationDetents([.medium])
    }

    @ViewBuilder
    private func fieldBlock<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.muted)
            content()
        }
    }
}

// MARK: - Security PIN Sheet

private struct SecurityPinPromptSheet: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    let device: UnifiedDeviceItem

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("目标设备「\(device.displayName)」已启用独立安全密码")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.ink)

                Text(vm.securityPinPromptHint)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)

                SecureField("请输入独立安全密码", text: $vm.connectSecurityPinInput)
                    .textFieldStyle(RDTextFieldStyle())
                    .onSubmit {
                        submit()
                    }

                Button {
                    submit()
                } label: {
                    Text("验证并连接")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(RDPrimaryButtonStyle(verticalPadding: 12))
                .disabled(vm.connectSecurityPinInput.isEmpty || vm.isConnectingOrPairing)

                Spacer()
            }
            .padding(20)
            .background(LiquidGlassBackdrop())
            .navigationTitle("安全密码验证")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        vm.securityPinPromptDevice = nil
                        vm.connectSecurityPinInput = ""
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.height(290)])
    }

    private func submit() {
        let pin = vm.connectSecurityPinInput
        Task {
            await vm.connectDevice(device, securityPin: pin)
        }
    }
}

// MARK: - Manual 4-Digit PIN Sheet

private struct ManualPinPairingSheet: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                ProgressView()
                    .controlSize(.large)
                    .tint(palette.accent)

                Text("请在目标主机输入配对 PIN 码")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(palette.ink)

                if let pin = vm.manualPairPin {
                    let pinShape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    Text(pin)
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.isDark ? Color(hex: 0x5AC8FA) : palette.accent)
                        .padding(.horizontal, 26)
                        .padding(.vertical, 14)
                        .background {
                            ZStack {
                                pinShape.fill(.ultraThinMaterial)
                                pinShape.fill(palette.accent.opacity(palette.isDark ? 0.18 : 0.10))
                                pinShape.fill(
                                    LinearGradient(
                                        colors: [Color.white.opacity(palette.isDark ? 0.14 : 0.48), Color.clear],
                                        startPoint: .top,
                                        endPoint: .center
                                    )
                                )
                            }
                        }
                        .overlay(
                            pinShape.strokeBorder(
                                LinearGradient(
                                    colors: [
                                        palette.isDark ? Color.white.opacity(0.38) : Color.white.opacity(0.85),
                                        palette.accent.opacity(palette.isDark ? 0.25 : 0.18)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.9
                            )
                        )
                        .shadow(
                            color: Color.black.opacity(palette.isDark ? 0.22 : 0.05),
                            radius: 6,
                            x: 0,
                            y: 2
                        )
                }

                Text("请在「\(vm.manualPairDeviceName ?? "远程电脑")」的 RemoteDesk「本机被控」或 Sunshine WebUI 中输入上述 4 位数字。")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)

                Spacer()
            }
            .padding(24)
            .background(LiquidGlassBackdrop())
            .navigationTitle("手动 PIN 配对")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        vm.cancelManualPinDisplay()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Rename Device Sheet

private struct RenameDeviceSheet: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    let item: UnifiedDeviceItem
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("为「\(item.displayName)」设置新的显示名称（1~40 字符）")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)

                TextField("输入新的设备名称", text: $vm.renameDeviceInput)
                    .textFieldStyle(RDTextFieldStyle())

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.danger)
                }

                Spacer()
            }
            .padding(20)
            .background(LiquidGlassBackdrop())
            .navigationTitle("重命名设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        vm.renamingDeviceItem = nil
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task {
                            if let err = await vm.confirmRenameDevice() {
                                errorMessage = err
                            } else {
                                dismiss()
                            }
                        }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.height(240)])
    }
}
