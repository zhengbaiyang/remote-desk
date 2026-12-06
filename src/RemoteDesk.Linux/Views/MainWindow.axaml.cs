using System.Diagnostics;
using System.Text.Json;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Media;
using Avalonia.Threading;

namespace RemoteDesk.Linux.Views;

public partial class MainWindow : Window
{
    private enum AppPage
    {
        Remote,
        Network,
        Host,
        Engines,
    }

    private readonly SettingsStore store = new();
    private readonly EngineManager engineManager = new();
    private readonly LinuxDesktopSessionInfo desktopSession = LinuxDesktopSessionInfo.DetectCurrent();
    private LinuxLocalPeerHost? localHostPeerHost;

    private AppSettings settings = new();
    private AppPage currentPage = AppPage.Remote;
    private bool isSyncingThemeToggle;
    private bool isSyncingPrefsToggles;
    private bool isSyncingStreamUi;
    private bool isSyncingHostToggle;
    private bool isRefreshingDevices;
    private bool isRenamingDevice;

    public MainWindow()
    {
        InitializeComponent();

        if (OperatingSystem.IsLinux())
            localHostPeerHost = new LinuxLocalPeerHost();

        InitializeEngineHub();

        try
        {
            settings = store.Load();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or ArgumentException)
        {
            ShowStatus("无法读取之前的设置，已使用默认配置。你可以重新添加电脑。", warning: true);
        }

        ApplyTheme(settings.UseDarkTheme);
        SyncMirrorInputFromSettings();
        SyncSessionPrefsToggles();
        InitializeAccount();
        InitializeNetwork();
        InitializeUpdates();
        RefreshSessionTypeBanner();
        RefreshDevices(0);
        RefreshLocalIdentityBadges();
        RefreshAllEngines();
        RefreshHostAndNetworkInfo();

        Opened += async (_, _) => await OnMainWindowLoadedAsync();
        Activated += (_, _) =>
        {
            RefreshAllEngines();
            if (currentPage == AppPage.Host)
                _ = RefreshHostStatusAsync();
            else if (currentPage == AppPage.Network)
                _ = RefreshDaemonAndEasyTierAsync();
        };
        Closed += (_, _) =>
        {
            var teardownTasks = new List<Task>();
            foreach (var win in activeStreamWindows.Values.ToArray())
            {
                try { win.Close(); } catch { }
                if (win.TeardownTask is { IsCompleted: false } teardownTask)
                    teardownTasks.Add(teardownTask);
            }
            activeStreamWindows.Clear();
            activeStreamDeviceKeys.Clear();
            Volatile.Write(ref activeStreamCount, 0);

            if (teardownTasks.Count > 0)
            {
                try
                {
                    Task.Run(() => Task.WhenAll(teardownTasks)).Wait(TimeSpan.FromMilliseconds(2500));
                }
                catch
                {
                }
            }

            localHostPeerHost?.SetControllingState(false);
            try
            {
                Task.Run(async () =>
                {
                    using var cts = new CancellationTokenSource(TimeSpan.FromMilliseconds(1500));
                    await LinuxAgentIpcClient.TrySetControllingStateAsync(false, cancellationToken: cts.Token)
                        .ConfigureAwait(false);
                }).Wait(TimeSpan.FromMilliseconds(1700));
            }
            catch
            {
            }

            localHostPeerHost?.Dispose();
            localHostPeerHost = null;

            accountSyncTimer.Stop();
            updateTimer.Stop();
            updateCts?.Cancel();
            updateCts?.Dispose();
            easyTierQueryCts?.Cancel();
            easyTierQueryCts?.Dispose();
        };
    }

    private async Task OnMainWindowLoadedAsync()
    {
        if (activeStreamWindows.Count == 0)
        {
            Volatile.Write(ref activeStreamCount, 0);
            try
            {
                await UpdateLocalControllingStateAsync(isControlling: false, timeout: TimeSpan.FromSeconds(2));
            }
            catch
            {
            }
        }

        try
        {
            await TryAutoStartEasyTierOnLaunchAsync();
        }
        catch
        {
        }

        try
        {
            await TryAutoSyncOnLaunchAsync();
        }
        catch
        {
        }

        await SafeCheckUpdatesAsync(userInitiated: false);
    }

    private void ShowRemotePageClicked(object? sender, RoutedEventArgs e) => NavigateTo(AppPage.Remote);

    private void ShowNetworkPageClicked(object? sender, RoutedEventArgs e)
    {
        NavigateTo(AppPage.Network);
        _ = RefreshEasyTierStatusAsync();
    }

    private void ShowHostPageClicked(object? sender, RoutedEventArgs e)
    {
        NavigateTo(AppPage.Host);
        RefreshHostAndNetworkInfo();
    }

    private void ShowEnginesPageClicked(object? sender, RoutedEventArgs e)
    {
        NavigateTo(AppPage.Engines);
        RefreshAllEngines();
    }

    private void NavigateTo(AppPage page)
    {
        currentPage = page;
        RemoteControlPage.IsVisible = page == AppPage.Remote;
        NetworkNodesPage.IsVisible = page == AppPage.Network;
        LocalHostPage.IsVisible = page == AppPage.Host;
        EnginesSettingsPage.IsVisible = page == AppPage.Engines;

        RemoteNav.Tag = page == AppPage.Remote ? "Selected" : null;
        NetworkNav.Tag = page == AppPage.Network ? "Selected" : null;
        HostNav.Tag = page == AppPage.Host ? "Selected" : null;
        EnginesNav.Tag = page == AppPage.Engines ? "Selected" : null;

        ShowStatus("");
    }

