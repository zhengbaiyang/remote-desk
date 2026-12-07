using System.Globalization;
using System.Net.Http;
using System.Security.Cryptography;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Media;
using Avalonia.Threading;
using RemoteDesk.Linux.Streaming;

namespace RemoteDesk.Linux.Views;

internal sealed record DeviceListItem(
    DeviceProfile? LocalProfile,
    string Name,
    string? HostAddress,
    StreamOptions Stream,
    string StreamAppName,
    string TargetSubtitle,
    string ModeBadgeText,
    bool IsCloudSynced = false,
    bool IsOnline = true,
    SyncedDeviceInfo? SyncedDevice = null,
    bool IsBeingControlled = false,
    bool IsControllingOther = false,
    bool IsControlledByLocal = false,
    string? ControlledByName = null,
    string? ControllingTargetName = null,
    bool IsLocalDevice = false)
{
    public string UniqueKey => SyncedDevice is not null
        ? $"cloud:{SyncedDevice.Id}"
        : (LocalProfile is null && IsLocalDevice ? "local-self" : $"local:{Name}:{HostAddress}");

    public bool SupportsStream => !IsLocalDevice && !string.IsNullOrWhiteSpace(HostAddress);

    public bool IsBlockedByRemoteControl => (IsBeingControlled && !IsControlledByLocal) || IsControllingOther;

    public string OsBadgeText
    {
        get
        {
            var raw = SyncedDevice?.OsVersion;
            if (string.IsNullOrWhiteSpace(raw))
                return IsLocalDevice ? "Linux" : "";

            if (raw.Contains("Ubuntu", StringComparison.OrdinalIgnoreCase)) return "Ubuntu";
            if (raw.Contains("Linux", StringComparison.OrdinalIgnoreCase)) return "Linux";
            if (raw.Contains("Windows", StringComparison.OrdinalIgnoreCase)) return "Windows";
            if (raw.Contains("Darwin", StringComparison.OrdinalIgnoreCase) || raw.Contains("macOS", StringComparison.OrdinalIgnoreCase)) return "macOS";
            if (raw.Contains("iPadOS", StringComparison.OrdinalIgnoreCase)) return "iPadOS";
            if (DeviceIdentityHelper.IsMobileOsVersion(raw))
                return raw.Contains("Android", StringComparison.OrdinalIgnoreCase) ? "Android" : "iOS";
            var beforeParen = raw.Split('(', 2)[0].Trim();
            return beforeParen.Length > 12 ? beforeParen[..12].Trim() : beforeParen;
        }
    }

    public bool HasOsBadge => !string.IsNullOrWhiteSpace(OsBadgeText);

    public IBrush OnlineDotBrush => ResolveToneBrush(
        IsLocalDevice ? "Accent" : (IsBeingControlled || IsControllingOther ? "Warning" : (IsOnline ? "Ready" : "Muted")));

    public IBrush BadgeBackground => ResolveToneBrush(
        IsLocalDevice ? "AccentSoft" : (IsBeingControlled || IsControllingOther ? "WarningSoft" : (IsOnline ? "ReadySoft" : "SurfaceSubtle")));

    public IBrush BadgeForeground => ResolveToneBrush(
        IsLocalDevice ? "Accent" : (IsBeingControlled || IsControllingOther ? "Warning" : (IsOnline ? "Ready" : "Muted")));

    private static IBrush ResolveToneBrush(string key)
    {
        if (Application.Current?.TryFindResource(key, out var res) == true && res is IBrush brush)
            return brush;
        return Brushes.Gray;
    }

    public DeviceProfile ToProfile(string? hostOverride = null)
    {
        var effectiveHost = !string.IsNullOrWhiteSpace(hostOverride)
            ? hostOverride
            : HostAddress;
        if (string.IsNullOrWhiteSpace(effectiveHost))
            throw new ArgumentException("该设备缺少有效主机地址。");

        return LocalProfile is not null && string.Equals(LocalProfile.HostAddress, effectiveHost, StringComparison.OrdinalIgnoreCase)
            ? LocalProfile
            : DeviceProfile.Create(Name, effectiveHost, Stream, StreamAppName);
    }

    public static DeviceListItem FromLocalSelf(
        string displayName,
        string? primaryAddress,
        StreamOptions defaultStream) =>
        new(
            LocalProfile: null,
            Name: displayName,
            HostAddress: primaryAddress,
            Stream: defaultStream,
            StreamAppName: DeviceProfile.DefaultStreamAppName,
            TargetSubtitle: !string.IsNullOrWhiteSpace(primaryAddress) ? $"{primaryAddress} · 本机（当前电脑）" : "当前电脑（未组网）",
            ModeBadgeText: "本机",
            IsCloudSynced: false,
            IsOnline: true,
            SyncedDevice: null,
            IsLocalDevice: true);

    public static DeviceListItem FromProfile(
        DeviceProfile profile,
        bool isControlledByLocal = false,
        bool isLocalDevice = false) =>
        new(
            LocalProfile: profile,
            Name: profile.Name,
            HostAddress: profile.HostAddress,
            Stream: profile.Stream,
            StreamAppName: profile.StreamAppName,
            TargetSubtitle: isLocalDevice
                ? $"{profile.HostAddress} · 本机"
                : (isControlledByLocal ? $"{profile.HostAddress} · 被远控（本机）" : profile.HostAddress),
            ModeBadgeText: isLocalDevice ? "本机" : (isControlledByLocal ? "被远控" : "高刷"),
            IsCloudSynced: false,
            IsOnline: true,
            SyncedDevice: null,
            IsBeingControlled: isControlledByLocal,
            IsControllingOther: false,
            IsControlledByLocal: isControlledByLocal,
            ControlledByName: isControlledByLocal ? "本机" : null,
            IsLocalDevice: isLocalDevice);

    public static DeviceListItem FromSyncedDevice(
        SyncedDeviceInfo synced,
        StreamOptions defaultStream,
        string localDeviceKey = "",
        bool isControlledByLocal = false,
        string? displayNameOverride = null,
        bool isLocalDevice = false)
    {
        var displayName = !string.IsNullOrWhiteSpace(displayNameOverride)
            ? displayNameOverride.Trim()
            : synced.Name;
        var preferredHost = !string.IsNullOrWhiteSpace(synced.VirtualIpv4)
            ? synced.VirtualIpv4
            : synced.LanIpv4;

        if (isLocalDevice)
        {
            return new DeviceListItem(
                LocalProfile: null,
                Name: displayName,
                HostAddress: preferredHost,
                Stream: defaultStream,
                StreamAppName: DeviceProfile.DefaultStreamAppName,
                TargetSubtitle: $"{preferredHost ?? "待分配 IP"} · 本机（当前电脑）",
                ModeBadgeText: "本机",
                IsCloudSynced: true,
                IsOnline: true,
                SyncedDevice: synced,
                IsLocalDevice: true);
        }

        var status = RemoteControlLockPolicy.ParseStatus(synced.RemoteControlState);
        var isBeingControlled = isControlledByLocal || status == DeviceRemoteControlStatus.BeingControlled;
        var isControllingOther = !isBeingControlled && status == DeviceRemoteControlStatus.Controlling;
        var controlledByLocal = isControlledByLocal ||
            (isBeingControlled && string.Equals(synced.ControlledByDeviceKey, localDeviceKey, StringComparison.OrdinalIgnoreCase));

        string statusText;
        string badge;
        if (isBeingControlled)
        {
            badge = "被远控";
            statusText = controlledByLocal
                ? "被远控（本机）"
                : (!string.IsNullOrWhiteSpace(synced.ControlledByDeviceName)
                    ? $"被 {synced.ControlledByDeviceName} 远控"
                    : "被远控");
        }
        else if (isControllingOther)
        {
            badge = "远控中";
            statusText = !string.IsNullOrWhiteSpace(synced.ControllingTargetDeviceName)
                ? $"远控中 ({synced.ControllingTargetDeviceName})"
                : "远控中";
        }
        else
        {
            statusText = synced.IsOnline ? "在线" : "离线";
            badge = string.IsNullOrWhiteSpace(synced.GpuEncoder) ? "云同步" : $"云 · {synced.GpuEncoder}";
        }

        var pinTag = synced.SecurityPinRequired ? " · 需密码" : "";
        return new DeviceListItem(
            LocalProfile: null,
            Name: displayName,
            HostAddress: preferredHost,
            Stream: defaultStream,
            StreamAppName: DeviceProfile.DefaultStreamAppName,
            TargetSubtitle: $"{preferredHost ?? "待分配 IP"} · {statusText}{pinTag}",
            ModeBadgeText: badge,
            IsCloudSynced: true,
            IsOnline: synced.IsOnline,
            SyncedDevice: synced,
            IsBeingControlled: isBeingControlled,
            IsControllingOther: isControllingOther,
            IsControlledByLocal: controlledByLocal,
            ControlledByName: controlledByLocal ? "本机" : synced.ControlledByDeviceName,
            ControllingTargetName: synced.ControllingTargetDeviceName,
            IsLocalDevice: false);
    }
}

