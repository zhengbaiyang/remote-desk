package com.remotedesk.android.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.remotedesk.android.models.AgentIpcConstants
import com.remotedesk.android.models.StreamOptions
import com.remotedesk.android.models.StreamQualityPreset
import com.remotedesk.android.models.VideoCodecPreference
import com.remotedesk.android.ui.theme.AppThemeMode
import com.remotedesk.android.ui.theme.LocalMobilePalette
import com.remotedesk.android.ui.theme.RDBadgeTone
import com.remotedesk.android.ui.theme.RDCard
import com.remotedesk.android.ui.theme.RDQuietButton
import com.remotedesk.android.ui.theme.RDStatusBadge
import com.remotedesk.android.ui.theme.RDSubtleCard
import com.remotedesk.android.ui.theme.RDTextField
import com.remotedesk.android.ui.viewmodel.AndroidTouchMode
import com.remotedesk.android.ui.viewmodel.MobileAppUiState
import com.remotedesk.android.ui.viewmodel.MobileAppViewModel
import kotlin.math.roundToInt

private val RESOLUTION_CHOICES = listOf(
    Triple("1280 × 720", 1280, 720),
    Triple("1920 × 1080", 1920, 1080),
    Triple("2560 × 1440", 2560, 1440),
    Triple("2560 × 1600", 2560, 1600),
    Triple("3840 × 2160", 3840, 2160),
)

