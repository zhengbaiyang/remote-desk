package com.remotedesk.android.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.remotedesk.android.models.DeviceProfile
import com.remotedesk.android.ui.theme.LocalMobilePalette
import com.remotedesk.android.ui.theme.RDBadgeTone
import com.remotedesk.android.ui.theme.RDCard
import com.remotedesk.android.ui.theme.RDPrimaryButton
import com.remotedesk.android.ui.theme.RDQuietButton
import com.remotedesk.android.ui.theme.RDStatusBadge
import com.remotedesk.android.ui.theme.RDTextField
import com.remotedesk.android.ui.viewmodel.MobileAppUiState
import com.remotedesk.android.ui.viewmodel.MobileAppViewModel
import com.remotedesk.android.ui.viewmodel.UnifiedDeviceItem
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DevicesScreen(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
    onSwitchToNetworkTab: () -> Unit,
) {
    val palette = LocalMobilePalette.current
    val scope = rememberCoroutineScope()
    val horizontalPad = if (isTablet) 24.dp else 16.dp
    val cardSpacing = if (isTablet) 16.dp else 12.dp
    val columns = if (isTablet) 2 else 1

    Scaffold(
        containerColor = palette.windowSurface,
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = "我的设备",
                        fontWeight = FontWeight.Bold,
                        color = palette.ink,
                    )
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = palette.windowSurface,
                    titleContentColor = palette.ink,
                ),
                actions = {
                    if (uiState.isLoggedIn) {
                        IconButton(
                            onClick = { viewModel.syncNow() },
                            enabled = !uiState.isSyncingDevices,
                        ) {
                            if (uiState.isSyncingDevices) {
                                CircularProgressIndicator(
                                    modifier = Modifier.size(18.dp),
                                    strokeWidth = 2.dp,
                                    color = palette.accent,
                                )
                            } else {
                                Icon(
                                    imageVector = Icons.Rounded.Refresh,
                                    contentDescription = "同步刷新",
                                    tint = palette.accent,
                                )
                            }
                        }
                    }
                    IconButton(onClick = { viewModel.presentAddDeviceSheet() }) {
                        Icon(
                            imageVector = Icons.Rounded.Add,
                            contentDescription = "添加主机",
                            tint = palette.accent,
                        )
                    }
                },
            )
        },
    ) { innerPadding ->
        LazyVerticalGrid(
            columns = GridCells.Fixed(columns),
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
            contentPadding = PaddingValues(
                horizontal = horizontalPad,
                vertical = if (isTablet) 16.dp else 10.dp,
            ),
            horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalArrangement = Arrangement.spacedBy(cardSpacing),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                HeaderStatusCard(uiState = uiState, isTablet = isTablet)
            }

            item(span = { GridItemSpan(maxLineSpan) }) {
                DeviceSearchBar(
                    query = uiState.deviceSearchText,
                    onQueryChange = { viewModel.setDeviceSearchText(it) },
                )
            }

            if (uiState.filteredDevices.isEmpty()) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    EmptyDeviceStateCard(
                        uiState = uiState,
                        isTablet = isTablet,
                        onAddDevice = { viewModel.presentAddDeviceSheet() },
                        onSwitchToNetworkTab = onSwitchToNetworkTab,
                    )
                }
            } else {
                items(
                    items = uiState.filteredDevices,
                    key = { it.uniqueKey },
                ) { item ->
                    DeviceCard(
                        item = item,
                        isBusyGlobal = uiState.isConnectingOrPairing,
                        isTablet = isTablet,
                        onConnect = { viewModel.connectDevice(item) },
                        onPair = { viewModel.pairDevice(item) },
                        onRename = { viewModel.beginRenameDevice(item) },
                        onEdit = { viewModel.presentEditDeviceSheet(item) },
                        onDelete = { viewModel.requestDeleteDevice(item) },
                    )
                }
            }
        }
    }

    if (uiState.isPresentingDeviceSheet) {
        ManualHostEditorDialog(
            editingDevice = uiState.editingManualDevice,
            onDismiss = { viewModel.dismissDeviceSheet() },
            onSave = { name, host, appName ->
                viewModel.saveManualDevice(name, host, appName)
            },
        )
    }

    uiState.securityPinPromptDevice?.let { promptDevice ->
        SecurityPinDialog(
            device = promptDevice,
            hint = uiState.securityPinPromptHint,
            pinInput = uiState.connectSecurityPinInput,
            isBusy = uiState.isConnectingOrPairing,
            onPinChange = { viewModel.setConnectSecurityPinInput(it) },
            onDismiss = { viewModel.dismissSecurityPinPrompt() },
            onSubmit = { viewModel.connectDevice(promptDevice, securityPin = uiState.connectSecurityPinInput) },
        )
    }

    if (uiState.manualPairPin != null) {
        ManualPinPairingDialog(
            pin = uiState.manualPairPin,
            deviceName = uiState.manualPairDeviceName ?: "远程电脑",
            onDismiss = { viewModel.cancelManualPinDisplay() },
        )
    }

    uiState.renamingDeviceItem?.let { item ->
        RenameDeviceDialog(
            item = item,
            input = uiState.renameDeviceInput,
            onInputChange = { viewModel.setRenameDeviceInput(it) },
            onDismiss = { viewModel.dismissRenameDevice() },
            confirmRenameAsync = { viewModel.confirmRenameDevice() },
        )
    }

    uiState.pendingDeleteDevice?.let { item ->
        AlertDialog(
            onDismissRequest = { viewModel.requestDeleteDevice(null) },
            containerColor = palette.card,
            titleContentColor = palette.ink,
            textContentColor = palette.muted,
            title = { Text("确认移除设备", fontWeight = FontWeight.Bold) },
            text = {
                Text(
                    if (item.isCloudSynced) {
                        "确定要从云端同步账号中移除「${item.displayName}」吗？"
                    } else {
                        "确定要从本地列表中移除「${item.displayName}」(${item.primaryHost}) 吗？"
                    },
                )
            },
            confirmButton = {
                TextButton(onClick = { viewModel.confirmDeleteDevice(item) }) {
                    Text("确认移除", color = palette.danger, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { viewModel.requestDeleteDevice(null) }) {
                    Text("取消", color = palette.muted)
                }
            },
        )
    }
}

