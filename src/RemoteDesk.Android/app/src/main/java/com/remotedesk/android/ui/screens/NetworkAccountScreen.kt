package com.remotedesk.android.ui.screens

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Shield
import androidx.compose.material.icons.rounded.Sync
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.remotedesk.android.models.AccountSettings
import com.remotedesk.android.ui.theme.LocalMobilePalette
import com.remotedesk.android.ui.theme.RDBadgeTone
import com.remotedesk.android.ui.theme.RDCard
import com.remotedesk.android.ui.theme.RDDangerButton
import com.remotedesk.android.ui.theme.RDPrimaryButton
import com.remotedesk.android.ui.theme.RDQuietButton
import com.remotedesk.android.ui.theme.RDStatusBadge
import com.remotedesk.android.ui.theme.RDSubtleCard
import com.remotedesk.android.ui.theme.RDTextField
import com.remotedesk.android.ui.viewmodel.MobileAppUiState
import com.remotedesk.android.ui.viewmodel.MobileAppViewModel
import com.remotedesk.android.ui.viewmodel.TlsFingerprintMismatchPrompt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NetworkAccountScreen(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
    onSwitchToDevicesTab: () -> Unit,
) {
    val palette = LocalMobilePalette.current
    val horizontalPad = if (isTablet) 24.dp else 16.dp
    val cardSpacing = if (isTablet) 16.dp else 12.dp

    Scaffold(
        containerColor = palette.windowSurface,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "网络与账号",
                        fontWeight = FontWeight.Bold,
                        color = palette.ink,
                    )
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = palette.windowSurface,
                    titleContentColor = palette.ink,
                ),
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = horizontalPad, vertical = if (isTablet) 16.dp else 10.dp),
            verticalArrangement = Arrangement.spacedBy(cardSpacing),
        ) {
            AccountSyncCard(uiState = uiState, viewModel = viewModel, isTablet = isTablet)
            EasyTierNoTunCard(uiState = uiState, viewModel = viewModel, isTablet = isTablet)
            PeerTopologyCard(
                uiState = uiState,
                viewModel = viewModel,
                isTablet = isTablet,
                onSwitchToDevicesTab = onSwitchToDevicesTab,
            )
            Spacer(Modifier.height(8.dp))
        }
    }

    uiState.pendingTlsMismatchPrompt?.let { prompt ->
        TofuTlsMismatchDialog(
            prompt = prompt,
            onDismiss = { viewModel.dismissTlsMismatchPrompt() },
            onTrustAndRetry = { viewModel.trustPendingTlsFingerprintAndRetry() },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AccountSyncCard(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
) {
    val palette = LocalMobilePalette.current
    val sectionSize = if (isTablet) 16.5.sp else 15.5.sp
    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(3.dp),
                ) {
                    Text(
                        text = "账号云同步与 TOFU 安全认证",
                        fontSize = sectionSize,
                        fontWeight = FontWeight.Bold,
                        color = palette.ink,
                    )
                    Text(
                        text = "登录后自动获取虚拟组网参数、在线主机列表与零 PIN 静默授权",
                        fontSize = 12.sp,
                        color = palette.muted,
                    )
                }
                Spacer(Modifier.width(8.dp))
                RDStatusBadge(
                    text = if (uiState.isLoggedIn) "已登录" else "未登录",
                    tone = if (uiState.isLoggedIn) RDBadgeTone.READY else RDBadgeTone.NEUTRAL,
                )
            }

            val thumb = uiState.settings.account?.serverCertThumbprint
            if (!thumb.isNullOrEmpty()) {
                Row(
                    modifier = Modifier
                        .clip(RoundedCornerShape(8.dp))
                        .background(palette.purpleSoft)
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Shield,
                        contentDescription = null,
                        tint = palette.purple,
                        modifier = Modifier.size(15.dp),
                    )
                    Text(
                        text = "TOFU 证书指纹：${thumb.take(20)}…",
                        fontSize = 11.5.sp,
                        fontFamily = FontFamily.Monospace,
                        color = palette.purple,
                    )
                }
            }

            val acct = uiState.settings.account
            if (uiState.isLoggedIn && acct != null) {
                LoggedInAccountPanel(
                    acct = acct,
                    uiState = uiState,
                    viewModel = viewModel,
                    isTablet = isTablet,
                )
            } else {
                LoggedOutAccountPanel(uiState = uiState, viewModel = viewModel)
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun LoggedOutAccountPanel(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
) {
    val palette = LocalMobilePalette.current
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
            val options = listOf(false to "账号登录", true to "邀请码注册")
            options.forEachIndexed { idx, (isReg, label) ->
                SegmentedButton(
                    selected = uiState.isRegisterMode == isReg,
                    onClick = { viewModel.setRegisterMode(isReg) },
                    shape = SegmentedButtonDefaults.itemShape(index = idx, count = options.size),
                    colors = SegmentedButtonDefaults.colors(
                        activeContainerColor = palette.accentSoft,
                        activeContentColor = palette.accent,
                        inactiveContainerColor = palette.quiet,
                        inactiveContentColor = palette.muted,
                    ),
                ) {
                    Text(label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }

        LabeledInput("同步服务器地址") {
            RDTextField(
                value = uiState.syncServerUrlInput,
                onValueChange = { viewModel.setSyncServerUrlInput(it) },
                placeholder = "https://your-server:11020",
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
            )
        }

        LabeledInput("用户名") {
            RDTextField(
                value = uiState.syncUsernameInput,
                onValueChange = { viewModel.setSyncUsernameInput(it) },
                placeholder = "输入账号用户名",
            )
        }

        LabeledInput("密码") {
            RDTextField(
                value = uiState.syncPasswordInput,
                onValueChange = { viewModel.setSyncPasswordInput(it) },
                placeholder = "输入账号密码",
                visualTransformation = PasswordVisualTransformation(),
            )
        }

        if (uiState.isRegisterMode) {
            LabeledInput("服务器邀请码") {
                RDTextField(
                    value = uiState.syncInviteCodeInput,
                    onValueChange = { viewModel.setSyncInviteCodeInput(it) },
                    placeholder = "输入管理员提供的邀请码",
                )
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RDPrimaryButton(
                onClick = { viewModel.submitSyncAuth() },
                enabled = !uiState.isAuthBusy,
                modifier = Modifier.weight(1f),
                contentPadding = PaddingValues(vertical = 11.dp),
            ) {
                if (uiState.isAuthBusy) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(16.dp),
                        strokeWidth = 2.dp,
                        color = Color.White,
                    )
                    Spacer(Modifier.width(6.dp))
                }
                Text(
                    text = if (uiState.isRegisterMode) "注册并自动组网" else "登录并自动组网",
                    fontWeight = FontWeight.SemiBold,
                )
            }

            if (uiState.showResetTlsTrustButton) {
                RDQuietButton(
                    onClick = { viewModel.resetTlsTrust() },
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 11.dp),
                ) {
                    Text("重置 TLS 指纹", fontSize = 13.sp)
                }
            }
        }

        val fb = uiState.syncAccountFeedback
        if (!fb.isNullOrEmpty()) {
            Text(
                text = fb,
                fontSize = 12.5.sp,
                color = if (uiState.syncAccountFeedbackIsError) palette.danger else palette.ready,
            )
        }
    }
}