public partial class MainWindow
{
    private readonly Dictionary<string, RemoteSessionWindow> activeStreamWindows = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> activeStreamDeviceKeys = new(StringComparer.OrdinalIgnoreCase);
    private readonly SemaphoreSlim controllingStateIpcLock = new(1, 1);
    private int activeStreamCount;

    private DeviceProfile? editingDevice;
    private DeviceListItem? pendingRemovalItem;
    private bool isDeletingDevice;
    private DeviceListItem? pendingSecurityPinItem;

    private DeviceListItem? SelectedListItem => DeviceList.SelectedItem as DeviceListItem;

    private void RefreshDevices(int index, string? selectUniqueKey = null, bool preserveTransientUi = false)
    {
        var items = new List<DeviceListItem>();
        var localKey = EnsureLocalDeviceKeyPersisted();
        var localName = GetEffectiveLocalDeviceName();
        var netInfo = HostServiceManager.GetLocalNetworkInfo();
        var localVirtualIp = currentEasyTierVirtualIpv4 ?? settings.Account?.AssignedVirtualIpv4;
        var defaultStream = settings.DefaultStream ?? StreamOptions.FromPreset(StreamPresetKind.High2K);
        var cloudHosts = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var hasSelfItem = false;

        foreach (var synced in syncedDevices)
        {
            var isSelf = string.Equals(synced.DeviceKey, localKey, StringComparison.OrdinalIgnoreCase);
            if (!isSelf && !DeviceIdentityHelper.IsControllableDevice(synced))
                continue;
            var preferredHost = !string.IsNullOrWhiteSpace(synced.VirtualIpv4) ? synced.VirtualIpv4 : synced.LanIpv4;
            var isLocalControlling = !isSelf &&
                (IsHostControlledByLocal(preferredHost, synced.DeviceKey) ||
                 (!string.IsNullOrWhiteSpace(synced.LanIpv4) && IsHostControlledByLocal(synced.LanIpv4, synced.DeviceKey)));

            var displayName = DeviceIdentityHelper.ResolveSyncedDeviceDisplayName(
                synced, settings.DeviceAliases, localKey, settings.LocalDeviceName);

            var cloudItem = DeviceListItem.FromSyncedDevice(
                synced, defaultStream, localKey, isLocalControlling, displayNameOverride: displayName, isLocalDevice: isSelf);

            if (isSelf)
            {
                items.Insert(0, cloudItem);
                hasSelfItem = true;
            }
            else
            {
                items.Add(cloudItem);
            }

            if (!string.IsNullOrWhiteSpace(synced.VirtualIpv4))
                cloudHosts.Add(synced.VirtualIpv4);
        }

        foreach (var local in settings.Devices)
        {
            if (!string.IsNullOrWhiteSpace(local.HostAddress) &&
                cloudHosts.Contains(local.HostAddress) &&
                string.Equals(local.StreamAppName, DeviceProfile.DefaultStreamAppName, StringComparison.OrdinalIgnoreCase))
            {
                continue;
            }

            var isSelfHost = DeviceIdentityHelper.IsLocalHostAddress(
                local.HostAddress, localVirtualIp, netInfo.IPv4Addresses, netInfo.IPv6Addresses, netInfo.HostName);
            hasSelfItem |= isSelfHost;
            items.Add(DeviceListItem.FromProfile(local, IsHostControlledByLocal(local.HostAddress, null), isSelfHost));
        }

        if (!hasSelfItem && items.Count > 0)
        {
            items.Insert(0, DeviceListItem.FromLocalSelf(
                localName,
                localVirtualIp ?? netInfo.IPv4Addresses.FirstOrDefault(),
                defaultStream));
        }

        var resolvedIndex = -1;
        if (!string.IsNullOrEmpty(selectUniqueKey))
            resolvedIndex = items.FindIndex(i => string.Equals(i.UniqueKey, selectUniqueKey, StringComparison.Ordinal));
        if (resolvedIndex < 0 && items.Count > 0)
        {
            if (index == 0 && string.IsNullOrEmpty(selectUniqueKey))
            {
                var firstRemote = items.FindIndex(i => !i.IsLocalDevice);
                resolvedIndex = firstRemote >= 0 ? firstRemote : 0;
            }
            else
            {
                resolvedIndex = Math.Clamp(index, 0, items.Count - 1);
            }
        }

        var keepEditorOrRemoval = preserveTransientUi && (EditorView.IsVisible || RemovalView.IsVisible);
        var keepInlineRename = preserveTransientUi && InlineRenamePanel.IsVisible;
        var keepSecurityPin = preserveTransientUi &&
            SecurityPinPromptCard.IsVisible &&
            pendingSecurityPinItem is { } savedPinItem &&
            resolvedIndex >= 0 &&
            string.Equals(items[resolvedIndex].UniqueKey, savedPinItem.UniqueKey, StringComparison.Ordinal);

        isRefreshingDevices = true;
        try
        {
            DeviceList.ItemsSource = items;
            DeviceList.SelectedIndex = resolvedIndex;
            DeviceCount.Text = $"{items.Count} 台";
            DeviceListEmpty.IsVisible = items.Count == 0;
        }
        finally
        {
            isRefreshingDevices = false;
        }

        RefreshLocalIdentityBadges();
        RefreshEasyTierPeerViews();

        if (keepEditorOrRemoval)
            return;

        var preservedPinItem = keepSecurityPin ? pendingSecurityPinItem : null;
        ShowDevice(keepInlineRename);
        if (preservedPinItem is not null)
        {
            pendingSecurityPinItem = preservedPinItem;
            SecurityPinPromptCard.IsVisible = true;
        }
    }

    private void DeviceSelectionChanged(object? sender, SelectionChangedEventArgs e)
    {
        if (isRefreshingDevices)
            return;

        if (SelectedListItem is not null && currentPage != AppPage.Remote)
            NavigateTo(AppPage.Remote);
        ShowDevice();
        ShowStatus("");
    }

