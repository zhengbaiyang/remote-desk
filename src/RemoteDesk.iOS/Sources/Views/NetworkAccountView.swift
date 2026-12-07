import SwiftUI
import RemoteDeskCore

public struct NetworkAccountView: View {
    @EnvironmentObject private var vm: MobileAppViewModel
    @Environment(\.palette) private var palette
    @Environment(\.layoutMetrics) private var metrics

    @State private var isManualEasyTierExpanded: Bool = false

    public var onSwitchToDevicesTab: (() -> Void)?

    public init(onSwitchToDevicesTab: (() -> Void)? = nil) {
        self.onSwitchToDevicesTab = onSwitchToDevicesTab
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.cardSpacing) {
                accountSyncCard
                easyTierNoTunCard
                peerTopologyCard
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
        .navigationTitle("网络与账号")
        .sheet(item: $vm.pendingTlsMismatchPrompt) { prompt in
            TofuTlsMismatchSheet(prompt: prompt)
                .environmentObject(vm)
                .environment(\.palette, palette)
        }
    }

    // MARK: - Account Cloud Sync Card

    private var accountSyncCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("账号云同步与 TOFU 安全认证")
                        .font(.system(size: metrics.sectionTitleSize, weight: .bold))
                        .foregroundStyle(palette.ink)
                    Text("登录后自动获取虚拟组网参数、在线主机列表与零 PIN 静默授权")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                }
                Spacer()
                RDStatusBadge(vm.isLoggedIn ? "已登录" : "未登录", tone: vm.isLoggedIn ? .ready : .neutral)
            }

            if let thumb = vm.settings.account?.serverCertThumbprint, !thumb.isEmpty {
                let thumbShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(palette.purple)
                    Text("TOFU 证书指纹：\(String(thumb.prefix(20)))…")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.purple)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    ZStack {
                        thumbShape.fill(.ultraThinMaterial)
                        thumbShape.fill(palette.purpleSoft)
                    }
                }
                .overlay(
                    thumbShape.strokeBorder(
                        LinearGradient(
                            colors: [
                                palette.glassRimTop.opacity(0.65),
                                palette.purple.opacity(0.24)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
                )
            }

            if vm.isLoggedIn, let acct = vm.settings.account {
                loggedInPanel(acct)
            } else {
                loggedOutPanel
            }
        }
        .rdCard(padding: metrics.cardPadding)
    }

    private var loggedOutPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("认证模式", selection: $vm.isRegisterMode) {
                Text("账号登录").tag(false)
                Text("邀请码注册").tag(true)
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 10) {
                labeledField("同步服务器地址") {
                    TextField("https://your-server:11020", text: $vm.syncServerUrlInput)
                        .textFieldStyle(RDTextFieldStyle())
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                labeledField("用户名") {
                    TextField("输入账号用户名", text: $vm.syncUsernameInput)
                        .textFieldStyle(RDTextFieldStyle())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                labeledField("密码") {
                    SecureField("输入账号密码", text: $vm.syncPasswordInput)
                        .textFieldStyle(RDTextFieldStyle())
                }

                if vm.isRegisterMode {
                    labeledField("服务器邀请码") {
                        TextField("输入管理员提供的邀请码", text: $vm.syncInviteCodeInput)
                            .textFieldStyle(RDTextFieldStyle())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await vm.submitSyncAuth() }
                } label: {
                    HStack(spacing: 6) {
                        if vm.isAuthBusy {
                            ProgressView()
                                .controlSize(.small)
                                .tint(palette.isDark ? Color(hex: 0x5AC8FA) : palette.accent)
                        }
                        Text(vm.isRegisterMode ? "注册并自动组网" : "登录并自动组网")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(RDPrimaryButtonStyle(verticalPadding: 11))
                .disabled(vm.isAuthBusy)

                if vm.showResetTlsTrustButton {
                    Button("重置 TLS 指纹") {
                        vm.resetTlsTrust()
                    }
                    .buttonStyle(RDQuietButtonStyle(verticalPadding: 11))
                }
            }

            if let fb = vm.syncAccountFeedback, !fb.isEmpty {
                Text(fb)
                    .font(.system(size: 12.5))
                    .foregroundStyle(vm.syncAccountFeedbackIsError ? palette.danger : palette.ready)
            }
        }
    }

    @ViewBuilder
    private func loggedInPanel(_ acct: AccountSettings) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let columns = metrics.isCompact
                ? [GridItem(.flexible()), GridItem(.flexible())]
                : [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]

            LazyVGrid(columns: columns, spacing: 10) {
                infoTile("当前账号", value: acct.username, accent: false)
                infoTile("分配虚拟 IP", value: acct.assignedVirtualIpv4 ?? vm.effectiveLocalVirtualIpv4 ?? "--", accent: true)
                infoTile("虚拟网络", value: acct.meshConfig?.networkName ?? "--", accent: false)
            }

            Text("服务器：\(acct.serverUrl)")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.muted)
                .lineLimit(1)

            HStack(spacing: 10) {
                Button {
                    Task { await vm.syncNow() }
                } label: {
                    Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 14, verticalPadding: 9))
                .disabled(vm.isSyncingDevices)

                if acct.serverCertThumbprint != nil {
                    Button("重置 TLS") {
                        vm.resetTlsTrust()
                    }
                    .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 9))
                }

                Spacer()

                Button("退出登录") {
                    Task { await vm.logoutAccount() }
                }
                .buttonStyle(RDDangerButtonStyle(horizontalPadding: 12, verticalPadding: 9))
            }

            if let fb = vm.syncAccountFeedback, !fb.isEmpty {
                Text(fb)
                    .font(.system(size: 12.5))
                    .foregroundStyle(vm.syncAccountFeedbackIsError ? palette.danger : palette.ready)
            }
        }
    }

    // MARK: - EasyTier No-Tun Mesh Card

    private var easyTierNoTunCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("EasyTier 虚拟内网 (no-tun)")
                            .font(.system(size: metrics.sectionTitleSize, weight: .bold))
                            .foregroundStyle(palette.ink)
                        RDStatusBadge("免 VPN 权限", tone: .purple)
                    }
                    Text(vm.easyTierDetailMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                }
                Spacer()
                RDStatusBadge(vm.easyTierRunning ? "运行中" : "未启动", tone: vm.easyTierRunning ? .ready : .neutral)
            }

            HStack(spacing: 10) {
                Text("本机虚拟 IPv4：")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)
                Text(vm.effectiveLocalVirtualIpv4 ?? "未分配")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.accent)
                Spacer()
                if let ip = vm.effectiveLocalVirtualIpv4 {
                    Button("复制") {
                        vm.copyToPasteboard(ip)
                        vm.showBanner("已复制虚拟 IP：\(ip)", tone: .ready)
                    }
                    .buttonStyle(RDQuietButtonStyle(horizontalPadding: 10, verticalPadding: 6))
                }
            }

            HStack(spacing: 10) {
                Button("启动隧道") {
                    Task { await vm.startEasyTier() }
                }
                .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 14, verticalPadding: 9))
                .disabled(!vm.easyTierAvailable)

                Button("停止") {
                    Task { await vm.stopEasyTier() }
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 9))
                .disabled(!vm.easyTierRunning)

                Button {
                    Task { await vm.refreshEasyTierStatus() }
                } label: {
                    Label("刷新节点", systemImage: "arrow.clockwise")
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 9))
            }

            DisclosureGroup("手动 no-tun 组网参数配置", isExpanded: $isManualEasyTierExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    labeledField("中继 / Peer URL") {
                        TextField("tcp://your-server:11010", text: $vm.manualEasyTierPeerUrl)
                            .textFieldStyle(RDTextFieldStyle())
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeledField("网络名称") {
                        TextField("remotedesk-mesh", text: $vm.manualEasyTierNetworkName)
                            .textFieldStyle(RDTextFieldStyle())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    labeledField("网络密钥") {
                        SecureField("输入组网密钥", text: $vm.manualEasyTierSecret)
                            .textFieldStyle(RDTextFieldStyle())
                    }
                    Toggle("自动分配虚拟 IP (DHCP)", isOn: $vm.manualEasyTierAutoAssign)
                        .font(.system(size: 13))
                        .tint(palette.accent)
                    if !vm.manualEasyTierAutoAssign {
                        labeledField("静态虚拟 IPv4") {
                            TextField("10.126.126.2/24", text: $vm.manualEasyTierVirtualIpv4)
                                .textFieldStyle(RDTextFieldStyle())
                                .keyboardType(.decimalPad)
                        }
                    }

                    Button("保存组网配置") {
                        Task { await vm.saveManualEasyTierConfig() }
                    }
                    .buttonStyle(RDQuietButtonStyle())

                    if let fb = vm.easyTierFeedback, !fb.isEmpty {
                        Text(fb)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                    }
                }
                .padding(.top, 10)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(palette.ink)
        }
        .rdCard(padding: metrics.cardPadding)
    }

    // MARK: - Online Mesh Peer List

    private var peerTopologyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("虚拟内网在线节点")
                    .font(.system(size: metrics.sectionTitleSize, weight: .bold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Text("\(vm.easyTierPeerRows.count) 个节点")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
            }

            if vm.easyTierPeerRows.isEmpty {
                Text("尚未检测到 EasyTier 在线节点，请先登录同步或启动虚拟内网隧道。")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 8) {
                    ForEach(vm.easyTierPeerRows) { row in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.displayHostname)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                Text(row.displayVirtualIpv4)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(palette.muted)
                            }
                            Spacer()
                            RDStatusBadge(row.connectionBadgeText, tone: row.connectionBadgeTone)
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(row.latencyText)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(palette.ink)
                                Text(row.protocolText)
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.muted)
                            }
                            if row.canAddAsDevice {
                                Button("+ 添加") {
                                    vm.addPeerAsDevice(row)
                                    onSwitchToDevicesTab?()
                                }
                                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 10, verticalPadding: 6))
                            }
                        }
                        .rdSubtleCard(padding: 10)
                    }
                }
            }
        }
        .rdCard(padding: metrics.cardPadding)
    }

    // MARK: - Helpers

    @ViewBuilder
    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.muted)
            content()
        }
    }

    @ViewBuilder
    private func infoTile(_ title: String, value: String, accent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(palette.muted)
            Text(value)
                .font(.system(size: 13.5, weight: .bold, design: accent ? .monospaced : .default))
                .foregroundStyle(accent ? palette.accent : palette.ink)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .rdSubtleCard(padding: 10)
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
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(palette.warning)
                    Text("同步服务器 TLS 证书指纹发生变化")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.ink)
                }

                Text("这可能是因为服务器重新签发或更换了自签名证书，也可能是中间人劫持。请核对以下 SHA-256 指纹：")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.muted)

                VStack(alignment: .leading, spacing: 6) {
                    Text("本地已信任指纹")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                    Text(prompt.expectedThumbprint)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.ink)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .rdSubtleCard()

                VStack(alignment: .leading, spacing: 6) {
                    Text("服务器当前指纹")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                    Text(prompt.actualThumbprint)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.warning)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .rdSubtleCard()

                HStack(spacing: 10) {
                    Button {
                        vm.pendingTlsMismatchPrompt = nil
                        dismiss()
                    } label: {
                        Text("取消")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(RDQuietButtonStyle())

                    Button {
                        dismiss()
                        Task { await vm.trustPendingTlsFingerprintAndRetry() }
                    } label: {
                        Text("信任新指纹并重试")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(RDPrimaryButtonStyle())
                }
                .padding(.top, 6)

                Spacer()
            }
            .padding(20)
            .background(LiquidGlassBackdrop())
            .navigationTitle("TOFU 安全校验")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}
