import SwiftUI
import RemoteDeskCore

public struct NetworkAccountView: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette

    @State private var isManualEasyTierExpanded: Bool = false

    public var onSwitchToDevicesTab: (() -> Void)?

    public init(onSwitchToDevicesTab: (() -> Void)? = nil) {
        self.onSwitchToDevicesTab = onSwitchToDevicesTab
    }

    public var body: some View {
        List {
            accountSyncSection
            easyTierNoTunSection
            peerTopologySection
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await vm.refreshAllRuntimeState(includeCloudSync: true)
        }
        .navigationTitle("网络与账号")
        .navigationBarTitleDisplayMode(.large)
        .sheet(item: $vm.pendingTlsMismatchPrompt) { prompt in
            TofuTlsMismatchSheet(prompt: prompt)
                .environmentObject(vm)
                .environment(\.palette, palette)
        }
    }

    // MARK: - Account Cloud Sync Section

    @ViewBuilder
    private var accountSyncSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                RDIconWell(
                    systemName: vm.isLoggedIn ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
                    tint: vm.isLoggedIn ? palette.ready : palette.accent,
                    size: 40
                )
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 6) {
                        Text("账号云同步与 TOFU 认证")
                            .font(.headline)
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 4)
                        RDStatusBadge(vm.isLoggedIn ? "已登录" : "未登录", tone: vm.isLoggedIn ? .ready : .neutral)
                    }
                    Text("自动同步虚拟组网参数、在线主机列表与零 PIN 授权")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                }
            }
            .padding(.vertical, 2)

            if let thumb = vm.settings.account?.serverCertThumbprint, !thumb.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(palette.purple)
                    Text("TOFU 指纹：\(String(thumb.prefix(20)))…")
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.purple)
                        .lineLimit(1)
                }
            }

            if vm.isLoggedIn, let acct = vm.settings.account {
                loggedInRows(acct)
            } else {
                loggedOutRows
            }
        } header: {
            Text("账号云同步")
        } footer: {
            if let fb = vm.syncAccountFeedback, !fb.isEmpty {
                Text(fb)
                    .foregroundStyle(vm.syncAccountFeedbackIsError ? palette.danger : palette.ready)
            }
        }
    }

    @ViewBuilder
    private var loggedOutRows: some View {
        Picker("认证模式", selection: $vm.isRegisterMode) {
            Text("账号登录").tag(false)
            Text("邀请码注册").tag(true)
        }
        .pickerStyle(.segmented)

        TextField("同步服务器地址（https://your-server:11020）", text: $vm.syncServerUrlInput)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

        TextField("用户名", text: $vm.syncUsernameInput)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

        SecureField("密码", text: $vm.syncPasswordInput)

        if vm.isRegisterMode {
            TextField("服务器邀请码", text: $vm.syncInviteCodeInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }

        RDGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    Task { await vm.submitSyncAuth() }
                } label: {
                    HStack(spacing: 6) {
                        if vm.isAuthBusy {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(vm.isRegisterMode ? "注册并自动组网" : "登录并自动组网")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    .frame(maxWidth: .infinity)
                }
                .rdGlassProminentButton(tint: palette.accent)
                .controlSize(.regular)
                .disabled(vm.isAuthBusy)

                if vm.showResetTlsTrustButton {
                    Button {
                        vm.resetTlsTrust()
                    } label: {
                        Text("重置 TLS")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                    }
                    .rdGlassButton()
                    .controlSize(.regular)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func loggedInRows(_ acct: AccountSettings) -> some View {
        LabeledContent("当前账号", value: acct.username)

        LabeledContent("分配虚拟 IP") {
            Text(acct.assignedVirtualIpv4 ?? vm.effectiveLocalVirtualIpv4 ?? "--")
                .font(.subheadline.weight(.semibold).monospaced())
                .foregroundStyle(palette.accent)
        }

        LabeledContent("虚拟网络", value: acct.meshConfig?.networkName ?? "--")

        LabeledContent("同步服务器") {
            Text(acct.serverUrl)
                .font(.caption.monospaced())
                .foregroundStyle(palette.muted)
                .lineLimit(1)
        }

        RDGlassContainer(spacing: 10) {
            VStack(spacing: 10) {
                Button {
                    Task { await vm.syncNow() }
                } label: {
                    HStack(spacing: 6) {
                        if vm.isSyncingDevices {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .imageScale(.small)
                        }
                        Text("立即同步")
                            .lineLimit(1)
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .rdGlassProminentButton(tint: palette.accent)
                .controlSize(.regular)
                .disabled(vm.isSyncingDevices)

                HStack(spacing: 10) {
                    if acct.serverCertThumbprint != nil {
                        Button {
                            vm.resetTlsTrust()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "lock.rotation")
                                    .imageScale(.small)
                                Text("重置 TLS")
                                    .lineLimit(1)
                            }
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                        }
                        .rdGlassButton()
                        .controlSize(.regular)
                    }

                    Button(role: .destructive) {
                        Task { await vm.logoutAccount() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                                .imageScale(.small)
                            Text("退出登录")
                                .lineLimit(1)
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                    }
                    .rdGlassButton(tint: palette.danger)
                    .controlSize(.regular)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - EasyTier No-Tun Mesh Section

    private var easyTierNoTunSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                RDIconWell(
                    systemName: "network",
                    tint: vm.easyTierRunning ? palette.ready : palette.purple,
                    size: 40
                )
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 6) {
                        Text("EasyTier (no-tun)")
                            .font(.headline)
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 4)
                        RDStatusBadge(vm.easyTierRunning ? "运行中" : "未启动", tone: vm.easyTierRunning ? .ready : .neutral)
                    }
                    RDStatusBadge("免 VPN 权限", tone: .purple)
                    Text(vm.easyTierDetailMessage)
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 2)

            HStack {
                Text("本机虚拟 IPv4")
                    .foregroundStyle(palette.ink)
                Spacer()
                Text(vm.effectiveLocalVirtualIpv4 ?? "未分配")
                    .font(.subheadline.weight(.semibold).monospaced())
                    .foregroundStyle(palette.accent)
                if let ip = vm.effectiveLocalVirtualIpv4 {
                    Button {
                        vm.copyToPasteboard(ip)
                        vm.showBanner("已复制虚拟 IP：\(ip)", tone: .ready)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption.weight(.semibold))
                    }
                    .rdGlassButton()
                    .controlSize(.small)
                    .accessibilityLabel("复制虚拟 IP")
                }
            }

            RDGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        Task { await vm.startEasyTier() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill")
                                .imageScale(.small)
                            Text("启动隧道")
                                .lineLimit(1)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .rdGlassProminentButton(tint: palette.accent)
                    .controlSize(.regular)
                    .disabled(!vm.easyTierAvailable)

                    Button {
                        Task { await vm.stopEasyTier() }
                    } label: {
                        Text("停止")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                    }
                    .rdGlassButton()
                    .controlSize(.regular)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(!vm.easyTierRunning)

                    Button {
                        Task { await vm.refreshEasyTierStatus() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.clockwise")
                                .imageScale(.small)
                            Text("刷新")
                                .lineLimit(1)
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    .rdGlassButton()
                    .controlSize(.regular)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.vertical, 4)

            DisclosureGroup("手动 no-tun 组网参数配置", isExpanded: $isManualEasyTierExpanded) {
                TextField("中继 / Peer URL（tcp://your-server:11010）", text: $vm.manualEasyTierPeerUrl)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                TextField("网络名称（remotedesk-mesh）", text: $vm.manualEasyTierNetworkName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField("网络密钥", text: $vm.manualEasyTierSecret)

                Toggle("自动分配虚拟 IP (DHCP)", isOn: $vm.manualEasyTierAutoAssign)

                if !vm.manualEasyTierAutoAssign {
                    TextField("静态虚拟 IPv4（10.126.126.2/24）", text: $vm.manualEasyTierVirtualIpv4)
                        .keyboardType(.decimalPad)
                }

                Button {
                    Task { await vm.saveManualEasyTierConfig() }
                } label: {
                    Text("保存组网配置")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .rdGlassButton(tint: palette.accent)
                .controlSize(.regular)
                .padding(.vertical, 2)
            }
        } header: {
            Text("虚拟内网")
        } footer: {
            if let fb = vm.easyTierFeedback, !fb.isEmpty {
                Text(fb)
            }
        }
    }

    // MARK: - Online Mesh Peer List Section

    private var peerTopologySection: some View {
        Section {
            if vm.easyTierPeerRows.isEmpty {
                Text("尚未检测到 EasyTier 在线节点，请先登录同步或启动虚拟内网隧道。")
                    .font(.footnote)
                    .foregroundStyle(palette.muted)
                    .padding(.vertical, 4)
            } else {
                ForEach(vm.easyTierPeerRows) { row in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.displayHostname)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Text(row.displayVirtualIpv4)
                                .font(.caption.monospaced())
                                .foregroundStyle(palette.muted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        RDStatusBadge(row.connectionBadgeText, tone: row.connectionBadgeTone)

                        VStack(alignment: .trailing, spacing: 1) {
                            Text(row.latencyText)
                                .font(.caption.weight(.semibold).monospaced())
                                .foregroundStyle(palette.ink)
                                .lineLimit(1)
                            Text(row.protocolText)
                                .font(.caption2)
                                .foregroundStyle(palette.muted)
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)

                        if row.canAddAsDevice {
                            Button {
                                vm.addPeerAsDevice(row)
                                onSwitchToDevicesTab?()
                            } label: {
                                Text("+ 添加")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .rdGlassButton(tint: palette.accent)
                            .controlSize(.small)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            HStack {
                Text("虚拟内网在线节点")
                Spacer()
                Text("\(vm.easyTierPeerRows.count) 个节点")
                    .font(.caption)
                    .foregroundStyle(palette.muted)
            }
        }
    }
}

// MARK: - TOFU Certificate Mismatch Prompt Sheet

private struct TofuTlsMismatchSheet: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    let prompt: TlsFingerprintMismatchPrompt

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .font(.title2)
                            .foregroundStyle(palette.warning)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("同步服务器 TLS 证书指纹发生变化")
                                .font(.headline)
                            Text("这可能是因为服务器重新签发了自签名证书，也可能是中间人劫持。请核对以下 SHA-256 指纹。")
                                .font(.caption)
                                .foregroundStyle(palette.muted)
                        }
                    }
                }

                Section("本地已信任指纹") {
                    Text(prompt.expectedThumbprint)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }

                Section("服务器当前指纹") {
                    Text(prompt.actualThumbprint)
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.warning)
                        .textSelection(.enabled)
                }

                Section {
                    RDGlassContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button(role: .cancel) {
                                vm.pendingTlsMismatchPrompt = nil
                                dismiss()
                            } label: {
                                Text("取消")
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                            }
                            .rdGlassButton()
                            .controlSize(.regular)

                            Button {
                                dismiss()
                                Task { await vm.trustPendingTlsFingerprintAndRetry() }
                            } label: {
                                Text("信任新指纹并重试")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(maxWidth: .infinity)
                            }
                            .rdGlassProminentButton(tint: palette.accent)
                            .controlSize(.regular)
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }
            }
            .navigationTitle("TOFU 安全校验")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}