@Composable
private fun LoggedInAccountPanel(
    acct: AccountSettings,
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
) {
    val palette = LocalMobilePalette.current
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            InfoTile("当前账号", acct.username, accent = false, modifier = Modifier.weight(1f))
            InfoTile(
                "分配虚拟 IP",
                acct.assignedVirtualIpv4 ?: uiState.effectiveLocalVirtualIpv4 ?: "--",
                accent = true,
                modifier = Modifier.weight(1f),
            )
            if (isTablet) {
                InfoTile(
                    "虚拟网络",
                    acct.meshConfig?.networkName ?: "--",
                    accent = false,
                    modifier = Modifier.weight(1f),
                )
            }
        }
        if (!isTablet) {
            InfoTile(
                "虚拟网络",
                acct.meshConfig?.networkName ?: "--",
                accent = false,
                modifier = Modifier.fillMaxWidth(),
            )
        }

        Text(
            text = "服务器：${acct.serverUrl}",
            fontSize = 11.5.sp,
            fontFamily = FontFamily.Monospace,
            color = palette.muted,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RDPrimaryButton(
                onClick = { viewModel.syncNow() },
                enabled = !uiState.isSyncingDevices,
                contentPadding = PaddingValues(horizontal = 14.dp, vertical = 9.dp),
            ) {
                Icon(Icons.Rounded.Sync, contentDescription = null, modifier = Modifier.size(16.dp))
                Spacer(Modifier.width(5.dp))
                Text("立即同步", fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold)
            }

            if (acct.serverCertThumbprint != null) {
                RDQuietButton(
                    onClick = { viewModel.resetTlsTrust() },
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 9.dp),
                ) {
                    Text("重置 TLS", fontSize = 13.sp)
                }
            }

            Spacer(Modifier.weight(1f))

            RDDangerButton(
                onClick = { viewModel.logoutAccount() },
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 9.dp),
            ) {
                Text("退出登录", fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            }
        }

        val fb = uiState.syncAccountFeedback
        if (!fb.isNullOrEmpty()) {
            Text(
                text = fb,
                fontSize = 12.5.sp,
                color = if (uiState.syncAccountFeedbackIsError) palette.danger else palette.ready,
            )
        }
    }
}