@Composable
private fun HeaderStatusCard(
    uiState: MobileAppUiState,
    isTablet: Boolean,
) {
    val palette = LocalMobilePalette.current
    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = uiState.localDisplayName,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.ink,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    RDStatusBadge("主控端", tone = RDBadgeTone.ACCENT)
                    if (uiState.easyTierRunning) {
                        RDStatusBadge("no-tun", tone = RDBadgeTone.READY)
                    }
                }
                val opts = uiState.activeStreamOptions
                Text(
                    text = if (uiState.isLoggedIn) {
                        "在线 ${uiState.onlineRemoteDeviceCount} 台 · 共 ${uiState.unifiedDevices.size} 台设备 · ${opts.width}×${opts.height} @ ${opts.fps}fps"
                    } else {
                        "支持局域网直连或登录账号跨网组网 · ${opts.width}×${opts.height} @ ${opts.fps}fps"
                    },
                    fontSize = 12.sp,
                    color = palette.muted,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun DeviceSearchBar(
    query: String,
    onQueryChange: (String) -> Unit,
) {
    val palette = LocalMobilePalette.current
    RDTextField(
        value = query,
        onValueChange = onQueryChange,
        placeholder = "搜索设备名称、IP 或系统…",
        trailingIcon = {
            if (query.isNotEmpty()) {
                IconButton(onClick = { onQueryChange("") }) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = "清除搜索",
                        tint = palette.muted,
                        modifier = Modifier.size(18.dp),
                    )
                }
            } else {
                Icon(
                    imageVector = Icons.Rounded.Search,
                    contentDescription = null,
                    tint = palette.muted,
                    modifier = Modifier.size(18.dp),
                )
            }
        },
    )
}