private val FPS_CHOICES = listOf(30, 60, 90, 120)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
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
                        text = "设置",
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
            AppearanceCard(uiState = uiState, viewModel = viewModel, isTablet = isTablet)
            DefaultStreamQualityCard(uiState = uiState, viewModel = viewModel, isTablet = isTablet)
            TouchAndSessionCard(uiState = uiState, viewModel = viewModel, isTablet = isTablet)
            DeviceIdentityCard(uiState = uiState, viewModel = viewModel, isTablet = isTablet)
            AboutCard(uiState = uiState, isTablet = isTablet)
            Spacer(Modifier.height(8.dp))
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AppearanceCard(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
) {
    val palette = LocalMobilePalette.current
    val sectionSize = if (isTablet) 16.5.sp else 15.5.sp

    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(
                text = "外观主题",
                fontSize = sectionSize,
                fontWeight = FontWeight.Bold,
                color = palette.ink,
            )
            Text(
                text = "RemoteDesk 2.1 柔和浅色默认 / Graphite 深色模式",
                fontSize = 12.sp,
                color = palette.muted,
            )
            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                val modes = AppThemeMode.entries
                modes.forEachIndexed { idx, mode ->
                    SegmentedButton(
                        selected = uiState.themeMode == mode,
                        onClick = { viewModel.setThemeMode(mode) },
                        shape = SegmentedButtonDefaults.itemShape(index = idx, count = modes.size),
                        colors = SegmentedButtonDefaults.colors(
                            activeContainerColor = palette.accentSoft,
                            activeContentColor = palette.accent,
                            inactiveContainerColor = palette.quiet,
                            inactiveContentColor = palette.muted,
                        ),
                    ) {
                        Text(mode.displayName, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}

@Composable
private fun DefaultStreamQualityCard(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
) {
    val palette = LocalMobilePalette.current
    val sectionSize = if (isTablet) 16.5.sp else 15.5.sp
    val opts = uiState.activeStreamOptions

    val is1080p60 = opts.preset == StreamQualityPreset.Custom &&
        opts.width == 1920 &&
        opts.height == 1080 &&
        opts.fps == 60 &&
        opts.bitrateMbps == 22

    var resMenuOpen by remember { mutableStateOf(false) }
    var fpsMenuOpen by remember { mutableStateOf(false) }
    var codecMenuOpen by remember { mutableStateOf(false) }

    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(
                    text = "默认串流画质与编码",
                    fontSize = sectionSize,
                    fontWeight = FontWeight.Bold,
                    color = palette.ink,
                )
                Text(
                    text = uiState.codecCapabilityHint,
                    fontSize = 12.sp,
                    color = palette.muted,
                )
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                PresetChip("1080p60", isSelected = is1080p60) { viewModel.applyPreset1080p60() }
                PresetChip("1080p120", isSelected = opts.preset == StreamQualityPreset.Ultra120) {
                    viewModel.applyStreamPreset(StreamQualityPreset.Ultra120)
                }
                PresetChip("2K60", isSelected = opts.preset == StreamQualityPreset.High2K) {
                    viewModel.applyStreamPreset(StreamQualityPreset.High2K)
                }
                PresetChip("省流", isSelected = opts.preset == StreamQualityPreset.Saver) {
                    viewModel.applyStreamPreset(StreamQualityPreset.Saver)
                }
                PresetChip("自定义", isSelected = opts.preset == StreamQualityPreset.Custom && !is1080p60) {
                    viewModel.applyStreamPreset(StreamQualityPreset.Custom)
                }
            }

            RDSubtleCard(padding = 12.dp) {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Box {
                        PickerRow(
                            label = "分辨率",
                            valueText = "${opts.width} × ${opts.height}",
                            onClick = { resMenuOpen = true },
                        )
                        DropdownMenu(
                            expanded = resMenuOpen,
                            onDismissRequest = { resMenuOpen = false },
                            modifier = Modifier.background(palette.card),
                        ) {
                            for ((label, w, h) in RESOLUTION_CHOICES) {
                                DropdownMenuItem(
                                    text = { Text(label, color = palette.ink) },
                                    onClick = {
                                        resMenuOpen = false
                                        viewModel.updateDefaultStreamOptions(
                                            opts.copy(preset = StreamQualityPreset.Custom, width = w, height = h),
                                        )
                                    },
                                )
                            }
                        }
                    }

                    HorizontalDivider(color = palette.line)

                    Box {
                        PickerRow(
                            label = "目标帧率",
                            valueText = "${opts.fps} FPS",
                            onClick = { fpsMenuOpen = true },
                        )
                        DropdownMenu(
                            expanded = fpsMenuOpen,
                            onDismissRequest = { fpsMenuOpen = false },
                            modifier = Modifier.background(palette.card),
                        ) {
                            for (fps in FPS_CHOICES) {
                                DropdownMenuItem(
                                    text = { Text("$fps FPS", color = palette.ink) },
                                    onClick = {
                                        fpsMenuOpen = false
                                        viewModel.updateDefaultStreamOptions(
                                            opts.copy(preset = StreamQualityPreset.Custom, fps = fps),
                                        )
                                    },
                                )
                            }
                        }
                    }

                    HorizontalDivider(color = palette.line)

                    Box {
                        PickerRow(
                            label = "视频编码",
                            valueText = codecLabel(opts.codec),
                            onClick = { codecMenuOpen = true },
                        )
                        DropdownMenu(
                            expanded = codecMenuOpen,
                            onDismissRequest = { codecMenuOpen = false },
                            modifier = Modifier.background(palette.card),
                        ) {
                            val codecChoices = listOf(
                                VideoCodecPreference.Auto to "自动协商",
                                VideoCodecPreference.H264 to "H.264",
                                VideoCodecPreference.H265 to "HEVC (H.265)",
                                VideoCodecPreference.Av1 to "AV1",
                            )
                            for ((codec, label) in codecChoices) {
                                DropdownMenuItem(
                                    text = { Text(label, color = palette.ink) },
                                    onClick = {
                                        codecMenuOpen = false
                                        viewModel.updateDefaultStreamOptions(
                                            opts.copy(preset = StreamQualityPreset.Custom, codec = codec),
                                        )
                                    },
                                )
                            }
                        }
                    }
                }
            }

            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("视频码率", fontSize = 13.sp, color = palette.ink)
                    Text(
                        text = "${opts.bitrateMbps} Mbps",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                        color = palette.accent,
                    )
                }
                Slider(
                    value = opts.bitrateMbps.toFloat(),
                    onValueChange = {
                        viewModel.updateDefaultStreamOptions(
                            opts.copy(preset = StreamQualityPreset.Custom, bitrateMbps = it.roundToInt()),
                        )
                    },
                    valueRange = StreamOptions.MIN_BITRATE_MBPS.toFloat()..StreamOptions.MAX_BITRATE_MBPS.toFloat(),
                    colors = SliderDefaults.colors(
                        thumbColor = palette.accent,
                        activeTrackColor = palette.accent,
                    ),
                )
            }

            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("画面锐化强度", fontSize = 13.sp, color = palette.ink)
                    Text(
                        text = "${opts.sharpeningPercent}%",
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                        fontFamily = FontFamily.Monospace,
                        color = palette.accent,
                    )
                }
                Slider(
                    value = opts.sharpeningPercent.toFloat(),
                    onValueChange = {
                        viewModel.updateDefaultStreamOptions(opts.copy(sharpeningPercent = it.roundToInt()))
                    },
                    valueRange = 0f..100f,
                    colors = SliderDefaults.colors(
                        thumbColor = palette.accent,
                        activeTrackColor = palette.accent,
                    ),
                )
            }

            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                ToggleSettingRow("硬件解码 (MediaCodec)", opts.hardwareDecoding) {
                    viewModel.updateDefaultStreamOptions(opts.copy(hardwareDecoding = it))
                }
                ToggleSettingRow("Full Range (0-255)", opts.fullColorRange) {
                    viewModel.updateDefaultStreamOptions(opts.copy(fullColorRange = it))
                }
                ToggleSettingRow("10-bit HDR 色彩", opts.enable10Bit) {
                    viewModel.updateDefaultStreamOptions(opts.copy(enable10Bit = it))
                }
                ToggleSettingRow("YUV 4:4:4 高清色度", opts.enableYuv444) {
                    viewModel.updateDefaultStreamOptions(opts.copy(enableYuv444 = it))
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TouchAndSessionCard(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
) {
    val palette = LocalMobilePalette.current
    val sectionSize = if (isTablet) 16.5.sp else 15.5.sp

    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(
                text = "触控与会话默认设置",
                fontSize = sectionSize,
                fontWeight = FontWeight.Bold,
                color = palette.ink,
            )

            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("默认触控交互模式", fontSize = 13.sp, color = palette.muted)
                SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                    val modes = AndroidTouchMode.entries
                    modes.forEachIndexed { idx, mode ->
                        SegmentedButton(
                            selected = uiState.defaultTouchMode == mode,
                            onClick = { viewModel.setDefaultTouchMode(mode) },
                            shape = SegmentedButtonDefaults.itemShape(index = idx, count = modes.size),
                            colors = SegmentedButtonDefaults.colors(
                                activeContainerColor = palette.accentSoft,
                                activeContentColor = palette.accent,
                                inactiveContainerColor = palette.quiet,
                                inactiveContentColor = palette.muted,
                            ),
                        ) {
                            Text(mode.displayName, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }

            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text("触控板指针灵敏度", fontSize = 13.sp, color = palette.ink)
                    Text(
                        text = String.format("%.2fx", uiState.trackpadSensitivity),
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        fontFamily = FontFamily.Monospace,
                        color = palette.accent,
                    )
                }
                Slider(
                    value = uiState.trackpadSensitivity,
                    onValueChange = { viewModel.setTrackpadSensitivity(it) },
                    valueRange = 0.5f..2.5f,
                    colors = SliderDefaults.colors(
                        thumbColor = palette.accent,
                        activeTrackColor = palette.accent,
                    ),
                )
            }

            HorizontalDivider(color = palette.line)

            ToggleSettingRow("进入远控默认横屏显示", uiState.preferLandscapeSession) {
                viewModel.setPreferLandscapeSession(it)
            }
            ToggleSettingRow("默认显示性能 HUD 仪表盘", uiState.hudVisibleByDefault) {
                viewModel.setHudVisibleByDefault(it)
            }
            ToggleSettingRow("自动匹配远程桌面分辨率", uiState.settings.autoMatchResolution) {
                viewModel.updateSessionPreferences(it, uiState.settings.autoSyncClipboard)
            }
            ToggleSettingRow("开启双向剪贴板同步", uiState.settings.autoSyncClipboard) {
                viewModel.updateSessionPreferences(uiState.settings.autoMatchResolution, it)
            }
        }
    }
}