    private void ShowDevice(bool preserveInlineRename = false)
    {
        var item = SelectedListItem;
        editingDevice = null;
        pendingSecurityPinItem = null;
        SecurityPinPromptCard.IsVisible = false;
        ManualPairPinCard.IsVisible = false;

        if (!preserveInlineRename)
        {
            InlineRenamePanel.IsVisible = false;
            RenameDeviceFeedback.IsVisible = false;
        }

        DeviceList.IsEnabled = true;
        AddFromListButton.IsEnabled = true;

        EmptyView.IsVisible = item is null;
        DeviceView.IsVisible = item is not null;
        EditorView.IsVisible = false;
        RemovalView.IsVisible = false;

        if (item is null)
            return;

        DeviceNameText.Text = item.Name;
        DeviceOsBadge.IsVisible = item.HasOsBadge;
        DeviceOsBadgeText.Text = item.OsBadgeText;

        if (item.IsLocalDevice)
        {
            SetBadge(DeviceActiveModeBadge, DeviceActiveModeText, "本机（当前电脑）", "AccentSoft", "Accent");
            DeviceHostText.Text = item.HostAddress is not null ? $"本机地址 {item.HostAddress}" : "当前电脑（未组网）";
            DeviceSecondaryText.Text = settings.HostModeEnabled ? "允许被其他设备控制" : "未开启被控";
        }
        else if (item.IsBeingControlled)
        {
            SetBadge(DeviceActiveModeBadge, DeviceActiveModeText, item.IsControlledByLocal ? "被远控（本机连接中）" : "被远控", "WarningSoft", "Warning");
            DeviceHostText.Text = item.HostAddress is not null ? $"地址 {item.HostAddress}" : "待分配地址";
            DeviceSecondaryText.Text = item.IsControlledByLocal
                ? "当前正由本机远控"
                : (!string.IsNullOrWhiteSpace(item.ControlledByName) ? $"控制端：{item.ControlledByName}" : "正被其他设备远控");
        }
        else if (item.IsControllingOther)
        {
            SetBadge(DeviceActiveModeBadge, DeviceActiveModeText, "远控中 · 不可被控", "WarningSoft", "Warning");
            DeviceHostText.Text = item.HostAddress is not null ? $"地址 {item.HostAddress}" : "待分配地址";
            DeviceSecondaryText.Text = !string.IsNullOrWhiteSpace(item.ControllingTargetName)
                ? $"正在远控 {item.ControllingTargetName}"
                : "正在远控其他设备";
        }
        else if (item is { IsCloudSynced: true, SyncedDevice: { } synced })
        {
            SetBadge(DeviceActiveModeBadge, DeviceActiveModeText,
                synced.IsOnline ? "云同步 · 在线" : "云同步 · 离线",
                synced.IsOnline ? "ReadySoft" : "SurfaceSubtle",
                synced.IsOnline ? "Ready" : "Muted");
            DeviceHostText.Text = !string.IsNullOrWhiteSpace(synced.VirtualIpv4) ? $"虚拟内网 {synced.VirtualIpv4}" : "待分配虚拟 IP";
            DeviceSecondaryText.Text = !string.IsNullOrWhiteSpace(synced.LanIpv4)
                ? $"局域网 {synced.LanIpv4}"
                : (synced.GpuEncoder is not null ? $"编码 {synced.GpuEncoder}" : "自动选路");
        }
        else
        {
            SetBadge(DeviceActiveModeBadge, DeviceActiveModeText, "手动主机", "ReadySoft", "Ready");
            DeviceHostText.Text = item.HostAddress ?? "未配置地址";
            DeviceSecondaryText.Text = $"应用：{item.StreamAppName}";
        }

        ConnectButton.IsEnabled = !item.IsLocalDevice && !item.IsBlockedByRemoteControl && item.SupportsStream;
        PairButton.IsEnabled = !item.IsLocalDevice && !item.IsBlockedByRemoteControl && item.SupportsStream;
        EditDeviceButton.IsVisible = !item.IsCloudSynced && !item.IsLocalDevice;
        DeleteDeviceButton.IsVisible = !item.IsLocalDevice;
        StreamOptionsCard.IsVisible = !item.IsLocalDevice;

        SyncStreamControls(item.Stream);
        UpdateCodecCapabilityHint();
        UpdateDeviceActionEngineReadiness(item);
    }

    private void UpdateDeviceActionEngineReadiness(DeviceListItem? item)
    {
        var ready = LinuxNativeStreamBridge.IsAvailable();
        ActionEngineDot.Fill = ResolveBrush(ready ? "Ready" : "Warning");
        if (!ready)
        {
            ActionEngineHint.Text = "未检测到 libRemoteDesk.StreamCore.so（请构建或安装 StreamCore）";
        }
        else if (item is { IsCloudSynced: true })
        {
            ActionEngineHint.Text = "同账号设备免配对一键直连 · 自动选路与锁屏协同";
        }
        else
        {
            ActionEngineHint.Text = "内置原生高刷串流核心已就绪（FFmpeg VAAPI/CUDA）";
        }
    }

    private void UpdateCodecCapabilityHint()
    {
        var mask = LinuxNativeStreamBridge.QuerySupportedCodecs();
        CodecCapabilityHint.Text = StreamViewportMapper.FormatCapabilitySummary(mask);
    }

    private void SyncStreamControls(StreamOptions options)
    {
        isSyncingStreamUi = true;
        try
        {
            PresetUltra120Btn.Tag = options.Preset == StreamPresetKind.Ultra120 ? "Selected" : null;
            PresetHigh2KBtn.Tag = options.Preset == StreamPresetKind.High2K ? "Selected" : null;
            PresetSaverBtn.Tag = options.Preset == StreamPresetKind.Saver ? "Selected" : null;
            PresetCustomBtn.Tag = options.Preset == StreamPresetKind.Custom ? "Selected" : null;

            SelectComboByTag(ResolutionCombo, $"{options.Width}x{options.Height}");
            SelectComboByTag(FpsCombo, options.Fps.ToString(CultureInfo.InvariantCulture));
            SelectComboByTag(CodecCombo, options.Codec.ToString());

            BitrateSlider.Value = Math.Clamp(options.BitrateMbps, StreamOptions.MinBitrateMbps, StreamOptions.MaxBitrateMbps);
            BitrateValueText.Text = $"{(int)Math.Round(BitrateSlider.Value)} Mbps";

            SharpeningSlider.Value = Math.Clamp(options.SharpeningPercent, StreamOptions.MinSharpeningPercent, StreamOptions.MaxSharpeningPercent);
            SharpeningValueText.Text = $"{(int)Math.Round(SharpeningSlider.Value)}%";

            HardwareDecodeToggle.IsChecked = options.HardwareDecoding;
            FullColorRangeToggle.IsChecked = options.FullColorRange;
            Enable10BitToggle.IsChecked = options.Enable10Bit;
            EnableYuv444Toggle.IsChecked = options.EnableYuv444;
        }
        finally
        {
            isSyncingStreamUi = false;
        }
    }

    private static void SelectComboByTag(ComboBox comboBox, string tag)
    {
        foreach (var item in comboBox.Items)
        {
            if (item is ComboBoxItem cbi && string.Equals(cbi.Tag as string, tag, StringComparison.OrdinalIgnoreCase))
            {
                comboBox.SelectedItem = cbi;
                return;
            }
        }
    }

    private void SelectPresetUltra120Clicked(object? sender, RoutedEventArgs e) => ApplyStreamPreset(StreamPresetKind.Ultra120);
    private void SelectPresetHigh2KClicked(object? sender, RoutedEventArgs e) => ApplyStreamPreset(StreamPresetKind.High2K);
    private void SelectPresetSaverClicked(object? sender, RoutedEventArgs e) => ApplyStreamPreset(StreamPresetKind.Saver);

    private void SelectPresetCustomClicked(object? sender, RoutedEventArgs e)
    {
        if (SelectedListItem is not { } item)
            return;
        PersistUpdatedSelectedItemStream(item, item.Stream with { Preset = StreamPresetKind.Custom });
    }

    private void ApplyStreamPreset(StreamPresetKind preset)
    {
        if (SelectedListItem is not { } item)
            return;

        var options = StreamOptions.FromPreset(preset) with
        {
            FullColorRange = item.Stream.FullColorRange,
            Enable10Bit = item.Stream.Enable10Bit,
            EnableYuv444 = item.Stream.EnableYuv444,
            SharpeningPercent = item.Stream.SharpeningPercent,
        };
        PersistUpdatedSelectedItemStream(item, options);
    }

    private void StreamParamChanged(object? sender, SelectionChangedEventArgs e)
    {
        if (!isSyncingStreamUi && SelectedListItem is not null)
            CommitCustomStreamFromControls();
    }

    private void BitrateSliderValueChanged(object? sender, RangeBaseValueChangedEventArgs e)
    {
        if (BitrateValueText is null)
            return;
        BitrateValueText.Text = $"{(int)Math.Round(e.NewValue)} Mbps";
        if (!isSyncingStreamUi && SelectedListItem is not null)
            CommitCustomStreamFromControls();
    }

    private void SharpeningSliderValueChanged(object? sender, RangeBaseValueChangedEventArgs e)
    {
        if (SharpeningValueText is null)
            return;
        SharpeningValueText.Text = $"{(int)Math.Round(e.NewValue)}%";
        if (!isSyncingStreamUi && SelectedListItem is not null)
            CommitCustomStreamFromControls();
    }

    private void StreamToggleChanged(object? sender, RoutedEventArgs e)
    {
        if (!isSyncingStreamUi && SelectedListItem is not null)
            CommitCustomStreamFromControls();
    }

