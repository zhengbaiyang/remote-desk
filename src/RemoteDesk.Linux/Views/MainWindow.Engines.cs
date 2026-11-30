using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Net.Http;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text.Json;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using RemoteDesk.Linux.Streaming;

namespace RemoteDesk.Linux.Views;

internal sealed class EngineCardViewModel : INotifyPropertyChanged
{
    private EngineInstallState _state;
    private string? _executablePath;
    private string? _installedVersion;
    private string _detailPathText = "";
    private bool _isInstalling;
    private double _progressValue;
    private bool _isProgressIndeterminate;
    private string _progressStageText = "";
    private string _progressPercentText = "";

    public EngineCardViewModel(EngineDescriptor descriptor)
    {
        Descriptor = descriptor;
    }

    public event PropertyChangedEventHandler? PropertyChanged;

    public EngineDescriptor Descriptor { get; }
    public EngineKind Kind => Descriptor.Kind;
    public string DisplayName => Descriptor.DisplayName;
    public string RoleTag => Descriptor.RoleTag;
    public string Description => Descriptor.Description;
    public bool IsPhase2Placeholder => Descriptor.IsPhase2Placeholder;

    public EngineInstallState State
    {
        get => _state;
        private set
        {
            if (_state == value) return;
            _state = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(StateLabel));
            OnPropertyChanged(nameof(CanUninstall));
        }
    }

    public string StateLabel => State switch
    {
        EngineInstallState.ManagedInstalled => "托管已就绪",
        EngineInstallState.SystemInstalled => "系统/手动就绪",
        EngineInstallState.Installing => "安装中…",
        EngineInstallState.PlannedPhase2 => "阶段 2 即将上线",
        _ => "尚未安装",
    };

    public string VersionLabel => string.IsNullOrWhiteSpace(_installedVersion) ? "" : $"版本 {_installedVersion}";
    public bool HasVersion => !string.IsNullOrWhiteSpace(_installedVersion);

    public string DetailPathText
    {
        get => _detailPathText;
        private set
        {
            if (_detailPathText == value) return;
            _detailPathText = value;
            OnPropertyChanged();
        }
    }

    public bool IsInstalling
    {
        get => _isInstalling;
        private set
        {
            if (_isInstalling == value) return;
            _isInstalling = value;
            OnPropertyChanged();
            OnPropertyChanged(nameof(CanStartInstall));
            OnPropertyChanged(nameof(CanUninstall));
        }
    }

    public bool CanStartInstall => !IsPhase2Placeholder && !IsInstalling;
    public bool CanUninstall => !IsPhase2Placeholder && !IsInstalling && State == EngineInstallState.ManagedInstalled;

    public double ProgressValue
    {
        get => _progressValue;
        private set
        {
            if (Math.Abs(_progressValue - value) < 0.01) return;
            _progressValue = value;
            OnPropertyChanged();
        }
    }

    public bool IsProgressIndeterminate
    {
        get => _isProgressIndeterminate;
        private set
        {
            if (_isProgressIndeterminate == value) return;
            _isProgressIndeterminate = value;
            OnPropertyChanged();
        }
    }

    public string ProgressStageText
    {
        get => _progressStageText;
        private set
        {
            if (_progressStageText == value) return;
            _progressStageText = value;
            OnPropertyChanged();
        }
    }

    public string ProgressPercentText
    {
        get => _progressPercentText;
        private set
        {
            if (_progressPercentText == value) return;
            _progressPercentText = value;
            OnPropertyChanged();
        }
    }

    public void ApplyStatus(EngineStatus status, string? overridePath = null)
    {
        if (IsInstalling)
            return;

        State = status.State;
        _executablePath = overridePath ?? status.ExecutablePath;
        _installedVersion = status.InstalledVersion;
        OnPropertyChanged(nameof(VersionLabel));
        OnPropertyChanged(nameof(HasVersion));

        DetailPathText = status.State switch
        {
            EngineInstallState.PlannedPhase2 => "阶段 2 计划集成",
            EngineInstallState.NotInstalled => "尚未检测到可执行文件，点击「一键安装」或「导入本地包」完成部署。",
            _ => overridePath is not null && !string.Equals(overridePath, status.ExecutablePath, StringComparison.OrdinalIgnoreCase)
                ? $"当前指定路径：{overridePath}"
                : (status.ExecutablePath ?? status.DetailMessage ?? ""),
        };
    }

    public void BeginInstall(string initialStage)
    {
        IsInstalling = true;
        State = EngineInstallState.Installing;
        ProgressStageText = initialStage;
        ProgressValue = 0;
        IsProgressIndeterminate = true;
        ProgressPercentText = "";
    }

    public void ReportProgress(EngineInstallProgress progress)
    {
        ProgressStageText = progress.Stage;
        if (progress.Percentage is { } pct)
        {
            IsProgressIndeterminate = false;
            ProgressValue = Math.Clamp(pct, 0, 100);
            ProgressPercentText = $"{pct:0}%";
        }
        else
        {
            IsProgressIndeterminate = true;
            ProgressPercentText = "";
        }
    }

    public void EndInstall()
    {
        IsInstalling = false;
        IsProgressIndeterminate = false;
        ProgressValue = 0;
        ProgressStageText = "";
        ProgressPercentText = "";
    }

    private void OnPropertyChanged([CallerMemberName] string? propertyName = null) =>
        PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(propertyName));
}