@Composable
private fun DeviceIdentityCard(
    uiState: MobileAppUiState,
    viewModel: MobileAppViewModel,
    isTablet: Boolean,
) {
    val palette = LocalMobilePalette.current
    val sectionSize = if (isTablet) 16.5.sp else 15.5.sp

    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(
                text = "本机主控端标识",
                fontSize = sectionSize,
                fontWeight = FontWeight.Bold,
                color = palette.ink,
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                RDTextField(
                    value = uiState.localHostRenameInput,
                    onValueChange = { viewModel.setLocalHostRenameInput(it) },
                    placeholder = "设备显示名称",
                    modifier = Modifier.weight(1f),
                )
                RDQuietButton(
                    onClick = { viewModel.saveLocalDeviceName() },
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 12.dp),
                ) {
                    Text("保存名称", fontSize = 13.5.sp)
                }
            }
            Text(
                text = "设备密钥：${uiState.localDeviceKey}",
                fontSize = 11.sp,
                fontFamily = FontFamily.Monospace,
                color = palette.muted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun AboutCard(
    uiState: MobileAppUiState,
    isTablet: Boolean,
) {
    val palette = LocalMobilePalette.current
    val sectionSize = if (isTablet) 16.5.sp else 15.5.sp

    RDCard(padding = if (isTablet) 18.dp else 14.dp) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "关于 RemoteDesk Android",
                    fontSize = sectionSize,
                    fontWeight = FontWeight.Bold,
                    color = palette.ink,
                )
                RDStatusBadge("v${AgentIpcConstants.AGENT_VERSION}", tone = RDBadgeTone.ACCENT)
            }

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                RDStatusBadge(
                    text = if (uiState.streamCoreAvailable) "StreamCore 就绪" else "StreamCore 待链接",
                    tone = if (uiState.streamCoreAvailable) RDBadgeTone.READY else RDBadgeTone.WARNING,
                )
                RDStatusBadge(
                    text = if (uiState.easyTierAvailable) "EasyTier no-tun 就绪" else "EasyTier 待链接",
                    tone = if (uiState.easyTierAvailable) RDBadgeTone.READY else RDBadgeTone.WARNING,
                )
            }

            Text(
                text = "手势指南：单指轻触左键点击；双指轻触或单指长按右键菜单；双击后按住拖动框选/拖拽；双指滑动滚轮；双指捏合缩放画面。",
                fontSize = 12.sp,
                color = palette.muted,
            )
        }
    }
}