    private void CommitCustomStreamFromControls()
    {
        if (SelectedListItem is not { } item)
            return;

        var (w, h) = ParseSelectedResolution(item.Stream.Width, item.Stream.Height);
        var fps = ParseSelectedFps(item.Stream.Fps);
        var codec = ParseSelectedCodec(item.Stream.Codec);
        var bitrate = Math.Clamp((int)Math.Round(BitrateSlider.Value), StreamOptions.MinBitrateMbps, StreamOptions.MaxBitrateMbps);
        var sharpening = Math.Clamp((int)Math.Round(SharpeningSlider.Value), StreamOptions.MinSharpeningPercent, StreamOptions.MaxSharpeningPercent);

        var custom = StreamOptions.Create(
            StreamPresetKind.Custom,
            w,
            h,
            fps,
            bitrate,
            codec,
            HardwareDecodeToggle.IsChecked ?? true,
            FullColorRangeToggle.IsChecked ?? true,
            Enable10BitToggle.IsChecked ?? false,
            EnableYuv444Toggle.IsChecked ?? false,
            sharpening);

        PersistUpdatedSelectedItemStream(item, custom);
    }

    private (int Width, int Height) ParseSelectedResolution(int fallbackW, int fallbackH)
    {
        var tag = (ResolutionCombo.SelectedItem as ComboBoxItem)?.Tag as string;
        if (tag is not null)
        {
            var parts = tag.Split('x');
            if (parts.Length == 2 &&
                int.TryParse(parts[0], NumberStyles.Integer, CultureInfo.InvariantCulture, out var w) &&
                int.TryParse(parts[1], NumberStyles.Integer, CultureInfo.InvariantCulture, out var h))
            {
                return (w, h);
            }
        }
        return (fallbackW, fallbackH);
    }

    private int ParseSelectedFps(int fallback)
    {
        var tag = (FpsCombo.SelectedItem as ComboBoxItem)?.Tag as string;
        return int.TryParse(tag, NumberStyles.Integer, CultureInfo.InvariantCulture, out var fps) ? fps : fallback;
    }

    private VideoCodecPreference ParseSelectedCodec(VideoCodecPreference fallback)
    {
        var tag = (CodecCombo.SelectedItem as ComboBoxItem)?.Tag as string;
        return Enum.TryParse<VideoCodecPreference>(tag, out var codec) ? codec : fallback;
    }

    private void PersistUpdatedSelectedItemStream(DeviceListItem item, StreamOptions nextStream)
    {
        if (item.IsCloudSynced)
        {
            try
            {
                SaveSettings(settings with { DefaultStream = nextStream });
                RefreshDevices(DeviceList.SelectedIndex, item.UniqueKey);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                ShowStatus("无法保存设备参数，请检查用户目录写入权限。", warning: true);
            }
            return;
        }

        var localIdx = FindLocalDeviceIndex(item);
        if (localIdx < 0 || localIdx >= settings.Devices.Count)
            return;

        try
        {
            var devices = settings.Devices.ToList();
            var existing = devices[localIdx];
            devices[localIdx] = DeviceProfile.Create(existing.Name, existing.HostAddress, nextStream, existing.StreamAppName);
            SaveSettings(settings with { Devices = devices, DefaultStream = nextStream });
            RefreshDevices(DeviceList.SelectedIndex, item.UniqueKey);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowStatus("无法保存设备参数，请检查用户目录写入权限。", warning: true);
        }
    }

    private int FindLocalDeviceIndex(DeviceListItem? item)
    {
        if (item is null || item.IsCloudSynced || item.LocalProfile is null)
            return -1;

        for (var i = 0; i < settings.Devices.Count; i++)
        {
            if (ReferenceEquals(settings.Devices[i], item.LocalProfile))
                return i;
        }
        return -1;
    }

    private void AddDeviceClicked(object? sender, RoutedEventArgs e)
    {
        OpenAddDeviceForm("", "");
    }

    private void OpenAddDeviceFromPeer(string initialName, string initialHost)
    {
        NavigateTo(AppPage.Remote);
        OpenAddDeviceForm(initialName, initialHost);
    }

    private void OpenAddDeviceForm(string initialName, string initialHost)
    {
        editingDevice = null;
        EditorTitle.Text = "新增远程设备";
        NameInput.Text = initialName;
        HostAddressInput.Text = initialHost;
        StreamAppNameInput.Text = DeviceProfile.DefaultStreamAppName;
        EditorMessage.Text = "";

        EmptyView.IsVisible = false;
        DeviceView.IsVisible = false;
        RemovalView.IsVisible = false;
        EditorView.IsVisible = true;
        DeviceList.IsEnabled = false;
        AddFromListButton.IsEnabled = false;
        NameInput.Focus();
    }

    private void EditDeviceClicked(object? sender, RoutedEventArgs e)
    {
        if (SelectedListItem is not { IsCloudSynced: false, IsLocalDevice: false, LocalProfile: { } profile })
            return;

        editingDevice = profile;
        EditorTitle.Text = "编辑远程设备";
        NameInput.Text = profile.Name;
        HostAddressInput.Text = profile.HostAddress;
        StreamAppNameInput.Text = profile.StreamAppName;
        EditorMessage.Text = "";

        EmptyView.IsVisible = false;
        DeviceView.IsVisible = false;
        RemovalView.IsVisible = false;
        EditorView.IsVisible = true;
        DeviceList.IsEnabled = false;
        AddFromListButton.IsEnabled = false;
        NameInput.Focus();
    }

    private void CancelEditorClicked(object? sender, RoutedEventArgs e)
    {
        ShowDevice();
    }