    private void SaveSettings(AppSettings updated)
    {
        store.Save(updated);
        settings = updated;
    }

    private void ShowStatus(string message, bool warning = false)
    {
        StatusMessage.Text = message;
        StatusMessage.Foreground = ResolveBrush(warning ? "Warning" : "Ink");
        StatusBanner.IsVisible = !string.IsNullOrEmpty(message);
    }

    private void DismissStatusClicked(object? sender, RoutedEventArgs e) => ShowStatus("");

    private void ShowEditorMessage(string message, bool warning = false)
    {
        EditorMessage.Text = message;
        EditorMessage.Foreground = ResolveBrush(warning ? "Warning" : "Muted");
    }

    private void ToggleThemeClicked(object? sender, RoutedEventArgs e) => SetDarkTheme(!settings.UseDarkTheme);

    private void SettingsThemeToggled(object? sender, RoutedEventArgs e)
    {
        if (isSyncingThemeToggle)
            return;

        SetDarkTheme(SettingsThemeToggle.IsChecked == true);
    }

    private void SetDarkTheme(bool dark)
    {
        var updated = settings with { UseDarkTheme = dark };
        settings = updated;
        ApplyTheme(dark);
        try
        {
            store.Save(updated);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowStatus("外观已切换，但无法保存到磁盘，请检查本机用户目录写入权限。", warning: true);
        }
    }

    private void ApplyTheme(bool dark)
    {
        App.ApplyTheme(dark);
        ThemeButton.Content = dark ? "☀" : "☾";
        ToolTip.SetTip(ThemeButton, dark ? "切换到浅色外观" : "切换到深色外观");

        isSyncingThemeToggle = true;
        try
        {
            SettingsThemeToggle.IsChecked = dark;
        }
        finally
        {
            isSyncingThemeToggle = false;
        }
    }

    private void SyncSessionPrefsToggles()
    {
        isSyncingPrefsToggles = true;
        try
        {
            AutoMatchResToggle.IsChecked = settings.AutoMatchResolution;
            AutoSyncClipboardToggle.IsChecked = settings.AutoSyncClipboard;
        }
        finally
        {
            isSyncingPrefsToggles = false;
        }
    }

    private void SessionPrefsToggled(object? sender, RoutedEventArgs e)
    {
        if (isSyncingPrefsToggles)
            return;

        var autoRes = AutoMatchResToggle.IsChecked ?? true;
        var autoClip = AutoSyncClipboardToggle.IsChecked ?? true;
        try
        {
            SaveSettings(settings with
            {
                AutoMatchResolution = autoRes,
                AutoSyncClipboard = autoClip,
            });
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            ShowStatus($"无法保存偏好设置：{error.Message}", warning: true);
        }
    }

    private IBrush ResolveBrush(string key)
    {
        if (Application.Current?.TryFindResource(key, ActualThemeVariant, out var res) == true && res is IBrush brush)
            return brush;
        return Brushes.Gray;
    }

    private static void SetBadge(Border badge, TextBlock text, string label, string backgroundKey, string foregroundKey)
    {
        text.Text = label;
        if (Application.Current?.TryFindResource(backgroundKey, out var bg) == true && bg is IBrush bgBrush)
            badge.Background = bgBrush;
        if (Application.Current?.TryFindResource(foregroundKey, out var fg) == true && fg is IBrush fgBrush)
            text.Foreground = fgBrush;
    }

    private async Task CopyTextToClipboardAsync(string value, string label)
    {
        if (string.IsNullOrWhiteSpace(value))
            return;

        try
        {
            var clipboard = TopLevel.GetTopLevel(this)?.Clipboard;
            if (clipboard is not null)
            {
                await clipboard.SetTextAsync(value);
                ShowStatus($"已复制{label}：{value}");
                return;
            }
            ShowStatus("当前会话无法访问剪贴板。", warning: true);
        }
        catch (Exception ex)
        {
            ShowStatus($"复制{label}失败：{ex.Message}", warning: true);
        }
    }

    private static void OpenUrlOrFileInLinuxBrowser(string target)
    {
        using var process = Process.Start(new ProcessStartInfo(OperatingSystem.IsLinux() ? "xdg-open" : target)
        {
            UseShellExecute = !OperatingSystem.IsLinux(),
        });
        if (OperatingSystem.IsLinux() && process is null)
            throw new InvalidOperationException("无法启动 xdg-open。");
    }

    private static bool TryOpenExternalTarget(string target, out string? error)
    {
        try
        {
            if (OperatingSystem.IsLinux())
            {
                var psi = new ProcessStartInfo("xdg-open")
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                };
                psi.ArgumentList.Add(target);
                using var _ = Process.Start(psi);
            }
            else
            {
                using var _ = Process.Start(new ProcessStartInfo(target) { UseShellExecute = true });
            }
            error = null;
            return true;
        }
        catch (Exception ex)
        {
            error = ex.Message;
            return false;
        }
    }
}