@Composable
private fun EasyTierNoTunCard(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
) {
    val palette = LocalMobilePalette.current
    val sectionSize = if (isTablet) 16.5.sp else 15.5.sp
    var expanded by remember { mutableStateOf(false) }

    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Text(
                            text = "EasyTier 虚拟内网 (no-tun)",
                            fontSize = sectionSize,
                            fontWeight = FontWeight.Bold,
                            color = palette.ink,
                        )
                        RDStatusBadge("免 VPN 权限", tone = RDBadgeTone.PURPLE)
                    }
                    Text(
                        text = uiState.easyTierDetailMessage,
                        fontSize = 12.sp,
                        color = palette.muted,
                    )
                }
                Spacer(Modifier.width(8.dp))
                RDStatusBadge(
                    text = if (uiState.easyTierRunning) "运行中" else "未启动",
                    tone = if (uiState.easyTierRunning) RDBadgeTone.READY else RDBadgeTone.NEUTRAL,
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("本机虚拟 IPv4：", fontSize = 13.sp, color = palette.muted)
                Text(
                    text = uiState.effectiveLocalVirtualIpv4 ?: "未分配",
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Bold,
                    fontFamily = FontFamily.Monospace,
                    color = palette.accent,
                )
                Spacer(Modifier.weight(1f))
                val vip = uiState.effectiveLocalVirtualIpv4
                if (vip != null) {
                    RDQuietButton(
                        onClick = {
                            viewModel.copyToClipboard(vip)
                            viewModel.showBanner("已复制虚拟 IP：$vip", RDBadgeTone.READY)
                        },
                        contentPadding = PaddingValues(horizontal = 10.dp, vertical = 6.dp),
                    ) {
                        Text("复制", fontSize = 12.5.sp)
                    }
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                RDPrimaryButton(
                    onClick = { viewModel.startEasyTier() },
                    enabled = uiState.easyTierAvailable,
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 9.dp),
                ) {
                    Text("启动隧道", fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold)
                }
                RDQuietButton(
                    onClick = { viewModel.stopEasyTier() },
                    enabled = uiState.easyTierRunning,
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 9.dp),
                ) {
                    Text("停止", fontSize = 13.5.sp)
                }
                RDQuietButton(
                    onClick = { viewModel.refreshEasyTierStatus() },
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 9.dp),
                ) {
                    Icon(Icons.Rounded.Refresh, contentDescription = null, modifier = Modifier.size(15.dp))
                    Spacer(Modifier.width(4.dp))
                    Text("刷新节点", fontSize = 13.5.sp)
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .clickable { expanded = !expanded }
                    .padding(vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = "手动 no-tun 组网参数配置",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.ink,
                )
                Icon(
                    imageVector = if (expanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                    contentDescription = null,
                    tint = palette.muted,
                )
            }

            AnimatedVisibility(visible = expanded) {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    LabeledInput("中继 / Peer URL") {
                        RDTextField(
                            value = uiState.manualEasyTierPeerUrl,
                            onValueChange = { viewModel.setManualEasyTierPeerUrl(it) },
                            placeholder = "tcp://your-server:11010",
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                        )
                    }
                    LabeledInput("网络名称") {
                        RDTextField(
                            value = uiState.manualEasyTierNetworkName,
                            onValueChange = { viewModel.setManualEasyTierNetworkName(it) },
                            placeholder = "remotedesk-mesh",
                        )
                    }
                    LabeledInput("网络密钥") {
                        RDTextField(
                            value = uiState.manualEasyTierSecret,
                            onValueChange = { viewModel.setManualEasyTierSecret(it) },
                            placeholder = "输入组网密钥",
                            visualTransformation = PasswordVisualTransformation(),
                        )
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text("自动分配虚拟 IP (DHCP)", fontSize = 13.sp, color = palette.ink)
                        Switch(
                            checked = uiState.manualEasyTierAutoAssign,
                            onCheckedChange = { viewModel.setManualEasyTierAutoAssign(it) },
                            colors = SwitchDefaults.colors(checkedTrackColor = palette.accent),
                        )
                    }
                    if (!uiState.manualEasyTierAutoAssign) {
                        LabeledInput("静态虚拟 IPv4") {
                            RDTextField(
                                value = uiState.manualEasyTierVirtualIpv4,
                                onValueChange = { viewModel.setManualEasyTierVirtualIpv4(it) },
                                placeholder = "10.126.126.2/24",
                            )
                        }
                    }
                    RDQuietButton(onClick = { viewModel.saveManualEasyTierConfig() }) {
                        Text("保存组网配置", fontSize = 13.5.sp)
                    }
                    val fb = uiState.easyTierFeedback
                    if (!fb.isNullOrEmpty()) {
                        Text(text = fb, fontSize = 12.sp, color = palette.muted)
                    }
                }
            }
        }
    }
}