@Composable
private fun DeviceCard(
    item: UnifiedDeviceItem,
    isBusyGlobal: Boolean,
    isTablet: Boolean,
    onConnect: () -> Unit,
    onPair: () -> Unit,
    onRename: () -> Unit,
    onEdit: () -> Unit,
    onDelete: () -> Unit,
) {
    val palette = LocalMobilePalette.current
    var menuExpanded by remember { mutableStateOf(false) }

    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(
                    modifier = Modifier
                        .padding(top = 5.dp)
                        .size(10.dp)
                        .clip(CircleShape)
                        .background(if (item.isOnline) palette.ready else palette.muted.copy(alpha = 0.45f)),
                )

                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = item.displayName,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.Bold,
                            color = palette.ink,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (item.osBadge != null) {
                            RDStatusBadge(item.osBadge, tone = RDBadgeTone.NEUTRAL)
                        }
                        if (item.securityPinRequired) {
                            Icon(
                                imageVector = Icons.Rounded.Lock,
                                contentDescription = "需要安全密码",
                                tint = palette.warning,
                                modifier = Modifier.size(14.dp),
                            )
                        }
                    }

                    Text(
                        text = item.targetSubtitle,
                        fontSize = 12.sp,
                        fontFamily = FontFamily.Monospace,
                        color = palette.muted,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )

                    if (item.busyDetail != null) {
                        Text(
                            text = item.busyDetail,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.Medium,
                            color = palette.warning,
                        )
                    }
                }

                RDStatusBadge(item.linkBadgeText, tone = item.linkBadgeTone)
            }

            HorizontalDivider(color = palette.line)

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                RDPrimaryButton(
                    onClick = onConnect,
                    enabled = !isBusyGlobal && !item.isBusy,
                    modifier = Modifier.weight(1f),
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 9.dp),
                ) {
                    Icon(
                        imageVector = Icons.Rounded.PlayArrow,
                        contentDescription = null,
                        modifier = Modifier.size(16.dp),
                    )
                    Spacer(Modifier.width(4.dp))
                    Text("连接", fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                }

                RDQuietButton(
                    onClick = onPair,
                    enabled = !isBusyGlobal,
                    contentPadding = PaddingValues(horizontal = 12.dp, vertical = 9.dp),
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Link,
                        contentDescription = null,
                        modifier = Modifier.size(15.dp),
                    )
                    Spacer(Modifier.width(4.dp))
                    Text("配对", fontSize = 13.5.sp, fontWeight = FontWeight.Medium)
                }

                Box {
                    IconButton(
                        onClick = { menuExpanded = true },
                        modifier = Modifier
                            .size(38.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(palette.quiet)
                            .border(1.dp, palette.line, RoundedCornerShape(10.dp)),
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.MoreVert,
                            contentDescription = "更多操作",
                            tint = palette.muted,
                            modifier = Modifier.size(18.dp),
                        )
                    }

                    DropdownMenu(
                        expanded = menuExpanded,
                        onDismissRequest = { menuExpanded = false },
                        modifier = Modifier.background(palette.card),
                    ) {
                        DropdownMenuItem(
                            text = { Text("重命名", color = palette.ink) },
                            leadingIcon = {
                                Icon(Icons.Rounded.Edit, contentDescription = null, tint = palette.ink)
                            },
                            onClick = {
                                menuExpanded = false
                                onRename()
                            },
                        )
                        if (!item.isCloudSynced) {
                            DropdownMenuItem(
                                text = { Text("编辑主机地址", color = palette.ink) },
                                leadingIcon = {
                                    Icon(Icons.Rounded.Tune, contentDescription = null, tint = palette.ink)
                                },
                                onClick = {
                                    menuExpanded = false
                                    onEdit()
                                },
                            )
                        }
                        HorizontalDivider(color = palette.line)
                        DropdownMenuItem(
                            text = { Text("移除设备", color = palette.danger) },
                            leadingIcon = {
                                Icon(Icons.Rounded.Delete, contentDescription = null, tint = palette.danger)
                            },
                            onClick = {
                                menuExpanded = false
                                onDelete()
                            },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun EmptyDeviceStateCard(
    uiState: MobileAppUiState,
    isTablet: Boolean,
    onAddDevice: () -> Unit,
    onSwitchToNetworkTab: () -> Unit,
) {
    val palette = LocalMobilePalette.current
    RDCard(padding = if (isTablet) 24.dp else 18.dp) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 22.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(
                imageVector = Icons.Rounded.DesktopWindows,
                contentDescription = null,
                tint = palette.accent,
                modifier = Modifier.size(44.dp),
            )
            Text(
                text = if (uiState.unifiedDevices.isEmpty()) "暂无远程设备" else "未找到匹配的设备",
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold,
                color = palette.ink,
            )
            Text(
                text = if (uiState.unifiedDevices.isEmpty()) {
                    "您可以手动添加局域网主机，或前往「网络与账号」登录云同步账号以自动发现所有在线设备并支持零 PIN 静默配对。"
                } else {
                    "未找到包含「${uiState.deviceSearchText}」的设备。"
                },
                fontSize = 13.sp,
                color = palette.muted,
                textAlign = TextAlign.Center,
            )
            if (uiState.unifiedDevices.isEmpty()) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.padding(top = 4.dp),
                ) {
                    RDPrimaryButton(onClick = onAddDevice) {
                        Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(4.dp))
                        Text("添加局域网主机", fontWeight = FontWeight.SemiBold)
                    }
                    if (!uiState.isLoggedIn) {
                        RDQuietButton(onClick = onSwitchToNetworkTab) {
                            Text("登录云同步", fontWeight = FontWeight.Medium)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ManualHostEditorDialog(
    editingDevice: DeviceProfile?,
    onDismiss: () -> Unit,
    onSave: (String, String, String) -> String?,
) {
    val palette = LocalMobilePalette.current
    var name by remember(editingDevice) { mutableStateOf(editingDevice?.name.orEmpty()) }
    var hostAddress by remember(editingDevice) { mutableStateOf(editingDevice?.hostAddress.orEmpty()) }
    var streamAppName by remember(editingDevice) {
        mutableStateOf(editingDevice?.streamAppName ?: DeviceProfile.DEFAULT_STREAM_APP_NAME)
    }
    var errorMessage by remember { mutableStateOf<String?>(null) }

    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = palette.card,
        titleContentColor = palette.ink,
        title = {
            Text(
                text = if (editingDevice == null) "添加主机" else "编辑主机",
                fontWeight = FontWeight.Bold,
            )
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("电脑名称", fontSize = 12.sp, color = palette.muted)
                    RDTextField(
                        value = name,
                        onValueChange = { name = it },
                        placeholder = "例如：家里的台式机",
                    )
                }
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("主机 IP 或域名", fontSize = 12.sp, color = palette.muted)
                    RDTextField(
                        value = hostAddress,
                        onValueChange = { hostAddress = it },
                        placeholder = "例如：192.168.1.100 或 10.126.126.2",
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                    )
                }
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("串流应用名称（默认 Desktop）", fontSize = 12.sp, color = palette.muted)
                    RDTextField(
                        value = streamAppName,
                        onValueChange = { streamAppName = it },
                        placeholder = "Desktop",
                    )
                }
                if (errorMessage != null) {
                    Text(
                        text = errorMessage.orEmpty(),
                        fontSize = 12.5.sp,
                        color = palette.danger,
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    val err = onSave(name, hostAddress, streamAppName)
                    if (err != null) {
                        errorMessage = err
                    }
                },
            ) {
                Text("保存", color = palette.accent, fontWeight = FontWeight.SemiBold)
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
private fun SecurityPinDialog(
    device: UnifiedDeviceItem,
    hint: String,
    pinInput: String,
    isBusy: Boolean,
    onPinChange: (String) -> Unit,
    onDismiss: () -> Unit,
    onSubmit: () -> Unit,
) {
    val palette = LocalMobilePalette.current
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = palette.card,
        titleContentColor = palette.ink,
        title = { Text("安全密码验证", fontWeight = FontWeight.Bold) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    text = "目标设备「${device.displayName}」已启用独立安全密码",
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.ink,
                )
                Text(text = hint, fontSize = 12.5.sp, color = palette.muted)
                RDTextField(
                    value = pinInput,
                    onValueChange = onPinChange,
                    placeholder = "请输入独立安全密码",
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { if (pinInput.isNotEmpty() && !isBusy) onSubmit() }),
                )
            }
        },
        confirmButton = {
            TextButton(
                onClick = onSubmit,
                enabled = pinInput.isNotEmpty() && !isBusy,
            ) {
                Text("验证并连接", color = palette.accent, fontWeight = FontWeight.SemiBold)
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
private fun ManualPinPairingDialog(
    pin: String,
    deviceName: String,
    onDismiss: () -> Unit,
) {
    val palette = LocalMobilePalette.current
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = palette.card,
        titleContentColor = palette.ink,
        title = { Text("手动 PIN 配对", fontWeight = FontWeight.Bold) },
        text = {
            Column(
                modifier = Modifier.fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                CircularProgressIndicator(color = palette.accent)
                Text(
                    text = "请在目标主机输入配对 PIN 码",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.ink,
                )
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(14.dp))
                        .background(palette.accentSoft)
                        .padding(horizontal = 24.dp, vertical = 12.dp),
                ) {
                    Text(
                        text = pin,
                        fontSize = 36.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                        color = palette.accent,
                    )
                }
                Text(
                    text = "请在「$deviceName」的 RemoteDesk「本机被控」或 Sunshine WebUI 中输入上述 4 位数字。",
                    fontSize = 12.5.sp,
                    color = palette.muted,
                    textAlign = TextAlign.Center,
                )
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text("关闭", color = palette.accent)
            }
        },
    )
}

@Composable
private fun RenameDeviceDialog(
    item: UnifiedDeviceItem,
    input: String,
    onInputChange: (String) -> Unit,
    onDismiss: () -> Unit,
    confirmRenameAsync: suspend () -> String?,
) {
    val palette = LocalMobilePalette.current
    val scope = rememberCoroutineScope()
    var errorMessage by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(item.uniqueKey) {
        errorMessage = null
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = palette.card,
        titleContentColor = palette.ink,
        title = { Text("重命名设备", fontWeight = FontWeight.Bold) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    text = "为「${item.displayName}」设置新的显示名称（1~40 字符）",
                    fontSize = 13.sp,
                    color = palette.muted,
                )
                RDTextField(
                    value = input,
                    onValueChange = onInputChange,
                    placeholder = "输入新的设备名称",
                )
                if (errorMessage != null) {
                    Text(text = errorMessage.orEmpty(), fontSize = 12.sp, color = palette.danger)
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    scope.launch {
                        val err = confirmRenameAsync()
                        if (err != null) errorMessage = err
                    }
                },
            ) {
                Text("保存", color = palette.accent, fontWeight = FontWeight.SemiBold)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("取消", color = palette.muted)
            }
        },
    )
}