    private void SaveDeviceClicked(object? sender, RoutedEventArgs e)
    {
        try
        {
            var streamOptions = editingDevice?.Stream ?? settings.DefaultStream ?? StreamOptions.FromPreset(StreamPresetKind.High2K);
            var appName = string.IsNullOrWhiteSpace(StreamAppNameInput.Text) ? null : StreamAppNameInput.Text;
            var device = DeviceProfile.Create(NameInput.Text ?? "", HostAddressInput.Text ?? "", streamOptions, appName);

            var localKey = EnsureLocalDeviceKeyPersisted();
            var netInfo = HostServiceManager.GetLocalNetworkInfo();
            var localVirtualIp = currentEasyTierVirtualIpv4 ?? settings.Account?.AssignedVirtualIpv4;
            if (editingDevice is null &&
                DeviceIdentityHelper.IsLocalHostAddress(device.HostAddress, localVirtualIp, netInfo.IPv4Addresses, netInfo.IPv6Addresses, netInfo.HostName))
            {
                ShowEditorMessage("该地址属于当前本机，无需添加为远程控制目标。", warning: true);
                HostAddressInput.Focus();
                return;
            }

            if (editingDevice is null &&
                string.Equals(device.StreamAppName, DeviceProfile.DefaultStreamAppName, StringComparison.OrdinalIgnoreCase))
            {
                var existingCloud = syncedDevices.FirstOrDefault(s =>
                    !string.Equals(s.DeviceKey, localKey, StringComparison.OrdinalIgnoreCase) &&
                    ((!string.IsNullOrWhiteSpace(s.VirtualIpv4) && string.Equals(s.VirtualIpv4, device.HostAddress, StringComparison.OrdinalIgnoreCase)) ||
                     (!string.IsNullOrWhiteSpace(s.LanIpv4) && string.Equals(s.LanIpv4, device.HostAddress, StringComparison.OrdinalIgnoreCase))));
                if (existingCloud is not null)
                {
                    var existingName = DeviceIdentityHelper.ResolveSyncedDeviceDisplayName(existingCloud, settings.DeviceAliases, localKey, settings.LocalDeviceName);
                    ShowEditorMessage($"该地址（{device.HostAddress}）已在账号云同步设备「{existingName}」中，无需重复新增。", warning: true);
                    return;
                }
            }

            var devices = settings.Devices.ToList();
            if (devices.Any(existing =>
                !ReferenceEquals(existing, editingDevice) &&
                string.Equals(existing.HostAddress, device.HostAddress, StringComparison.OrdinalIgnoreCase) &&
                string.Equals(existing.StreamAppName, device.StreamAppName, StringComparison.OrdinalIgnoreCase)))
            {
                ShowEditorMessage("相同主机地址与串流应用名的电脑已存在于列表中。", warning: true);
                return;
            }

            if (editingDevice is null)
            {
                devices.Add(device);
            }
            else
            {
                var localIndex = FindLocalDeviceIndex(SelectedListItem);
                if (localIndex < 0)
                    return;
                devices[localIndex] = device;
            }

            SaveSettings(settings with { Devices = devices });
            RefreshDevices(0, DeviceListItem.FromProfile(device).UniqueKey);
            ShowStatus(editingDevice is null ? $"已新增设备「{device.Name}」。" : $"已保存设备「{device.Name}」的修改。");
        }
        catch (ArgumentException error)
        {
            ShowEditorMessage(error.Message, warning: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowEditorMessage("无法保存设置，请检查本机用户目录的写入权限。", warning: true);
        }
    }

    private void DeleteDeviceClicked(object? sender, RoutedEventArgs e)
    {
        if (SelectedListItem is not { IsLocalDevice: false } item)
            return;

        pendingRemovalItem = item;
        RemovalPromptText.Text = item.IsCloudSynced
            ? $"确定要从云端同步账号中永久移除「{item.Name}」吗？"
            : $"确定要从设备列表中移除「{item.Name} ({item.HostAddress})」吗？";
        DeviceView.IsVisible = false;
        EditorView.IsVisible = false;
        RemovalView.IsVisible = true;
    }

    private void KeepDeviceClicked(object? sender, RoutedEventArgs e)
    {
        pendingRemovalItem = null;
        ShowDevice();
    }

    private async void ConfirmDeleteClicked(object? sender, RoutedEventArgs e)
    {
        if (isDeletingDevice)
            return;

        var targetItem = pendingRemovalItem ?? SelectedListItem;
        if (targetItem is { IsCloudSynced: true, SyncedDevice: { } synced })
        {
            if (!IsAccountLoggedIn() ||
                settings.Account is not { } acc ||
                !SecretProtector.TryUnprotect(acc.ProtectedSessionToken, out var token) ||
                string.IsNullOrEmpty(token))
            {
                ShowStatus("当前未登录同步账号，无法移除云端设备。", warning: true);
                pendingRemovalItem = null;
                ShowDevice();
                return;
            }

            isDeletingDevice = true;
            syncMutationVersion++;
            try
            {
                IReadOnlyList<SyncedDeviceInfo>? updatedDevices = null;
                try
                {
                    updatedDevices = await syncApiClient.DeleteDeviceAsync(
                        acc.ServerUrl,
                        token,
                        synced.Id,
                        acc.ServerCertThumbprint,
                        allowTrustOnFirstUse: string.IsNullOrEmpty(acc.ServerCertThumbprint));
                }
                catch (SyncApiException apiErr) when (apiErr.StatusCode == 404)
                {
                    // Already removed on server.
                }

                syncMutationVersion++;
                syncedDevices = updatedDevices ?? syncedDevices
                    .Where(d => !string.Equals(d.Id, synced.Id, StringComparison.OrdinalIgnoreCase) &&
                                !string.Equals(d.DeviceKey, synced.DeviceKey, StringComparison.OrdinalIgnoreCase))
                    .ToArray();

                if (settings.DeviceAliases is not null && settings.DeviceAliases.ContainsKey(synced.DeviceKey))
                {
                    var aliases = new Dictionary<string, string>(settings.DeviceAliases, StringComparer.OrdinalIgnoreCase);
                    aliases.Remove(synced.DeviceKey);
                    SaveSettings(settings with { DeviceAliases = aliases.Count > 0 ? aliases : null });
                }

                pendingRemovalItem = null;
                RefreshDevices(Math.Max(0, DeviceList.SelectedIndex - 1));
                ShowStatus($"已从云端设备列表中移除「{targetItem.Name}」。");
            }
            catch (Exception error)
            {
                ShowStatus($"移除云端设备失败：{error.Message}", warning: true);
                pendingRemovalItem = null;
                ShowDevice();
            }
            finally
            {
                isDeletingDevice = false;
            }
            return;
        }

        var idx = FindLocalDeviceIndex(SelectedListItem);
        if (idx < 0 || idx >= settings.Devices.Count)
        {
            pendingRemovalItem = null;
            ShowDevice();
            return;
        }

        try
        {
            var devices = settings.Devices.ToList();
            var removedName = devices[idx].Name;
            devices.RemoveAt(idx);
            pendingRemovalItem = null;
            SaveSettings(settings with { Devices = devices });
            RefreshDevices(Math.Max(0, idx - 1));
            ShowStatus($"已移除设备「{removedName}」。");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowStatus($"移除设备失败：{error.Message}", warning: true);
        }
    }

    private void BeginRenameDeviceClicked(object? sender, RoutedEventArgs e)
    {
        if (SelectedListItem is not { } item)
            return;

        RenameDeviceFeedback.IsVisible = false;
        RenameDeviceInput.Text = item.Name;
        InlineRenamePanel.IsVisible = true;
        RenameDeviceInput.Focus();
    }

    private void CancelRenameDeviceClicked(object? sender, RoutedEventArgs e)
    {
        InlineRenamePanel.IsVisible = false;
        RenameDeviceFeedback.IsVisible = false;
    }

    private void RenameDeviceInputKeyDown(object? sender, KeyEventArgs e)
    {
        if (e.Key == Key.Return)
        {
            e.Handled = true;
            ConfirmRenameDeviceClicked(sender, e);
        }
        else if (e.Key == Key.Escape)
        {
            e.Handled = true;
            CancelRenameDeviceClicked(sender, e);
        }
    }

    private async void ConfirmRenameDeviceClicked(object? sender, RoutedEventArgs e)
    {
        if (isRenamingDevice || SelectedListItem is not { } item)
            return;

        string normalizedName;
        try
        {
            normalizedName = DeviceIdentityHelper.NormalizeDeviceName(RenameDeviceInput.Text);
        }
        catch (ArgumentException ex)
        {
            RenameDeviceFeedback.Text = ex.Message;
            RenameDeviceFeedback.IsVisible = true;
            RenameDeviceInput.Focus();
            return;
        }

        isRenamingDevice = true;
        ConfirmRenameDeviceButton.IsEnabled = false;
        try
        {
            var (ok, message, nextKey) = await ApplyDeviceRenameAsync(item, normalizedName);
            if (!ok)
            {
                RenameDeviceFeedback.Text = message;
                RenameDeviceFeedback.IsVisible = true;
                return;
            }

            InlineRenamePanel.IsVisible = false;
            RenameDeviceFeedback.IsVisible = false;
            RefreshDevices(DeviceList.SelectedIndex, nextKey);
            ShowStatus(message);
        }
        finally
        {
            isRenamingDevice = false;
            ConfirmRenameDeviceButton.IsEnabled = true;
        }
    }

    private async Task<(bool Ok, string Message, string SelectUniqueKey)> ApplyDeviceRenameAsync(DeviceListItem item, string newName)
    {
        if (item.IsLocalDevice && item.LocalProfile is null)
            return await ApplyLocalDeviceNameAsync(newName, item.UniqueKey);

        if (item.IsCloudSynced && item.SyncedDevice is { } synced)
        {
            var aliases = settings.DeviceAliases is not null
                ? new Dictionary<string, string>(settings.DeviceAliases, StringComparer.OrdinalIgnoreCase)
                : new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            aliases[synced.DeviceKey] = newName;
            SaveSettings(settings with { DeviceAliases = aliases });

            var serverSynced = false;
            string? serverError = null;
            if (IsAccountLoggedIn() &&
                settings.Account is { } acc &&
                SecretProtector.TryUnprotect(acc.ProtectedSessionToken, out var token) &&
                !string.IsNullOrEmpty(token))
            {
                try
                {
                    var updated = await syncApiClient.RenameDeviceAsync(acc.ServerUrl, token, synced.Id, newName, acc.ServerCertThumbprint);
                    syncedDevices = syncedDevices.Select(d => string.Equals(d.Id, updated.Id, StringComparison.OrdinalIgnoreCase) ? updated : d).ToArray();
                    serverSynced = true;
                }
                catch (Exception ex) when (ex is SyncApiException or SyncCertificateMismatchException or HttpRequestException or TaskCanceledException or IOException)
                {
                    serverError = ex.Message;
                }
            }

            return serverSynced || serverError is null
                ? (true, $"已将设备重命名为「{newName}」。", item.UniqueKey)
                : (true, $"已在本地重命名为「{newName}」，但同步服务器更新失败（{serverError}）。", item.UniqueKey);
        }

        var localIdx = FindLocalDeviceIndex(item);
        if (localIdx < 0 || localIdx >= settings.Devices.Count)
            return (false, "未找到该本地设备记录。", item.UniqueKey);

        var devices = settings.Devices.ToList();
        var old = devices[localIdx];
        var updatedProfile = DeviceProfile.Create(newName, old.HostAddress, old.Stream, old.StreamAppName);
        devices[localIdx] = updatedProfile;
        SaveSettings(settings with { Devices = devices });

        return (true, $"已将设备重命名为「{newName}」。", DeviceListItem.FromProfile(updatedProfile, item.IsControlledByLocal, item.IsLocalDevice).UniqueKey);
    }

    private async Task<(bool Ok, string Message, string SelectUniqueKey)> ApplyLocalDeviceNameAsync(string newName, string? preferredUniqueKey = null)
    {
        var localKey = EnsureLocalDeviceKeyPersisted();
        var aliases = settings.DeviceAliases is not null
            ? new Dictionary<string, string>(settings.DeviceAliases, StringComparer.OrdinalIgnoreCase)
            : new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        aliases[localKey] = newName;

        SaveSettings(settings with { LocalDeviceName = newName, DeviceAliases = aliases });

        var localSynced = syncedDevices.FirstOrDefault(d => string.Equals(d.DeviceKey, localKey, StringComparison.OrdinalIgnoreCase));
        if (localSynced is not null &&
            IsAccountLoggedIn() &&
            settings.Account is { } acc &&
            SecretProtector.TryUnprotect(acc.ProtectedSessionToken, out var token) &&
            !string.IsNullOrEmpty(token))
        {
            try
            {
                var updated = await syncApiClient.RenameDeviceAsync(acc.ServerUrl, token, localSynced.Id, newName, acc.ServerCertThumbprint);
                syncedDevices = syncedDevices.Select(d => string.Equals(d.Id, updated.Id, StringComparison.OrdinalIgnoreCase) ? updated : d).ToArray();
            }
            catch
            {
            }
        }

        await PushConfigToDaemonIfRunningAsync();
        ReconcileLocalPeerHost();
        RefreshLocalIdentityBadges();

        var resolvedKey = preferredUniqueKey ?? (localSynced is not null ? $"cloud:{localSynced.Id}" : "local-self");
        return (true, $"已将本机显示名称更新为「{newName}」。", resolvedKey);
    }

    private async void ConnectDeviceClicked(object? sender, RoutedEventArgs e)
    {
        if (SelectedListItem is not { } item)
            return;

        if (item.IsLocalDevice)
        {
            ShowStatus("当前设备为本机，无需远控自己。", warning: true);
            return;
        }

        var lockStatus = item.IsBeingControlled
            ? DeviceRemoteControlStatus.BeingControlled
            : (item.IsControllingOther ? DeviceRemoteControlStatus.Controlling : DeviceRemoteControlStatus.Idle);
        if (!RemoteControlLockPolicy.CanInitiateConnection(lockStatus, item.IsControlledByLocal, out var blockReason))
        {
            ShowStatus(blockReason!, warning: true);
            return;
        }

        if (!LinuxNativeStreamBridge.IsAvailable())
        {
            ShowStatus("未检测到内置原生控屏组件 libRemoteDesk.StreamCore.so，请先构建或安装 StreamCore。", warning: true);
            return;
        }

        if (item.IsCloudSynced)
        {
            await ConnectSyncedOrAutoPairDeviceAsync(item, securityPin: null, forcePair: false);
            return;
        }

        if (!item.SupportsStream)
        {
            ShowStatus("该设备未配置目标主机地址，请点击「编辑」补充主机地址。", warning: true);
            return;
        }

        OpenNativeSessionWindow(item.ToProfile(), item.HostAddress!, item);
    }

    private async void PairDeviceClicked(object? sender, RoutedEventArgs e)
    {
        if (SelectedListItem is not { } item)
            return;

        if (item.IsLocalDevice)
        {
            ShowStatus("当前设备为本机，无需配对本机。", warning: true);
            return;
        }

        var lockStatus = item.IsBeingControlled
            ? DeviceRemoteControlStatus.BeingControlled
            : (item.IsControllingOther ? DeviceRemoteControlStatus.Controlling : DeviceRemoteControlStatus.Idle);
        if (!RemoteControlLockPolicy.CanInitiateConnection(lockStatus, item.IsControlledByLocal, out var blockReason))
        {
            ShowStatus(blockReason!, warning: true);
            return;
        }

        if (!LinuxNativeStreamBridge.IsAvailable())
        {
            ShowStatus("未检测到 libRemoteDesk.StreamCore.so，无法发起配对。", warning: true);
            return;
        }

        if (item.IsCloudSynced)
        {
            await ConnectSyncedOrAutoPairDeviceAsync(item, securityPin: null, forcePair: true);
            return;
        }

        if (string.IsNullOrEmpty(item.HostAddress))
        {
            ShowStatus("配对需要目标主机的局域网或虚拟内网地址。", warning: true);
            return;
        }

        PairButton.IsEnabled = false;
        try
        {
            using var identity = GameStreamIdentity.LoadOrCreate();
            var gsClient = new GameStreamClient(identity);
            var info = await gsClient.GetServerInfoAsync(item.HostAddress);
            if (info.PairStatus == 1)
            {
                ShowStatus($"目标主机 {item.HostAddress} 已完成配对，可直接点击「一键高刷连接」。");
                return;
            }

            if (IsAccountLoggedIn() &&
                !string.IsNullOrEmpty(settings.Account?.MeshConfig?.AgentAuthKey) &&
                SecretProtector.TryUnprotect(settings.Account.MeshConfig.AgentAuthKey, out var authKey) &&
                !string.IsNullOrEmpty(authKey))
            {
                ShowStatus($"正在尝试对 {item.HostAddress} 执行同账号静默自动配对…");
                var autoRes = await autoPairOrchestrator.NativeAutoPairAsync(
                    gsClient, item.HostAddress, AgentIpcConstants.DefaultAgentPort, authKey, GetEffectiveLocalDeviceName(), securityPin: null);
                if (autoRes.IsSuccess)
                {
                    ShowStatus($"已自动完成对「{item.Name}」的零 PIN 安全配对，可直接点击「一键高刷连接」。");
                    return;
                }
                if (autoRes.Status is AutoPairStatus.NeedSecurityPin or AutoPairStatus.InvalidSecurityPin)
                {
                    ShowStatus(autoRes.Message, warning: true);
                    return;
                }
            }

            var pin = RandomNumberGenerator.GetInt32(0, 10000).ToString("D4", CultureInfo.InvariantCulture);
            ManualPairPinText.Text = $"PIN: {pin}";
            ManualPairPinCard.IsVisible = true;
            ShowStatus($"请在目标电脑 RemoteDesk「本机被控」中输入 PIN 码：{pin}");
            var (ok, message) = await gsClient.PairWithPinAsync(item.HostAddress, pin);
            ManualPairPinCard.IsVisible = false;
            ShowStatus(ok ? $"配对成功：{item.HostAddress}，可直接发起高刷连接。" : $"配对失败：{message}", warning: !ok);
        }
        catch (Exception error) when (error is HttpRequestException or TaskCanceledException or TimeoutException or InvalidDataException or IOException or InvalidOperationException)
        {
            ManualPairPinCard.IsVisible = false;
            ShowStatus($"原生配对失败：{error.Message}", warning: true);
        }
        finally
        {
            PairButton.IsEnabled = true;
        }
    }

    private async Task ConnectSyncedOrAutoPairDeviceAsync(DeviceListItem item, string? securityPin, bool forcePair)
    {
        var synced = item.SyncedDevice;
        var targetHost = synced is not null
            ? (!string.IsNullOrWhiteSpace(synced.VirtualIpv4) ? synced.VirtualIpv4 : (synced.LanIpv4 ?? item.HostAddress ?? ""))
            : (item.HostAddress ?? "");

        if (string.IsNullOrWhiteSpace(targetHost))
        {
            ShowStatus("该设备尚未分配有效地址，请等待目标设备在线同步。", warning: true);
            return;
        }

        if (synced is not null)
        {
            var primaryHost = targetHost;
            var pairedIds = settings.PairedDeviceIds ?? [];
            var alreadyPaired = pairedIds.Contains(synced.Id, StringComparer.OrdinalIgnoreCase);
            var needsPair = !alreadyPaired || forcePair;
            var agentPort = synced.AgentPort > 0 ? synced.AgentPort : AgentIpcConstants.DefaultAgentPort;

            string? plainAuthKey = null;
            if (!string.IsNullOrEmpty(settings.Account?.MeshConfig?.AgentAuthKey))
                SecretProtector.TryUnprotect(settings.Account.MeshConfig.AgentAuthKey, out plainAuthKey);

            ConnectButton.IsEnabled = false;
            PairButton.IsEnabled = false;
            try
            {
                TargetHostResolution? resolution = null;
                if (!string.IsNullOrEmpty(plainAuthKey))
                {
                    ShowStatus($"正在探测「{synced.Name}」最佳连接链路…");
                    using var probePeerClient = new AgentPeerClient();
                    resolution = await TargetHostResolver.ResolveAsync(
                        synced,
                        easyTierPeers.Select(p => p.Peer).ToList(),
                        agentPort,
                        plainAuthKey,
                        probePeerClient);

                    if (resolution.Succeeded && !string.IsNullOrWhiteSpace(resolution.ResolvedHost))
                    {
                        if (resolution.PeerInfo is { } peerInfo)
                        {
                            if (!item.IsControlledByLocal && peerInfo.IsBeingControlled)
                            {
                                var holder = string.IsNullOrWhiteSpace(peerInfo.ControlledByName)
                                    ? "其他设备"
                                    : peerInfo.ControlledByName;
                                ShowStatus($"目标设备「{synced.Name}」当前正被「{holder}」远控，暂不可连接。", warning: true);
                                return;
                            }

                            if (peerInfo.IsControllingOther)
                            {
                                ShowStatus($"目标设备「{synced.Name}」当前正在远控其他设备，暂不可被远控。", warning: true);
                                return;
                            }
                        }

                        targetHost = resolution.ResolvedHost;
                        if (resolution.UsedLanFallback)
                            ShowStatus($"虚拟内网暂不可达，已自动切换同网段直连 ({targetHost})…");
                    }
                    else if (needsPair)
                    {
                        ShowStatus(resolution.FailureMessage ?? "无法连接目标节点控制服务。", warning: true);
                        return;
                    }
                    else
                    {
                        targetHost = primaryHost;
                    }
                }

                if (!needsPair)
                {
                    try
                    {
                        using var probeIdentity = GameStreamIdentity.LoadOrCreate();
                        var probeClient = new GameStreamClient(probeIdentity);
                        var probeInfo = await probeClient.GetServerInfoAsync(targetHost);
                        if (probeInfo.PairStatus != 1)
                            needsPair = true;
                    }
                    catch
                    {
                    }
                }

                if (needsPair)
                {
                    if (string.IsNullOrEmpty(plainAuthKey))
                    {
                        ShowStatus("缺少同账号安全认证密钥，请尝试在「网络节点」重新同步账号。", warning: true);
                        return;
                    }

                    if (resolution is { Succeeded: false })
                    {
                        ShowStatus(resolution.FailureMessage ?? "无法连接目标节点控制服务。", warning: true);
                        return;
                    }

                    ShowStatus($"正在为「{synced.Name}」执行静默安全配对…");
                    using var identity = GameStreamIdentity.LoadOrCreate();
                    var gsClient = new GameStreamClient(identity);
                    var result = await autoPairOrchestrator.NativeAutoPairAsync(
                        gsClient,
                        targetHost,
                        agentPort,
                        plainAuthKey,
                        GetEffectiveLocalDeviceName(),
                        securityPin);

                    if (result.Status is AutoPairStatus.NeedSecurityPin or AutoPairStatus.InvalidSecurityPin)
                    {
                        pendingSecurityPinItem = item;
                        SecurityPinPromptHint.Text = result.Message;
                        SecurityPinPromptCard.IsVisible = true;
                        ConnectSecurityPinBox.Text = "";
                        ConnectSecurityPinBox.Focus();
                        ShowStatus(result.Message, warning: true);
                        return;
                    }

                    if (!result.IsSuccess)
                    {
                        ShowStatus(result.Message, warning: true);
                        return;
                    }

                    SecurityPinPromptCard.IsVisible = false;
                    pendingSecurityPinItem = null;
                    if (!alreadyPaired)
                    {
                        var updatedPaired = pairedIds.Append(synced.Id).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
                        SaveSettings(settings with { PairedDeviceIds = updatedPaired });
                    }

                    if (forcePair)
                    {
                        ShowStatus($"已完成「{synced.Name}」静默配对，可直接点击「一键高刷连接」。");
                        return;
                    }
                }
            }
            catch (Exception error) when (error is HttpRequestException or TaskCanceledException or OperationCanceledException or TimeoutException or InvalidOperationException or InvalidDataException or IOException)
            {
                ShowStatus($"自动配对失败：{error.Message}", warning: true);
                return;
            }
            finally
            {
                ConnectButton.IsEnabled = true;
                PairButton.IsEnabled = true;
            }
        }

        OpenNativeSessionWindow(item.ToProfile(targetHost), targetHost, item);
    }

    private void CancelSecurityPinPromptClicked(object? sender, RoutedEventArgs e)
    {
        pendingSecurityPinItem = null;
        ConnectSecurityPinBox.Text = "";
        SecurityPinPromptCard.IsVisible = false;
    }

    private async void ConfirmSecurityPinAndConnectClicked(object? sender, RoutedEventArgs e)
    {
        var item = pendingSecurityPinItem ?? SelectedListItem;
        if (item is null)
            return;

        var pin = ConnectSecurityPinBox.Text ?? "";
        if (string.IsNullOrWhiteSpace(pin))
        {
            ShowStatus("请输入目标电脑设置的独立安全密码。", warning: true);
            ConnectSecurityPinBox.Focus();
            return;
        }

        await ConnectSyncedOrAutoPairDeviceAsync(item, pin, forcePair: false);
    }

    private bool IsHostControlledByLocal(string? hostAddress, string? deviceKey) =>
        (!string.IsNullOrWhiteSpace(hostAddress) && activeStreamWindows.ContainsKey(hostAddress)) ||
        (!string.IsNullOrWhiteSpace(deviceKey) && activeStreamDeviceKeys.Contains(deviceKey));

    private void UpdateLocalControllingState(bool isControlling, string? sessionId = null) =>
        _ = UpdateLocalControllingStateAsync(isControlling, sessionId);

    private async Task UpdateLocalControllingStateAsync(
        bool isControlling,
        string? sessionId = null,
        TimeSpan? timeout = null,
        CancellationToken cancellationToken = default)
    {
        using var linkedCts = timeout is { } t
            ? CancellationTokenSource.CreateLinkedTokenSource(cancellationToken)
            : null;
        if (linkedCts is not null && timeout is { } limit)
            linkedCts.CancelAfter(limit);
        var effectiveCt = linkedCts?.Token ?? cancellationToken;

        var acquired = false;
        try
        {
            await controllingStateIpcLock.WaitAsync(effectiveCt).ConfigureAwait(false);
            acquired = true;

            var effectiveControlling = isControlling && Volatile.Read(ref activeStreamCount) > 0;
            var ownerPid = effectiveControlling ? Environment.ProcessId : (int?)null;
            var leaseTtlSeconds = effectiveControlling ? 45L : (long?)null;
            var effectiveSessionId = effectiveControlling ? sessionId : null;

            localHostPeerHost?.SetControllingState(effectiveControlling, ownerPid, leaseTtlSeconds, effectiveSessionId);
            await LinuxAgentIpcClient.TrySetControllingStateAsync(
                effectiveControlling,
                ownerPid: ownerPid,
                leaseTtlSeconds: leaseTtlSeconds,
                sessionId: effectiveSessionId,
                cancellationToken: effectiveCt).ConfigureAwait(false);
        }
        catch
        {
        }
        finally
        {
            if (acquired)
            {
                try { controllingStateIpcLock.Release(); } catch { }
            }
        }
    }

    private RemoteSessionLockContext BuildSessionLockContext(SyncedDeviceInfo? synced)
    {
        var localKey = EnsureLocalDeviceKeyPersisted();
        var localName = GetEffectiveLocalDeviceName();
        var acc = settings.Account;
        string? token = null;
        if (!string.IsNullOrEmpty(acc?.ProtectedSessionToken))
            SecretProtector.TryUnprotect(acc.ProtectedSessionToken, out token);

        return new RemoteSessionLockContext(
            LocalDeviceKey: localKey,
            LocalDeviceName: localName,
            TargetDeviceKey: synced?.DeviceKey,
            SyncServerUrl: IsAccountLoggedIn() ? acc?.ServerUrl : null,
            SyncSessionToken: token,
            SyncServerCertThumbprint: acc?.ServerCertThumbprint,
            OnSyncedDevicesUpdated: updated => Dispatcher.UIThread.Post(() =>
            {
                syncedDevices = updated;
                var selectedKey = SelectedListItem?.UniqueKey;
                RefreshDevices(DeviceList.SelectedIndex, selectedKey, preserveTransientUi: true);
            }),
            OnRenewLocalControllingLeaseAsync: (sessionId, ct) =>
                UpdateLocalControllingStateAsync(isControlling: true, sessionId: sessionId, cancellationToken: ct));
    }

    private string ResolveLinkTypeHint(string targetHost, SyncedDeviceInfo? synced)
    {
        var peer = easyTierPeers.FirstOrDefault(p =>
            string.Equals(p.Peer.VirtualIpv4, targetHost, StringComparison.OrdinalIgnoreCase));
        if (peer is not null)
        {
            if (peer.ConnectionType == EasyTierManager.ConnectionTypeP2P)
                return "P2P 直连";
            if (peer.ConnectionType == EasyTierManager.ConnectionTypeRelay)
                return "中继转发";
        }

        if (synced is not null && string.Equals(synced.VirtualIpv4, targetHost, StringComparison.OrdinalIgnoreCase))
            return "虚拟内网";

        return "局域网/直连";
    }

    private AgentPeerSessionContext? BuildPeerSessionContext(SyncedDeviceInfo? synced)
    {
        if (synced is null || !IsAccountLoggedIn())
            return null;

        if (string.IsNullOrEmpty(settings.Account?.MeshConfig?.AgentAuthKey) ||
            !SecretProtector.TryUnprotect(settings.Account.MeshConfig.AgentAuthKey, out var authKey) ||
            string.IsNullOrEmpty(authKey))
        {
            return null;
        }

        var port = synced.AgentPort > 0 ? synced.AgentPort : AgentIpcConstants.DefaultAgentPort;
        return new AgentPeerSessionContext(port, authKey);
    }

    private void OpenNativeSessionWindow(DeviceProfile device, string targetHost, DeviceListItem? listItem)
    {
        if (activeStreamWindows.TryGetValue(targetHost, out var existing))
        {
            if (existing.WindowState == WindowState.Minimized)
                existing.WindowState = WindowState.Normal;
            existing.Activate();
            return;
        }

        var synced = listItem?.SyncedDevice;
        var targetDeviceKey = synced?.DeviceKey;
        var linkHint = ResolveLinkTypeHint(targetHost, synced);
        var peerContext = BuildPeerSessionContext(synced);
        var lockContext = BuildSessionLockContext(synced);
        var sessionWindow = new RemoteSessionWindow(
            device,
            targetHost,
            linkHint,
            nextOptions => Dispatcher.UIThread.InvokeAsync(() => PersistStreamOptionsFromSession(device, listItem, nextOptions)).GetTask(),
            peerContext,
            settings.AutoMatchResolution,
            settings.AutoSyncClipboard,
            (autoRes, autoClip) => Dispatcher.UIThread.Post(() =>
            {
                try
                {
                    SaveSettings(settings with { AutoMatchResolution = autoRes, AutoSyncClipboard = autoClip });
                    SyncSessionPrefsToggles();
                }
                catch
                {
                }
            }),
            lockContext);

        activeStreamWindows[targetHost] = sessionWindow;
        if (!string.IsNullOrWhiteSpace(targetDeviceKey))
            activeStreamDeviceKeys.Add(targetDeviceKey);
        Volatile.Write(ref activeStreamCount, activeStreamWindows.Count);
        UpdateLocalControllingState(isControlling: true, sessionId: sessionWindow.SessionId);
        RefreshDevices(DeviceList.SelectedIndex, SelectedListItem?.UniqueKey, preserveTransientUi: true);

        sessionWindow.Closed += (_, _) =>
        {
            activeStreamWindows.Remove(targetHost);
            if (!string.IsNullOrWhiteSpace(targetDeviceKey))
                activeStreamDeviceKeys.Remove(targetDeviceKey);
            Volatile.Write(ref activeStreamCount, activeStreamWindows.Count);
            UpdateLocalControllingState(
                isControlling: activeStreamWindows.Count > 0,
                sessionId: activeStreamWindows.Values.FirstOrDefault()?.SessionId);
            RefreshDevices(DeviceList.SelectedIndex, SelectedListItem?.UniqueKey, preserveTransientUi: true);
            if (IsAccountLoggedIn())
                _ = SafeBackgroundSyncTickAsync();
        };
        sessionWindow.Show();
        sessionWindow.Activate();
        ShowStatus($"已打开远控窗口 -> {device.Name} ({targetHost})（窗口化 · 按 F11 全屏）。");
    }

    private void PersistStreamOptionsFromSession(DeviceProfile originalDevice, DeviceListItem? listItem, StreamOptions nextOptions)
    {
        try
        {
            if (listItem is { IsCloudSynced: true } || SelectedListItem?.IsCloudSynced == true)
            {
                SaveSettings(settings with { DefaultStream = nextOptions });
            }
            else
            {
                var devices = settings.Devices.ToList();
                var idx = devices.FindIndex(d =>
                    string.Equals(d.Name, originalDevice.Name, StringComparison.Ordinal) &&
                    string.Equals(d.HostAddress, originalDevice.HostAddress, StringComparison.OrdinalIgnoreCase));
                if (idx >= 0)
                {
                    devices[idx] = DeviceProfile.Create(
                        devices[idx].Name, devices[idx].HostAddress, nextOptions, devices[idx].StreamAppName);
                }
                SaveSettings(settings with { Devices = devices, DefaultStream = nextStreamWithFallback(nextOptions) });
            }

            RefreshDevices(DeviceList.SelectedIndex, SelectedListItem?.UniqueKey, preserveTransientUi: true);
        }
        catch
        {
        }

        static StreamOptions nextStreamWithFallback(StreamOptions opts) => opts;
    }

    private string GetEffectiveLocalDeviceName()
    {
        var osHost = HostServiceManager.GetLocalNetworkInfo().HostName;
        return DeviceIdentityHelper.GetEffectiveLocalDeviceName(settings.LocalDeviceName, osHost);
    }

    private void RefreshLocalIdentityBadges()
    {
        var netInfo = HostServiceManager.GetLocalNetworkInfo();
        var effectiveName = DeviceIdentityHelper.GetEffectiveLocalDeviceName(settings.LocalDeviceName, netInfo.HostName);
        var ipText = currentEasyTierVirtualIpv4
            ?? settings.Account?.AssignedVirtualIpv4
            ?? netInfo.IPv4Addresses.FirstOrDefault()
            ?? "当前电脑";

        SidebarLocalDeviceNameText.Text = effectiveName;
        SidebarLocalDeviceIpText.Text = ipText;
        ToolTip.SetTip(SidebarLocalIdentityCard, $"本机：{effectiveName}（主机名 {netInfo.HostName} · {ipText}）");
        LocalDisplayNameText.Text = effectiveName;
        LocalHostNameText.Text = $"系统主机名：{netInfo.HostName}";
    }

    private void SidebarLocalIdentityClicked(object? sender, RoutedEventArgs e)
    {
        var items = DeviceList.ItemsSource as IList<DeviceListItem>;
        var selfItem = items?.FirstOrDefault(i => i.IsLocalDevice);
        if (selfItem is not null)
        {
            NavigateTo(AppPage.Remote);
            DeviceList.SelectedItem = selfItem;
            return;
        }
        NavigateTo(AppPage.Host);
        RefreshHostAndNetworkInfo();
    }
}