@Composable
private fun PresetChip(
    title: String,
    isSelected: Boolean,
    onClick: () -> Unit,
) {
    RDQuietButton(
        onClick = onClick,
        isSelected = isSelected,
        contentPadding = PaddingValues(horizontal = 13.dp, vertical = 7.dp),
    ) {
        Text(title, fontSize = 13.sp, fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium)
    }
}

@Composable
private fun PickerRow(
    label: String,
    valueText: String,
    onClick: () -> Unit,
) {
    val palette = LocalMobilePalette.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = palette.ink)
        Text(valueText, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold, color = palette.accent)
    }
}

@Composable
private fun ToggleSettingRow(
    title: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
) {
    val palette = LocalMobilePalette.current
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
    ) {
        Text(title, fontSize = 13.5.sp, color = palette.ink, modifier = Modifier.weight(1f))
        Switch(
            checked = checked,
            onCheckedChange = onCheckedChange,
            colors = SwitchDefaults.colors(checkedTrackColor = palette.accent),
        )
    }
}

private fun codecLabel(codec: VideoCodecPreference): String = when (codec) {
    VideoCodecPreference.Auto -> "自动协商"
    VideoCodecPreference.H264 -> "H.264"
    VideoCodecPreference.H265 -> "HEVC (H.265)"
    VideoCodecPreference.Av1 -> "AV1"
}
