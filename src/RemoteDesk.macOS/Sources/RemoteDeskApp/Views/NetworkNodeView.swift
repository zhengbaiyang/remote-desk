import SwiftUI
import RemoteDeskCore

public struct NetworkNodeView: View {
    @EnvironmentObject private var vm: AppViewModel
    @Environment(\.palette) private var palette
    @State private var isManualConfigExpanded: Bool = false

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                accountCloudSyncCard
                if vm.isLoggedIn {
                    syncedCloudDevicesCard
                }
                easyTierMeshCard
                peerTopologyCard
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }

    // MARK: - Account Cloud Sync Card

    private var accountCloudSyncCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("账号云同步与自动组网")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.ink)
                    Text("登录同账号后自动分配固定虚拟 IP、同步设备状态并支持零 PIN 静默配对")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.muted)
                }
                Spacer()
                if let thumb = vm.settings.account?.serverCertThumbprint, !thumb.isEmpty {
                    RDStatusBadge("TLS TOFU \(String(thumb.prefix(10)))…", tone: .purple)
                }
                RDStatusBadge(
                    vm.isLoggedIn ? "已登录" : (vm.hasUnreadableLegacySession ? "需重新登录" : "未登录"),
                    tone: vm.isLoggedIn ? .ready : (vm.hasUnreadableLegacySession ? .warning : .neutral)
                )
            }

            if vm.isLoggedIn, let acct = vm.settings.account {
                loggedInPanel(acct)
            } else {
                loggedOutPanel
            }
        }
        .rdCard()
    }

    private var loggedOutPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Login / Invite-Code Register Segmented Switch
            HStack(spacing: 2) {
                authModePill("账号登录", isRegister: false)
                authModePill("邀请码注册", isRegister: true)
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.surfaceSubtle))

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    labeledField("同步服务器地址") {
                        TextField("https://your-server:11020", text: $vm.syncServerUrlInput)
                            .textFieldStyle(RDTextFieldStyle())
                    }
                    labeledField("用户名") {
                        TextField("输入账号用户名", text: $vm.syncUsernameInput)
                            .textFieldStyle(RDTextFieldStyle())
                    }
                }
                GridRow {
                    labeledField("密码") {
                        SecureField("输入账号密码", text: $vm.syncPasswordInput)
                            .textFieldStyle(RDTextFieldStyle())
                            .onSubmit { Task { await vm.submitSyncAuth() } }
                    }
                    if vm.isRegisterMode {
                        labeledField("服务器邀请码") {
                            TextField("填写管理员发放的邀请码", text: $vm.syncInviteCodeInput)
                                .textFieldStyle(RDTextFieldStyle())
                                .onSubmit { Task { await vm.submitSyncAuth() } }
                        }
                    } else {
                        Color.clear.frame(height: 1)
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await vm.submitSyncAuth() }
                } label: {
                    HStack(spacing: 6) {
                        if vm.isAuthBusy {
                            ProgressView().controlSize(.small).tint(.white)
                        }
                        Text(vm.isRegisterMode ? "注册并自动组网" : "登录并自动组网")
                    }
                }
                .buttonStyle(RDPrimaryButtonStyle())
                .disabled(vm.isAuthBusy)

                if vm.showResetTlsTrustButton {
                    Button("重置 TLS 指纹信任") {
                        vm.resetTlsTrust()
                    }
                    .buttonStyle(RDQuietButtonStyle())
                }
            }

            if let fb = vm.syncAccountFeedback, !fb.isEmpty {
                Text(fb)
                    .font(.system(size: 12))
                    .foregroundStyle(vm.syncAccountFeedbackIsError ? palette.danger : palette.ready)
            }
        }
    }

    @ViewBuilder
    private func loggedInPanel(_ acct: AccountSettings) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("当前账号")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                    Text(acct.username)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.ink)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .rdSubtleCard()

                VStack(alignment: .leading, spacing: 3) {
                    Text("分配虚拟 IP")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                    Text(acct.assignedVirtualIpv4 ?? vm.effectiveLocalVirtualIpv4 ?? "--")
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .rdSubtleCard()

                VStack(alignment: .leading, spacing: 3) {
                    Text("虚拟网络 / 服务器")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                    Text(acct.meshConfig?.networkName ?? "--")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    Text(acct.serverUrl)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .rdSubtleCard()
            }

            HStack(spacing: 10) {
                Button {
                    Task { await vm.syncNow() }
                } label: {
                    Label("立即同步设备", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(RDPrimaryButtonStyle())

                if acct.serverCertThumbprint != nil {
                    Button("重置 TLS 指纹信任") {
                        vm.resetTlsTrust()
                    }
                    .buttonStyle(RDQuietButtonStyle())
                }

                Spacer()

                Button("退出登录") {
                    Task { await vm.logoutAccount() }
                }
                .buttonStyle(RDDangerButtonStyle())
            }

            if let fb = vm.syncAccountFeedback, !fb.isEmpty {
                Text(fb)
                    .font(.system(size: 12))
                    .foregroundStyle(vm.syncAccountFeedbackIsError ? palette.danger : palette.ready)
            }
        }
    }

    // MARK: - Cloud Synced Devices Card

    private var syncedCloudDevicesCard: some View {
        let remotes = vm.remoteSyncedDevices
        let onlineCount = vm.onlineRemoteDeviceCount

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("同账号云同步设备")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("来自同步服务器的实时在线状态（即使 EasyTier 尚未启动也可查看）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                }
                Spacer()
                RDStatusBadge("\(onlineCount) 在线 / 共 \(remotes.count) 台", tone: onlineCount > 0 ? .ready : .neutral)
            }

            if remotes.isEmpty {
                Text("当前账号暂无其他已同步设备；请在另一台电脑登录同一账号后自动出现。")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(remotes) { dev in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(dev.isOnline ? palette.ready : palette.muted.opacity(0.45))
                                .frame(width: 8, height: 8)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(dev.name)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(palette.ink)
                                    if let os = dev.osVersion, !os.isEmpty {
                                        Text(os)
                                            .font(.system(size: 10))
                                            .foregroundStyle(palette.muted)
                                            .lineLimit(1)
                                    }
                                }
                                Text("\(dev.virtualIpv4.isEmpty ? dev.hostname : dev.virtualIpv4)\(dev.lanIpv4.map { " · LAN \($0)" } ?? "")")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.muted)
                            }

                            Spacer()

                            RDStatusBadge(
                                dev.isOnline ? (dev.sunshineReady ? "在线就绪" : "在线") : "离线",
                                tone: dev.isOnline ? .ready : .neutral
                            )

                            Button("前往控制") {
                                vm.selectedTab = .remote
                                vm.selectDevice("cloud:\(dev.id)")
                            }
                            .buttonStyle(RDQuietButtonStyle(horizontalPadding: 10, verticalPadding: 5))
                        }
                        .rdSubtleCard(padding: 10, cornerRadius: 10)
                    }
                }
            }
        }
        .rdCard()
    }

    // MARK: - EasyTier Mesh Card

    private var easyTierMeshCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("EasyTier 虚拟内网组网")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.ink)
                    Text(vm.easyTierStatus.detailMessage ?? "正在检测 EasyTier 状态…")
                        .font(.system(size: 12))
                        .foregroundStyle(vm.easyTierStatus.needsElevationWarning ? palette.warning : palette.muted)
                }
                Spacer()
                RDStatusBadge(
                    vm.easyTierStatus.running ? (vm.easyTierStatus.managedByService ? "守护托管运行中" : "运行中") : "未启动",
                    tone: vm.easyTierStatus.running ? .ready : .neutral
                )
            }

            HStack(spacing: 10) {
                Text("本机虚拟 IPv4：")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.muted)

                Text(vm.effectiveLocalVirtualIpv4 ?? "未分配")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.accent)

                Button("复制") {
                    if let ip = vm.effectiveLocalVirtualIpv4 {
                        vm.copyToPasteboard(ip)
                        vm.showBanner("已复制虚拟 IP：\(ip)", tone: .ready)
                    }
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 8, verticalPadding: 4))
                .disabled(vm.effectiveLocalVirtualIpv4 == nil)

                Spacer()

                Button("启动组网") {
                    Task { await vm.startEasyTier() }
                }
                .buttonStyle(RDPrimaryButtonStyle(horizontalPadding: 14, verticalPadding: 7))

                Button("停止组网") {
                    Task { await vm.stopEasyTier() }
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))

                Button {
                    Task { await vm.refreshEasyTierStatus() }
                } label: {
                    Label("刷新节点", systemImage: "arrow.clockwise")
                }
                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 12, verticalPadding: 7))
            }

            if vm.easyTierStatus.needsElevationWarning || (!vm.easyTierStatus.running && vm.daemonStatus?.isSystemService != true) {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.warning)
                    Text("macOS 创建 EasyTier 虚拟网卡 (utun) 需要管理员权限；如需跨网直连，请在「本机被控」安装系统守护服务。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.muted)
                    Spacer(minLength: 6)
                    Button("前往配置守护服务") {
                        vm.selectedTab = .host
                    }
                    .buttonStyle(RDQuietButtonStyle(horizontalPadding: 10, verticalPadding: 5))
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.warningSoft))
            }

            DisclosureGroup("手动组网参数配置", isExpanded: $isManualConfigExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        GridRow {
                            labeledField("中继 / Peer URL") {
                                TextField("tcp://your-server:11010", text: $vm.manualEasyTierPeerUrl)
                                    .textFieldStyle(RDTextFieldStyle())
                            }
                            labeledField("网络名称") {
                                TextField("remotedesk-mesh", text: $vm.manualEasyTierNetworkName)
                                    .textFieldStyle(RDTextFieldStyle())
                            }
                        }
                        GridRow {
                            labeledField("网络密钥") {
                                SecureField("输入组网密钥", text: $vm.manualEasyTierSecret)
                                    .textFieldStyle(RDTextFieldStyle())
                            }
                            labeledField("静态虚拟 IPv4（关闭自动分配时填写）") {
                                TextField("例如：10.126.126.2/24", text: $vm.manualEasyTierVirtualIpv4)
                                    .textFieldStyle(RDTextFieldStyle())
                                    .disabled(vm.manualEasyTierAutoAssign)
                            }
                        }
                    }

                    HStack(spacing: 18) {
                        Toggle("自动分配虚拟 IP (-d)", isOn: $vm.manualEasyTierAutoAssign)
                        Toggle("随应用自启组网", isOn: $vm.manualEasyTierAutoStart)
                        Spacer()
                        Button("保存组网配置") {
                            Task { await vm.saveManualEasyTierConfig() }
                        }
                        .buttonStyle(RDQuietButtonStyle())
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.ink)

                    if let fb = vm.easyTierFeedback, !fb.isEmpty {
                        Text(fb)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.muted)
                    }
                }
                .padding(.top, 10)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(palette.ink)
        }
        .rdCard()
    }

    // MARK: - Live Peer Topology Card

    private var peerTopologyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("虚拟内网在线节点拓扑")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Text("\(vm.easyTierPeerRows.count) 个节点")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
            }

            if vm.easyTierPeerRows.isEmpty {
                Text("尚未检测到 EasyTier 在线节点，请先登录同步或启动虚拟组网。")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.muted)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(vm.easyTierPeerRows) { row in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.displayHostname)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(palette.ink)
                                Text(row.displayVirtualIpv4)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.muted)
                            }

                            Spacer()

                            RDStatusBadge(row.connectionBadgeText, tone: row.connectionBadgeTone)

                            VStack(alignment: .trailing, spacing: 1) {
                                Text(row.latencyText)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(palette.ink)
                                Text(row.protocolText)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.muted)
                            }
                            .frame(width: 72, alignment: .trailing)

                            if row.canAddAsDevice {
                                Button("+ 添加设备") {
                                    vm.addPeerAsDevice(row)
                                }
                                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 10, verticalPadding: 5))
                            } else if row.isAlreadyAdded {
                                Button("定位设备") {
                                    vm.locateExistingPeerDevice(row)
                                }
                                .buttonStyle(RDQuietButtonStyle(horizontalPadding: 10, verticalPadding: 5))
                            } else {
                                Text(row.isSelf ? "本机节点" : "中继节点")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.muted)
                                    .frame(width: 68, alignment: .trailing)
                            }
                        }
                        .rdSubtleCard(padding: 10, cornerRadius: 10)
                    }
                }
            }
        }
        .rdCard()
    }

    // MARK: - Helpers

    @ViewBuilder
    private func authModePill(_ title: String, isRegister: Bool) -> some View {
        let selected = vm.isRegisterMode == isRegister
        Button {
            vm.isRegisterMode = isRegister
        } label: {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? palette.ink : palette.muted)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? palette.segmentThumb : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.muted)
            content()
        }
    }
}