public partial class MainWindow
{
    private readonly ObservableCollection<EngineCardViewModel> engineCards = [];
    private readonly Dictionary<EngineKind, EngineCardViewModel> engineCardMap = [];
    private readonly AppUpdateService updateService = new();
    private readonly DispatcherTimer updateTimer = new() { Interval = TimeSpan.FromHours(6) };

    private CancellationTokenSource? updateCts;
    private ReleaseCheckResult? latestReleaseResult;
    private bool isCheckingOrDownloadingUpdate;

    private string CurrentAppVersion =>
        Assembly.GetExecutingAssembly().GetName().Version?.ToString(3) ?? "2.1.10";

    private void InitializeEngineHub()
    {
        engineCards.Clear();
        engineCardMap.Clear();

        foreach (var descriptor in EngineCatalog.All)
        {
            var card = new EngineCardViewModel(descriptor);
            engineCards.Add(card);
            engineCardMap[descriptor.Kind] = card;
        }

        EngineCardsList.ItemsSource = engineCards;
    }

    private string? ResolveSunshineExecutable() =>
        HostServiceManager.FindSunshineExecutable(settings.SunshinePath, engineManager.FindManagedExecutable(EngineKind.Sunshine));

    private string? ResolveEasyTierExecutable() =>
        EasyTierManager.FindCoreExecutable(settings.EasyTierPath, engineManager.FindManagedExecutable(EngineKind.EasyTier));

    private void RefreshAllEngines()
    {
        var sunshineFallback = HostServiceManager.FindSunshineExecutable(settings.SunshinePath, null);
        var easyTierFallback = EasyTierManager.FindCoreExecutable(settings.EasyTierPath, null);

        engineCardMap[EngineKind.Sunshine].ApplyStatus(
            engineManager.Inspect(EngineKind.Sunshine, sunshineFallback),
            ResolveSunshineExecutable());
        engineCardMap[EngineKind.EasyTier].ApplyStatus(
            engineManager.Inspect(EngineKind.EasyTier, easyTierFallback),
            ResolveEasyTierExecutable());

        var coreReady = LinuxNativeStreamBridge.IsAvailable();
        var ssReady = ResolveSunshineExecutable() is not null;
        var etReady = ResolveEasyTierExecutable() is not null;
        var readyCount = (coreReady ? 1 : 0) + (ssReady ? 1 : 0) + (etReady ? 1 : 0);

        RailEngineCount.Text = $"{readyCount}/3";
        TitleStatusText.Text = $"核心就绪 {readyCount}/3";
        TitleStatusDot.Fill = ResolveBrush(readyCount == 3 ? "Ready" : (readyCount > 0 ? "Accent" : "Warning"));
        RailNativeCoreDot.Fill = ResolveBrush(coreReady ? "Ready" : "Danger");
        RailSunshineDot.Fill = ResolveBrush(ssReady ? "Ready" : "Warning");
        RailEasyTierDot.Fill = ResolveBrush(etReady ? "Ready" : "Warning");

        UpdateDeviceActionEngineReadiness(SelectedListItem);
    }

    private void RescanAllEnginesClicked(object? sender, RoutedEventArgs e)
    {
        RefreshAllEngines();
        _ = RefreshHostStatusAsync();
        _ = RefreshEasyTierStatusAsync();
        ShowStatus("已完成全部引擎状态重新检测。");
    }