@Composable
private fun PeerTopologyCard(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
    onSwitchToDevicesTab: () -> Unit,
) {
    val palette = LocalMobilePalette.current
    val sectionSize = if (isTablet) 16.5.sp else 15.5.sp

    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = "虚拟内网在线节点",
                    fontSize = sectionSize,
                    fontWeight = FontWeight.Bold,
                    color = palette.ink,
                )
                Text(
                    text = "${uiState.easyTierPeerRows.size} 个节点",
                    fontSize = 12.sp,
                    color = palette.muted,
                )
            }

            if (uiState.easyTierPeerRows.isEmpty()) {
                Text(
                    text = "尚未检测到 EasyTier 在线节点，请先登录同步或启动虚拟内网隧道。",
                    fontSize = 13.sp,
                    color = palette.muted,
                    modifier = Modifier.padding(vertical = 4.dp),
                )
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (row in uiState.easyTierPeerRows) {
                        RDSubtleCard(padding = 10.dp) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Column(
                                    modifier = Modifier.weight(1f),
                                    verticalArrangement = Arrangement.spacedBy(2.dp),
                                ) {
                                    Text(
                                        text = row.displayHostname,
                                        fontSize = 14.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = palette.ink,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    Text(
                                        text = row.displayVirtualIpv4,
                                        fontSize = 12.sp,
                                        fontFamily = FontFamily.Monospace,
                                        color = palette.muted,
                                    )
                                }

                                RDStatusBadge(row.connectionBadgeText, tone = row.connectionBadgeTone)

                                Column(horizontalAlignment = Alignment.End) {
                                    Text(
                                        text = row.latencyText,
                                        fontSize = 12.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        fontFamily = FontFamily.Monospace,
                                        color = palette.ink,
                                    )
                                    Text(
                                        text = row.protocolText,
                                        fontSize = 11.sp,
                                        color = palette.muted,
                                    )
                                }

                                if (row.canAddAsDevice) {
                                    RDQuietButton(
                                        onClick = {
                                            viewModel.addPeerAsDevice(row)
                                            onSwitchToDevicesTab()
                                        },
                                        contentPadding = PaddingValues(horizontal = 10.dp, vertical = 6.dp),
                                    ) {
                                        Text("+ 添加", fontSize = 12.5.sp)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun TofuTlsMismatchDialog(
    prompt: TlsFingerprintMismatchPrompt,
    onDismiss: () -> Unit,
    onTrustAndRetry: () -> Unit,
) {
    val palette = LocalMobilePalette.current
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = palette.card,
        titleContentColor = palette.ink,
        title = {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.Warning,
                    contentDescription = null,
                    tint = palette.warning,
                )
                Text("TOFU 安全校验", fontWeight = FontWeight.Bold)
            }
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    text = "同步服务器 TLS 证书指纹发生变化。这可能是因为服务器更换了自签名证书，也可能是中间人劫持。请核对以下 SHA-256 指纹：",
                    fontSize = 13.sp,
                    color = palette.muted,
                )
                RDSubtleCard(padding = 10.dp) {
                    Text("本地已信任指纹", fontSize = 11.5.sp, color = palette.muted)
                    Text(
                        text = prompt.expectedThumbprint,
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        color = palette.ink,
                    )
                }
                RDSubtleCard(padding = 10.dp) {
                    Text("服务器当前指纹", fontSize = 11.5.sp, color = palette.muted)
                    Text(
                        text = prompt.actualThumbprint,
                        fontSize = 11.sp,
                        fontFamily = FontFamily.Monospace,
                        color = palette.warning,
                    )
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onTrustAndRetry) {
                Text("信任新指纹并重试", color = palette.accent, fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("取消", color = palette.muted)
            }
        },
    )
}

@Composable
private fun LabeledInput(
    label: String,
    content: @Composable () -> Unit,
) {
    val palette = LocalMobilePalette.current
    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Text(
            text = label,
            fontSize = 12.sp,
            fontWeight = FontWeight.Medium,
            color = palette.muted,
        )
        content()
    }
}

@Composable
private fun InfoTile(
    title: String,
    value: String,
    accent: Boolean,
    modifier: Modifier = Modifier,
) {
    val palette = LocalMobilePalette.current
    RDSubtleCard(modifier = modifier, padding = 10.dp) {
        Text(text = title, fontSize = 11.sp, color = palette.muted)
        Text(
            text = value,
            fontSize = 13.5.sp,
            fontWeight = FontWeight.Bold,
            fontFamily = if (accent) FontFamily.Monospace else FontFamily.Default,
            color = if (accent) palette.accent else palette.ink,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
