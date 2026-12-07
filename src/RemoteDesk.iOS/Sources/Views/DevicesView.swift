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

                if vm.filteredDevices.isEmpty {
                    emptyStateCard
                } else {
                    deviceGrid
                }
            }
            .padding(.horizontal, metrics.horizontalPadding)
            .padding(.top, metrics.verticalPadding)
            .padding(.bottom, 24)
        }
        .background(palette.groupedBackground.ignoresSafeArea())
        .refreshable {
            await vm.refreshAllRuntimeState(includeCloudSync: true)
        }
        .searchable(text: $vm.deviceSearchText, prompt: "搜索设备名称、IP 或系统…")
        .navigationTitle("我的设备")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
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
                    .accessibilityLabel("同步设备")
                }

                Button {
                    vm.presentAddDeviceSheet()
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加主机")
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

    // MARK: - Local Controller Summary Card (Content Layer)

    private var headerStatusCard: some View {
        HStack(spacing: 12) {
            RDIconWell(
                systemName: metrics.isCompact ? "iphone" : "ipad",
                tint: palette.accent,
                size: 42
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(vm.localDisplayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    RDStatusBadge("主控端", tone: .accent)
                    if vm.easyTierRunning {
                        RDStatusBadge("no-tun", tone: .ready)
                    }
                }
                let streamSpec = "\(String(vm.activeStreamOptions.width))×\(String(vm.activeStreamOptions.height)) @ \(vm.activeStreamOptions.fps)fps"
                Text(vm.isLoggedIn
                     ? "在线 \(vm.onlineRemoteDeviceCount) 台 · 共 \(vm.unifiedDevices.count) 台设备 · \(streamSpec)"
                     : "局域网直连或云同步跨网组网 · \(streamSpec)")
                    .font(.caption)
                    .foregroundStyle(palette.muted)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .rdContentCard(padding: metrics.cardPadding)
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

    private func symbolForDevice(_ item: UnifiedDeviceItem) -> String {
        guard let os = item.osBadge?.lowercased() else { return "desktopcomputer" }
        if os.contains("mac") { return "laptopcomputer" }
        if os.contains("win") { return "pc" }
        if os.contains("linux") { return "terminal" }
        return "desktopcomputer"
    }

    @ViewBuilder
    private func deviceCard(_ item: UnifiedDeviceItem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    RDIconWell(
                        systemName: symbolForDevice(item),
                        tint: item.isOnline ? palette.accent : palette.muted,
                        size: 42
                    )
                    Circle()
                        .fill(item.isOnline ? palette.ready : palette.muted.opacity(0.45))
                        .frame(width: 11, height: 11)
                        .overlay(
                            Circle()
                                .stroke(palette.cardBackground, lineWidth: 2)
                        )
                        .offset(x: 2, y: 2)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.displayName)
                            .font(.headline)
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)

                        if let os = item.osBadge {
                            RDStatusBadge(os, tone: .neutral)
                        }

                        if item.securityPinRequired {
                            Image(systemName: "lock.shield.fill")
                                .font(.caption)
                                .foregroundStyle(palette.warning)
                        }
                    }

                    Text(item.targetSubtitle)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.muted)
                        .lineLimit(2)

                    if let busy = item.busyDetail {
                        Text(busy)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.warning)
                    }
                }

                Spacer(minLength: 4)

                RDStatusBadge(item.linkBadgeText, tone: item.linkBadgeTone)
            }

            Divider()

            RDGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        Task { await vm.connectDevice(item) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .imageScale(.small)
                            Text("连接")
                                .lineLimit(1)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .rdGlassProminentButton(tint: palette.accent)
                    .controlSize(.regular)
                    .disabled(vm.isConnectingOrPairing || item.isBusy)

                    Button {
                        Task { await vm.pairDevice(item) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "link.badge.plus")
                                .imageScale(.small)
                            Text("配对")
                                .lineLimit(1)
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .rdGlassButton()
                    .controlSize(.regular)
                    .fixedSize(horizontal: true, vertical: false)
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
                        Image(systemName: "ellipsis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.ink)
                            .frame(width: 36, height: 36)
                            .rdLiquidGlass(in: Circle(), interactive: true)
                    }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .rdContentCard(padding: metrics.cardPadding)
    }

    // MARK: - Empty State

    private var emptyStateCard: some View {
        VStack(spacing: 14) {
            Image(systemName: vm.unifiedDevices.isEmpty ? "macwindow.on.rectangle" : "magnifyingglass")
                .font(.system(size: 40, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(palette.accent)

            Text(vm.unifiedDevices.isEmpty ? "暂无远程设备" : "未找到匹配的设备")
                .font(.title3.weight(.semibold))
                .foregroundStyle(palette.ink)

            Text(vm.unifiedDevices.isEmpty
                 ? "您可以手动添加局域网主机，或前往「网络与账号」登录云同步账号以自动发现所有在线设备并支持零 PIN 静默配对。"
                 : "未找到包含「\(vm.deviceSearchText)」的设备。")
                .font(.subheadline)
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)

            if vm.unifiedDevices.isEmpty {
                RDGlassContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            vm.presentAddDeviceSheet()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "plus")
                                    .imageScale(.small)
                                Text("添加局域网主机")
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.9)
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        .rdGlassProminentButton(tint: palette.accent)
                        .controlSize(.regular)
                        .fixedSize(horizontal: true, vertical: false)

                        if !vm.isLoggedIn {
                            Button {
                                onSwitchToNetworkTab?()
                            } label: {
                                Text("登录云同步")
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                            }
                            .rdGlassButton()
                            .controlSize(.regular)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .rdContentCard(padding: metrics.cardPadding)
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
            Form {
                Section("主机信息") {
                    TextField("电脑名称（例如：家里的台式机）", text: $name)
                    TextField("主机 IP 或域名（例如：192.168.1.100）", text: $hostAddress)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section("串流配置") {
                    TextField("串流应用名称（默认 Desktop）", text: $streamAppName)
                        .autocorrectionDisabled()
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(palette.danger)
                    }
                }
            }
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
}

// MARK: - Security PIN Sheet

private struct SecurityPinPromptSheet: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    let device: UnifiedDeviceItem

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("请输入独立安全密码", text: $vm.connectSecurityPinInput)
                        .onSubmit {
                            submit()
                        }
                } header: {
                    Text("目标设备「\(device.displayName)」已启用独立安全密码")
                } footer: {
                    Text(vm.securityPinPromptHint)
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        Text("验证并连接")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .rdGlassProminentButton(tint: palette.accent)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .disabled(vm.connectSecurityPinInput.isEmpty || vm.isConnectingOrPairing)
                }
            }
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
        .presentationDetents([.height(310)])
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
                    .font(.headline)
                    .foregroundStyle(palette.ink)

                if let pin = vm.manualPairPin {
                    Text(pin)
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 14)
                        .rdLiquidGlass(
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous),
                            tint: palette.accent.opacity(0.18)
                        )
                }

                Text("请在「\(vm.manualPairDeviceName ?? "远程电脑")」的 RemoteDesk「本机被控」或 Sunshine WebUI 中输入上述 4 位数字。")
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)

                Spacer()
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.groupedBackground.ignoresSafeArea())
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
            Form {
                Section {
                    TextField("输入新的设备名称", text: $vm.renameDeviceInput)
                } header: {
                    Text("设备名称")
                } footer: {
                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(palette.danger)
                    } else {
                        Text("为「\(item.displayName)」设置新的显示名称（1~40 字符）")
                    }
                }
            }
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
        .presentationDetents([.height(250)])
    }
}