    private async void InstallEngineFromGitHubClicked(object? sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: EngineKind kind } || !engineCardMap.TryGetValue(kind, out var card))
            return;
        if (!card.CanStartInstall)
            return;

        card.BeginInstall("正在连接 GitHub 发布源…");
        ShowStatus($"正在一键安装 {card.DisplayName}，请稍候…");

        var progress = new Progress<EngineInstallProgress>(p => Dispatcher.UIThread.Post(() => card.ReportProgress(p)));
        try
        {
            var result = await engineManager.InstallFromGitHubAsync(kind, settings.DownloadMirrorPrefix, progress);
            card.EndInstall();
            ClearManualOverrideIfEmptyOrMissing(kind);
            RefreshAllEngines();
            if (kind == EngineKind.Sunshine)
            {
                if (isSystemdDaemonActive)
                    await PushConfigToDaemonIfRunningAsync();
                else if (settings.HostModeEnabled && localHostPeerHost is not null && ResolveSunshineExecutable() is { } ssExe)
                    await localHostPeerHost.EnsureProvisionedAndStartedAsync(ssExe);
            }
            await RefreshHostStatusAsync();
            if (kind == EngineKind.EasyTier)
                await RefreshEasyTierStatusAsync();
            ShowStatus($"{card.DisplayName} 安装完成（{result.InstalledVersion ?? "最新版本"}）。");
        }
        catch (Exception error) when (error is HttpRequestException or IOException or InvalidDataException or InvalidOperationException or NotSupportedException or TaskCanceledException or UnauthorizedAccessException or JsonException or ArgumentException)
        {
            card.EndInstall();
            RefreshAllEngines();
            ShowStatus($"安装 {card.DisplayName} 失败：{error.Message}（可尝试配置国内镜像加速或使用「导入本地包」）。", warning: true);
        }
    }

    private async void ImportEngineLocalClicked(object? sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: EngineKind kind } || !engineCardMap.TryGetValue(kind, out var card))
            return;
        if (!card.CanStartInstall)
            return;

        var descriptor = EngineCatalog.Get(kind);
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = $"导入 {descriptor.DisplayName} 本地安装包",
            AllowMultiple = false,
            FileTypeFilter =
            [
                new FilePickerFileType("引擎安装包 (.zip, .tar.gz, .deb, .AppImage)")
                {
                    Patterns = ["*.zip", "*.tar.gz", "*.tgz", "*.deb", "*.AppImage", "*"],
                },
            ],
        });

        var localPath = files.FirstOrDefault()?.Path.LocalPath;
        if (string.IsNullOrWhiteSpace(localPath))
            return;

        card.BeginInstall("正在校验并部署本地安装包…");
        ShowStatus($"正在导入 {descriptor.DisplayName} 本地包…");

        var progress = new Progress<EngineInstallProgress>(p => Dispatcher.UIThread.Post(() => card.ReportProgress(p)));
        try
        {
            await engineManager.InstallFromLocalFileAsync(kind, localPath, progress);
            card.EndInstall();
            ClearManualOverrideIfEmptyOrMissing(kind);
            RefreshAllEngines();
            if (kind == EngineKind.Sunshine)
            {
                if (isSystemdDaemonActive)
                    await PushConfigToDaemonIfRunningAsync();
                else if (settings.HostModeEnabled && localHostPeerHost is not null && ResolveSunshineExecutable() is { } ssExe)
                    await localHostPeerHost.EnsureProvisionedAndStartedAsync(ssExe);
            }
            await RefreshHostStatusAsync();
            if (kind == EngineKind.EasyTier)
                await RefreshEasyTierStatusAsync();
            ShowStatus($"已成功导入托管版 {descriptor.DisplayName}。");
        }
        catch (Exception error) when (error is IOException or InvalidDataException or NotSupportedException or UnauthorizedAccessException or ArgumentException or InvalidOperationException)
        {
            card.EndInstall();
            RefreshAllEngines();
            ShowStatus($"导入 {descriptor.DisplayName} 失败：{error.Message}", warning: true);
        }
    }

    private async void SelectEnginePathClicked(object? sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: EngineKind kind })
            return;

        var descriptor = EngineCatalog.Get(kind);
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = $"选择 {descriptor.DisplayName} 可执行文件",
            AllowMultiple = false,
        });

        var path = files.FirstOrDefault()?.Path.LocalPath;
        if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
            return;

        try
        {
            var updated = kind switch
            {
                EngineKind.Sunshine => settings with { SunshinePath = path },
                EngineKind.EasyTier => settings with { EasyTierPath = path },
                _ => settings,
            };

            SaveSettings(updated);
            RefreshAllEngines();
            await RefreshHostStatusAsync();
            if (kind == EngineKind.EasyTier)
                await RefreshEasyTierStatusAsync();
            ShowStatus($"已指定 {descriptor.DisplayName} 路径：{path}");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowStatus($"无法保存 {descriptor.DisplayName} 路径设置。", warning: true);
        }
    }

    private void UninstallEngineClicked(object? sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: EngineKind kind } || !engineCardMap.TryGetValue(kind, out var card))
            return;

        try
        {
            if (kind == EngineKind.EasyTier && EasyTierManager.IsMeshRunning())
                EasyTierManager.StopMesh();

            engineManager.UninstallManaged(kind);
            RefreshAllEngines();
            _ = RefreshHostStatusAsync();
            if (kind == EngineKind.EasyTier)
                _ = RefreshEasyTierStatusAsync();
            ShowStatus($"已卸载托管版 {card.DisplayName}。");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowStatus($"卸载 {card.DisplayName} 失败：{error.Message}", warning: true);
        }
    }

    private void OpenEngineReleasesClicked(object? sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: EngineKind kind })
            return;

        var descriptor = EngineCatalog.Get(kind);
        if (!TryOpenExternalTarget(descriptor.ReleasesPageUrl, out _))
            ShowStatus($"无法打开浏览器，请手动访问 {descriptor.ReleasesPageUrl}。", warning: true);
    }

    private void ClearManualOverrideIfEmptyOrMissing(EngineKind kind)
    {
        try
        {
            var updated = kind switch
            {
                EngineKind.Sunshine when !string.IsNullOrEmpty(settings.SunshinePath) && !File.Exists(settings.SunshinePath)
                    => settings with { SunshinePath = null },
                EngineKind.EasyTier when !string.IsNullOrEmpty(settings.EasyTierPath) && !File.Exists(settings.EasyTierPath)
                    => settings with { EasyTierPath = null },
                _ => settings,
            };

            if (!ReferenceEquals(updated, settings))
                SaveSettings(updated);
        }
        catch
        {
        }
    }

    // ==================== MIRROR & UPDATES ====================

    private void SyncMirrorInputFromSettings()
    {
        MirrorPrefixInput.Text = settings.DownloadMirrorPrefix ?? "";
    }

    private void SaveMirrorClicked(object? sender, RoutedEventArgs e)
    {
        var raw = (MirrorPrefixInput.Text ?? "").Trim();
        if (string.IsNullOrEmpty(raw))
        {
            ClearMirrorClicked(sender, e);
            return;
        }

        const string sampleUrl = "https://github.com/zhengbaiyang/remote-desk/releases/latest/download/test.deb";
        var rewritten = EngineCatalog.ApplyMirror(sampleUrl, raw);
        if (string.Equals(rewritten, sampleUrl, StringComparison.Ordinal))
        {
            ShowMirrorFeedback("镜像前缀格式无效：请填写有效的 HTTPS 域名地址（例如 https://gh-proxy.com/）。", warning: true);
            return;
        }

        try
        {
            SaveSettings(settings with { DownloadMirrorPrefix = raw });
            ShowMirrorFeedback($"已保存镜像加速前缀：{raw}", warning: false);
            ShowStatus("已更新国内镜像加速设置。");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowMirrorFeedback("无法保存镜像设置，请检查用户目录写入权限。", warning: true);
        }
    }

    private void ClearMirrorClicked(object? sender, RoutedEventArgs e)
    {
        try
        {
            MirrorPrefixInput.Text = "";
            SaveSettings(settings with { DownloadMirrorPrefix = null });
            ShowMirrorFeedback("已清空镜像设置，将直接从 GitHub 官方源下载。", warning: false);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowMirrorFeedback("无法清空镜像设置。", warning: true);
        }
    }

    private void ShowMirrorFeedback(string message, bool warning)
    {
        MirrorFeedbackText.Text = message;
        MirrorFeedbackText.Foreground = ResolveBrush(warning ? "Warning" : "Ready");
        MirrorFeedbackText.IsVisible = true;
    }

    private string GetEffectiveUpdateRepository()
    {
        try
        {
            return AppUpdateService.NormalizeRepository(settings.UpdateRepository);
        }
        catch (ArgumentException)
        {
            return AppUpdateService.DefaultRepository;
        }
    }

    private void InitializeUpdates()
    {
        AppVersionText.Text = $"RemoteDesk {CurrentAppVersion}";
        UpdateRepoInput.Text = GetEffectiveUpdateRepository();
        updateTimer.Tick += async (_, _) => await SafeCheckUpdatesAsync(userInitiated: false);
        updateTimer.Start();
    }

    private void SaveUpdateRepoClicked(object? sender, RoutedEventArgs e)
    {
        try
        {
            var normalized = AppUpdateService.NormalizeRepository(UpdateRepoInput.Text);
            SaveSettings(settings with { UpdateRepository = normalized });
            UpdateRepoInput.Text = normalized;
            ResetCachedUpdateState();
            ShowUpdateRepoFeedback($"已保存更新仓库：{normalized}", warning: false);
        }
        catch (ArgumentException error)
        {
            ShowUpdateRepoFeedback(error.Message, warning: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowUpdateRepoFeedback("无法保存更新仓库设置。", warning: true);
        }
    }

    private void ResetUpdateRepoClicked(object? sender, RoutedEventArgs e)
    {
        try
        {
            SaveSettings(settings with { UpdateRepository = null });
            UpdateRepoInput.Text = AppUpdateService.DefaultRepository;
            ResetCachedUpdateState();
            ShowUpdateRepoFeedback($"已恢复默认仓库：{AppUpdateService.DefaultRepository}", warning: false);
        }
        catch
        {
        }
    }

    private void OpenUpdateReleasePageClicked(object? sender, RoutedEventArgs e)
    {
        var url = latestReleaseResult?.ReleasePageUrl ?? AppUpdateService.BuildReleasesPageUrl(GetEffectiveUpdateRepository());
        if (!TryOpenExternalTarget(url, out var err))
            ShowStatus($"无法打开浏览器，请手动访问 {url}（{err}）。", warning: true);
    }

    private async void UpdateClicked(object? sender, RoutedEventArgs e)
    {
        if (latestReleaseResult is { IsUpdateAvailable: true } availableRelease)
        {
            if (availableRelease.SetupAsset is { } debAsset)
            {
                await DownloadDebPackageAsync(debAsset);
                return;
            }
            OpenUpdateReleasePageClicked(sender, e);
            return;
        }

        await SafeCheckUpdatesAsync(userInitiated: true);
    }

    private async Task SafeCheckUpdatesAsync(bool userInitiated)
    {
        if (isCheckingOrDownloadingUpdate)
            return;

        isCheckingOrDownloadingUpdate = true;
        UpdateButton.IsEnabled = false;
        UpdateProgressPanel.IsVisible = false;

        updateCts?.Cancel();
        updateCts?.Dispose();
        var cts = new CancellationTokenSource();
        updateCts = cts;

        try
        {
            var repo = GetEffectiveUpdateRepository();
            UpdateStatusText.Text = $"正在检查 {repo} 最新 GitHub Release…";

            var result = await updateService.CheckLatestReleaseAsync(CurrentAppVersion, repo, cts.Token);
            cts.Token.ThrowIfCancellationRequested();

            latestReleaseResult = result;
            ApplyReleaseNotesPreview(result);

            if (!result.IsUpdateAvailable)
            {
                UpdateStatusText.Text = string.IsNullOrEmpty(result.TagName)
                    ? $"当前已是最新版本（{CurrentAppVersion}）。"
                    : $"当前已是最新版本（当前 {CurrentAppVersion}，仓库最新 {result.TagName}）。";
                UpdateButton.Content = "检查更新";
                if (userInitiated)
                    ShowStatus($"当前 RemoteDesk {CurrentAppVersion} 已是最新版本。");
                return;
            }

            if (result.SetupAsset is not null)
            {
                var sizeMb = result.SetupAsset.SizeBytes > 0
                    ? $"，约 {result.SetupAsset.SizeBytes / (1024.0 * 1024.0):0.0} MB"
                    : "";
                UpdateStatusText.Text = $"发现新版本 {result.TagName}（{result.SetupAsset.Name}{sizeMb}），点击「下载更新包」获取安装指令。";
                UpdateButton.Content = "下载更新包";
            }
            else
            {
                UpdateStatusText.Text = $"发现新版本 {result.TagName}，可点击「打开发布页」手动下载。";
                UpdateButton.Content = "打开发布页";
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (Exception error) when (error is HttpRequestException or IOException or JsonException or ArgumentException or InvalidOperationException)
        {
            UpdateStatusText.Text = userInitiated
                ? $"检查更新失败：{error.Message}"
                : "暂未能连接 GitHub 检查更新，可点击「检查更新」重试。";
            UpdateButton.Content = "检查更新";
        }
        finally
        {
            UpdateProgressPanel.IsVisible = false;
            isCheckingOrDownloadingUpdate = false;
            UpdateButton.IsEnabled = true;
        }
    }

    private async Task DownloadDebPackageAsync(ReleaseAssetInfo asset)
    {
        if (isCheckingOrDownloadingUpdate)
            return;

        isCheckingOrDownloadingUpdate = true;
        UpdateButton.IsEnabled = false;
        UpdateProgressPanel.IsVisible = true;
        UpdateProgressStageText.Text = "正在下载安装包…";
        UpdateProgressPercentText.Text = "";
        UpdateProgressBar.IsIndeterminate = true;

        updateCts?.Cancel();
        updateCts?.Dispose();
        var cts = new CancellationTokenSource();
        updateCts = cts;

        var progress = new Progress<UpdateDownloadProgress>(p =>
        {
            Dispatcher.UIThread.Post(() =>
            {
                UpdateProgressStageText.Text = p.Stage;
                if (p.Percentage is { } pct)
                {
                    UpdateProgressBar.IsIndeterminate = false;
                    UpdateProgressBar.Value = Math.Clamp(pct, 0, 100);
                    UpdateProgressPercentText.Text = $"{pct:0}%";
                }
                else
                {
                    UpdateProgressBar.IsIndeterminate = true;
                    UpdateProgressPercentText.Text = "";
                }
            });
        });

        try
        {
            var downloadedPath = await updateService.DownloadInstallerAsync(asset, settings.DownloadMirrorPrefix, progress, cts.Token);
            var hint = downloadedPath.EndsWith(".deb", StringComparison.OrdinalIgnoreCase)
                ? AppUpdateService.BuildLinuxDebInstallHint(downloadedPath)
                : $"tar -xzf \"{downloadedPath}\"";
            UpdateDebCommandBox.Text = hint;
            UpdateDebHintBox.IsVisible = true;
            UpdateStatusText.Text = $"已下载到 {downloadedPath}，请在终端执行以下命令完成安装：";
            ShowStatus($"更新包已下载：{downloadedPath}");
        }
        catch (Exception error) when (error is HttpRequestException or IOException or InvalidDataException or InvalidOperationException or ArgumentException)
        {
            UpdateStatusText.Text = $"下载更新失败：{error.Message}";
            ShowStatus($"下载更新失败：{error.Message}", warning: true);
        }
        finally
        {
            UpdateProgressPanel.IsVisible = false;
            isCheckingOrDownloadingUpdate = false;
            UpdateButton.IsEnabled = true;
        }
    }

    private async void CopyDebInstallHintClicked(object? sender, RoutedEventArgs e)
    {
        if (!string.IsNullOrWhiteSpace(UpdateDebCommandBox.Text))
            await CopyTextToClipboardAsync(UpdateDebCommandBox.Text, "更新安装命令");
    }

    private void ApplyReleaseNotesPreview(ReleaseCheckResult result)
    {
        if (string.IsNullOrWhiteSpace(result.ReleaseNotes))
        {
            UpdateReleaseNotesBorder.IsVisible = false;
            return;
        }

        UpdateReleaseTitle.Text = string.IsNullOrWhiteSpace(result.ReleaseName)
            ? $"最新版本 {result.TagName}"
            : $"{result.ReleaseName} 更新说明";
        UpdateReleaseNotesText.Text = result.ReleaseNotes.Length > 360
            ? result.ReleaseNotes[..360].TrimEnd() + "…"
            : result.ReleaseNotes;
        UpdateReleaseNotesBorder.IsVisible = true;
    }

    private void ResetCachedUpdateState()
    {
        latestReleaseResult = null;
        UpdateDebHintBox.IsVisible = false;
        UpdateReleaseNotesBorder.IsVisible = false;
        UpdateButton.Content = "检查更新";
    }

    private void ShowUpdateRepoFeedback(string message, bool warning)
    {
        UpdateRepoFeedback.Text = message;
        UpdateRepoFeedback.Foreground = ResolveBrush(warning ? "Warning" : "Ready");
        UpdateRepoFeedback.IsVisible = true;
    }
}
