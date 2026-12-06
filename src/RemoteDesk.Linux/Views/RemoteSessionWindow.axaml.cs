using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using RemoteDesk.Linux.Streaming;

namespace RemoteDesk.Linux.Views;

internal sealed record AgentPeerSessionContext(
    int AgentPort,
    string AgentAuthKey);

internal sealed record RemoteSessionLockContext(
    string LocalDeviceKey,
    string LocalDeviceName,
    string? TargetDeviceKey,
    string? SyncServerUrl,
    string? SyncSessionToken,
    string? SyncServerCertThumbprint,
    Action<IReadOnlyList<SyncedDeviceInfo>>? OnSyncedDevicesUpdated,
    Func<string, CancellationToken, Task>? OnRenewLocalControllingLeaseAsync = null);

public partial class RemoteSessionWindow : Window
{
    private const int MaxClipboardTextLength = 1_000_000;
    private const int MaxClipboardImagePngBytes = 8 * 1024 * 1024;

    private readonly DeviceProfile _device;
    private readonly string _targetHost;
    private readonly string _linkHint;
    private readonly Func<StreamOptions, Task>? _onStreamOptionsChanged;
    private readonly AgentPeerSessionContext? _peerContext;
    private readonly RemoteSessionLockContext? _lockContext;
    private readonly Action<bool, bool>? _onSessionPrefsChanged;
    private readonly string _sessionId = Guid.NewGuid().ToString("N");
    private readonly SemaphoreSlim _uploadLock = new(1, 1);
    private readonly LinuxDesktopSessionInfo _desktopInfo = LinuxDesktopSessionInfo.DetectCurrent();

    private readonly DispatcherTimer _clipboardPollTimer = new() { Interval = TimeSpan.FromMilliseconds(1200) };
    private readonly DispatcherTimer _sessionHeartbeatTimer = new() { Interval = TimeSpan.FromSeconds(15) };
    private readonly DispatcherTimer _connectWatchdogTimer = new() { Interval = TimeSpan.FromSeconds(20) };
    private readonly DispatcherTimer _firstFrameWatchdogTimer = new() { Interval = TimeSpan.FromSeconds(10) };
    private readonly DispatcherTimer _powerConfirmResetTimer = new() { Interval = TimeSpan.FromSeconds(4) };
    private readonly DispatcherTimer _toastHideTimer = new() { Interval = TimeSpan.FromSeconds(3.2) };
    private readonly DispatcherTimer _capsuleAutoHideTimer = new() { Interval = TimeSpan.FromMilliseconds(1400) };

    private StreamOptions _currentOptions;
    private StreamPresetKind _pendingPreset;
    private GameStreamIdentity? _identity;
    private GameStreamClient? _gsClient;
    private AgentPeerClient? _peerClient;
    private SyncApiClient? _syncApiClient;
    private LinuxNativeStreamSession? _activeSession;
    private CancellationTokenSource? _connectCts;
    private Task _teardownTask = Task.CompletedTask;
    private int _connectionGeneration;
    private int _watchdogGeneration;

    private bool _isFullscreen;
    private WindowState _savedWindowState = WindowState.Normal;
    private bool _isMuted;
    private bool _isHudVisible;
    private bool _isClosing;
    private bool _hasConnectedOnce;
    private bool _firstFrameReceived;
    private bool _suppressPopupUiSync;
    private bool _isPointerInCapsule;

    private bool _autoMatchResolution;
    private bool _clipboardSyncEnabled;
    private bool _privacyEnabled;
    private bool _displayOverrideApplied;
    private bool _displayApplyAttempted;
    private bool _clipboardPollInFlight;
    private string? _lastClipboardSha256;
    private string? _pendingPowerConfirmAction;
    private bool _syncLockAcquired;
    private bool _peerLockAcquired;
    private bool _sessionHeartbeatInFlight;

    internal Task TeardownTask => _teardownTask;
    internal string SessionId => _sessionId;

    public RemoteSessionWindow()
        : this(DeviceProfile.Create("远程主机", "127.0.0.1"), "127.0.0.1", "直连", null)
    {
    }

    internal RemoteSessionWindow(
        DeviceProfile device,
        string targetHost,
        string? linkTypeHint,
        Func<StreamOptions, Task>? onStreamOptionsChanged = null,
        AgentPeerSessionContext? peerContext = null,
        bool autoMatchResolution = true,
        bool autoSyncClipboard = true,
        Action<bool, bool>? onSessionPrefsChanged = null,
        RemoteSessionLockContext? lockContext = null)
    {
        ArgumentNullException.ThrowIfNull(device);
        if (string.IsNullOrWhiteSpace(targetHost))
            throw new ArgumentException("缺少目标主机地址。", nameof(targetHost));

        InitializeComponent();

        _device = device;
        _targetHost = targetHost.Trim();
        _linkHint = string.IsNullOrWhiteSpace(linkTypeHint) ? "直连" : linkTypeHint.Trim();
        _onStreamOptionsChanged = onStreamOptionsChanged;
        _peerContext = peerContext;
        _lockContext = lockContext;
        _autoMatchResolution = autoMatchResolution;
        _clipboardSyncEnabled = autoSyncClipboard;
        _onSessionPrefsChanged = onSessionPrefsChanged;

        if (_peerContext is not null)
            _peerClient = new AgentPeerClient();
        if (_lockContext is { SyncServerUrl.Length: > 0, SyncSessionToken.Length: > 0, TargetDeviceKey.Length: > 0 })
            _syncApiClient = new SyncApiClient();

        _currentOptions = StreamOptions.Normalize(device.Stream);
        _pendingPreset = _currentOptions.Preset;

        Title = $"RemoteDesk · {device.Name} ({_targetHost})";
        ToolbarDeviceName.Text = device.Name;
        ToolbarLinkBadge.Text = _linkHint;
        UpdateQualitySummaryButton();
        SyncQualityPopupControls(_currentOptions);
        UpdateCodecCapabilityHint();
        ApplyPeerCapabilityUi();

        VideoSurface.InputModeChanged += OnVideoSurfaceInputModeChanged;
        VideoSurface.FullscreenToggleRequested += ToggleFullscreen;
        VideoSurface.DisconnectRequested += Close;
        VideoSurface.HelpToggleRequested += ToggleHelpPopover;
        VideoSurface.FilesDropped += paths => _ = UploadFilesAsync(paths);

        AddHandler(DragDrop.DragOverEvent, OnWindowDragOver);
        AddHandler(DragDrop.DropEvent, OnWindowDrop);

        _clipboardPollTimer.Tick += async (_, _) => await SyncBidirectionalClipboardTickAsync();
        _sessionHeartbeatTimer.Tick += async (_, _) => await HeartbeatSessionLocksAsync();
        _connectWatchdogTimer.Tick += async (_, _) => await HandleWatchdogTimeoutAsync(
            "连接远程桌面超时",
            "建立 RTSP / ENet 媒体通道超过 20 秒无响应。请检查目标主机网络与端口（47984/47989/47998-48010）后重试。");
        _firstFrameWatchdogTimer.Tick += async (_, _) => await HandleWatchdogTimeoutAsync(
            "等待远程首帧画面超时",
            "已建立媒体通道，但 10 秒内未收到首帧画面。可能是目标端编码器或 Sunshine 捕获异常，请重试或重置目标端远控状态。");
        _powerConfirmResetTimer.Tick += (_, _) => ResetPowerConfirmButtons();
        _toastHideTimer.Tick += (_, _) =>
        {
            _toastHideTimer.Stop();
            ToastBanner.IsVisible = false;
        };
        _capsuleAutoHideTimer.Tick += (_, _) =>
        {
            _capsuleAutoHideTimer.Stop();
            if (_isFullscreen && !_isPointerInCapsule && !HasOpenPopover())
                SetFullscreenCapsuleExpanded(false);
        };

        KeyDown += OnWindowKeyDown;
        Opened += OnWindowOpened;
        Activated += (_, _) =>
        {
            if (!HasOpenPopover() && !_isClosing)
                VideoSurface.FocusVideoSurface();
        };
        Deactivated += (_, _) => VideoSurface.ReleaseCaptureForDeactivation();
        Closing += OnWindowClosing;
    }

    private void ApplyPeerCapabilityUi()
    {
        var hasPeer = _peerContext is not null;
        UploadFilesBtn.IsEnabled = hasPeer;
        ClipboardSyncBtn.IsEnabled = hasPeer;
        PrivacyBtn.IsEnabled = hasPeer;
        PowerLockBtn.IsEnabled = hasPeer;
        PowerRestartBtn.IsEnabled = hasPeer;
        PowerShutdownBtn.IsEnabled = hasPeer;
        PopupAutoMatchResCheck.IsEnabled = hasPeer;
        PopupRestoreResBtn.IsEnabled = hasPeer;

        UpdateClipboardUi();
        UpdatePrivacyUi();
    }

    private async void OnWindowOpened(object? sender, EventArgs e)
    {
        if (_peerContext is not null && _clipboardSyncEnabled)
            _clipboardPollTimer.Start();

        VideoSurface.FocusVideoSurface();
        await StartOrReconnectAsync(cancelExistingRemoteSession: false);
    }

    private async Task StartOrReconnectAsync(bool cancelExistingRemoteSession)
    {
        var gen = Interlocked.Increment(ref _connectionGeneration);
        _connectWatchdogTimer.Stop();
        _firstFrameWatchdogTimer.Stop();
        _firstFrameReceived = false;

        CancellationTokenSource? oldCts;
        LinuxNativeStreamSession? oldSession;
        lock (this)
        {
            oldCts = _connectCts;
            _connectCts = new CancellationTokenSource();
            oldSession = _activeSession;
            _activeSession = null;
            VideoSurface.Session = null;
        }

        try { oldCts?.Cancel(); } catch { }
        oldCts?.Dispose();

        var ct = _connectCts.Token;
        var launchedRemoteStream = false;

        SetConnectingStatus("正在初始化原生串流引擎…", $"目标主机 {_targetHost} · {_currentOptions.Width}×{_currentOptions.Height} @ {_currentOptions.Fps}fps");

        if (oldSession is not null)
        {
            await Task.Run(() =>
            {
                try { oldSession.Dispose(); } catch { }
            });
        }

        try
        {
            _identity ??= GameStreamIdentity.LoadOrCreate();
            _gsClient ??= new GameStreamClient(_identity);

            var needAcquireLocks = !cancelExistingRemoteSession || (!_syncLockAcquired && !_peerLockAcquired);
            if (needAcquireLocks)
            {
                SetConnectingStatus("正在锁定远控独占会话…", $"核验 {_device.Name} 当前未被其他设备远控");
                var (syncOk, syncErr) = await AcquireSyncLockAsync(ct);
                if (!syncOk)
                {
                    await CleanupFailedOrEndedSessionAsync(restoreDisplay: false);
                    SetErrorStatus("该设备当前不可被远控", syncErr ?? "目标设备正处于远控会话中。");
                    return;
                }

                var (peerOk, peerErr) = await AcquirePeerLockAsync(ct);
                if (!peerOk)
                {
                    await CleanupFailedOrEndedSessionAsync(restoreDisplay: false);
                    SetErrorStatus("该设备当前不可被远控", peerErr ?? "目标设备当前正处于远控会话中。");
                    return;
                }

                _sessionHeartbeatTimer.Start();
            }

            if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
                return;

            if (cancelExistingRemoteSession)
                await _gsClient.CancelSessionAsync(_targetHost, ct);

            if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
                return;

            if (_peerContext is not null && _peerClient is not null && _autoMatchResolution)
            {
                _displayApplyAttempted = true;
                SetConnectingStatus("正在匹配远程显示器分辨率…", $"{_currentOptions.Width}×{_currentOptions.Height} @ {_currentOptions.Fps}Hz");
                var dispRes = await _peerClient.ApplyDisplayModeAsync(
                    _targetHost,
                    _peerContext.AgentPort,
                    _peerContext.AgentAuthKey,
                    _currentOptions.Width,
                    _currentOptions.Height,
                    _currentOptions.Fps,
                    _sessionId,
                    ct);
                if (dispRes.Ok && (dispRes.Changed || dispRes.Original is not null))
                {
                    _displayOverrideApplied = true;
                }
                if (dispRes.Ok && dispRes.Changed)
                {
                    if (!string.IsNullOrWhiteSpace(dispRes.Message))
                        ShowToast(dispRes.Message);
                    await Task.Delay(350, ct);
                }
            }

            if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
                return;

            SetConnectingStatus($"正在探测 {_device.Name}…", $"查询主机信息 ({_targetHost}:47984/47989)");
            var serverInfo = await _gsClient.GetServerInfoAsync(_targetHost, ct);

            if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
                return;

            if (_peerContext is null && !_syncLockAcquired && !cancelExistingRemoteSession && serverInfo.CurrentGameId != 0)
            {
                await CleanupFailedOrEndedSessionAsync(restoreDisplay: true);
                SetErrorStatus("目标设备正被远控", "目标主机当前已存在活跃远控会话，暂不可被其他设备远控。");
                return;
            }

            if (serverInfo.PairStatus != 1)
            {
                if (_peerContext is not null && _peerClient is not null)
                {
                    SetConnectingStatus($"正在自动完成 {_device.Name} 安全配对…", "同账号零 PIN 静默授权中");
                    var autoPair = new AutoPairOrchestrator(_peerClient);
                    var localHostName = HostServiceManager.GetLocalNetworkInfo().HostName;
                    var pairRes = await autoPair.NativeAutoPairAsync(
                        _gsClient,
                        _targetHost,
                        _peerContext.AgentPort,
                        _peerContext.AgentAuthKey,
                        localHostName,
                        securityPin: null,
                        ct);

                    if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
                        return;

                    if (pairRes.Status is AutoPairStatus.NeedSecurityPin or AutoPairStatus.InvalidSecurityPin)
                    {
                        await CleanupFailedOrEndedSessionAsync(restoreDisplay: true);
                        SetErrorStatus(
                            "需要输入目标电脑独立安全密码",
                            "请返回设备列表重新点击「一键高刷连接」，在密码框输入独立安全密码完成首次验证。");
                        return;
                    }

                    if (!pairRes.IsSuccess)
                    {
                        await CleanupFailedOrEndedSessionAsync(restoreDisplay: true);
                        SetErrorStatus("自动配对失败", pairRes.Message);
                        return;
                    }

                    serverInfo = await _gsClient.GetServerInfoAsync(_targetHost, ct);
                }
                else
                {
                    await CleanupFailedOrEndedSessionAsync(restoreDisplay: true);
                    SetErrorStatus("目标主机尚未配对", "请返回设备列表选中该设备并点击「配对设备」。");
                    return;
                }
            }

            SetConnectingStatus("正在获取远程桌面会话…", "读取 Sunshine 应用列表");
            var apps = await _gsClient.GetAppListAsync(_targetHost, ct);
            var targetApp =
                apps.FirstOrDefault(a => string.Equals(a.Title, _device.StreamAppName, StringComparison.OrdinalIgnoreCase)) ??
                apps.FirstOrDefault(a => string.Equals(a.Title, "Desktop", StringComparison.OrdinalIgnoreCase)) ??
                apps.FirstOrDefault();

            if (targetApp is null)
            {
                await CleanupFailedOrEndedSessionAsync(restoreDisplay: true);
                SetErrorStatus("未找到可串流的应用", "请检查目标电脑 Sunshine 配置，确保包含「Desktop」应用。");
                return;
            }

            // When we hold the exclusive peer/sync lock and Sunshine still reports a stale currentgame != 0,
            // prefer /cancel + fresh /launch to avoid hanging on an orphaned session.
            var hasExclusiveLock = _peerLockAcquired || _syncLockAcquired;
            var shouldResume = serverInfo.CurrentGameId == targetApp.Id;
            if (serverInfo.CurrentGameId != 0 && hasExclusiveLock && !cancelExistingRemoteSession)
            {
                SetConnectingStatus("正在清理目标端残留串流会话…", "重置上次异常断开的 Sunshine 会话");
                await _gsClient.CancelSessionAsync(_targetHost, ct);
                await Task.Delay(250, ct);
                shouldResume = false;
            }

            if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
                return;

            SetConnectingStatus(
                shouldResume ? $"正在恢复 {targetApp.Title}" : $"正在启动 {targetApp.Title}",
                $"{_currentOptions.Width}×{_currentOptions.Height} @ {_currentOptions.Fps}fps · {_currentOptions.BitrateMbps} Mbps");

            GameStreamLaunchResult launchResult;
            if (shouldResume)
            {
                try
                {
                    launchResult = await _gsClient.LaunchOrResumeAsync(
                        _targetHost,
                        targetApp.Id,
                        _currentOptions.Width,
                        _currentOptions.Height,
                        _currentOptions.Fps,
                        resumeIfRunning: true,
                        ct);
                }
                catch (Exception) when (!ct.IsCancellationRequested && !_isClosing && gen == Volatile.Read(ref _connectionGeneration))
                {
                    SetConnectingStatus("恢复会话失败，正在重新启动桌面…", "自动清理并重新拉起 Sunshine 会话");
                    await _gsClient.CancelSessionAsync(_targetHost, ct);
                    await Task.Delay(250, ct);
                    launchResult = await _gsClient.LaunchOrResumeAsync(
                        _targetHost,
                        targetApp.Id,
                        _currentOptions.Width,
                        _currentOptions.Height,
                        _currentOptions.Fps,
                        resumeIfRunning: false,
                        ct);
                }
            }
            else
            {
                launchResult = await _gsClient.LaunchOrResumeAsync(
                    _targetHost,
                    targetApp.Id,
                    _currentOptions.Width,
                    _currentOptions.Height,
                    _currentOptions.Fps,
                    resumeIfRunning: false,
                    ct);
            }

            if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
                return;

            launchedRemoteStream = true;

            var supportedMask = await Task.Run(LinuxNativeStreamBridge.QuerySupportedCodecs, ct);
            if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
                return;

            var (nativeCodecId, _, fellBack) = StreamViewportMapper.ResolveEffectiveCodec(_currentOptions.Codec, supportedMask);
            if (fellBack)
                ShowToast("本机不支持所选编码，已自动回退至 H.264");

            var session = new LinuxNativeStreamSession();
            AttachSessionHandlers(session, gen);

            lock (this)
            {
                if (_isClosing || gen != Volatile.Read(ref _connectionGeneration))
                {
                    _ = Task.Run(() =>
                    {
                        try { session.Dispose(); } catch { }
                    });
                    return;
                }
                _activeSession = session;
            }

            VideoSurface.UpdateStreamDimensions(_currentOptions.Width, _currentOptions.Height);
            VideoSurface.Session = session;

            var (vpW, vpH) = VideoSurface.GetCurrentPixelSize();
            var isRemoteNet = !_linkHint.Contains("局域网", StringComparison.Ordinal);
            var streamOpts = _currentOptions;
            var initialMuted = _isMuted;

            SetConnectingStatus("正在建立加密音视频通道…", "握手 RTSP / ENet 媒体传输流");
            StartConnectWatchdog(gen);

            await Task.Run(() =>
            {
                if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
                    return;

                session.Start(
                    vpW,
                    vpH,
                    _targetHost,
                    serverInfo,
                    launchResult,
                    streamOpts,
                    nativeCodecId,
                    isRemoteNet);

                session.SetAudioMuted(initialMuted);
            }, ct);

            if (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
            {
                lock (this)
                {
                    if (ReferenceEquals(_activeSession, session))
                    {
                        _activeSession = null;
                        VideoSurface.Session = null;
                    }
                }
                _ = Task.Run(() =>
                {
                    try { session.Dispose(); } catch { }
                });
            }
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested || _isClosing || gen != Volatile.Read(ref _connectionGeneration))
        {
        }
        catch (TimeoutException ex)
        {
            if (!_isClosing && gen == Volatile.Read(ref _connectionGeneration))
            {
                await CleanupFailedOrEndedSessionAsync(restoreDisplay: true, cancelRemoteStream: launchedRemoteStream);
                SetErrorStatus("连接目标主机超时", ex.Message);
            }
        }
        catch (OperationCanceledException)
        {
            if (!_isClosing && gen == Volatile.Read(ref _connectionGeneration))
            {
                await CleanupFailedOrEndedSessionAsync(restoreDisplay: true, cancelRemoteStream: launchedRemoteStream);
                SetErrorStatus("连接目标主机超时", $"探测目标主机 {_targetHost} (47984/47989) 超时，未收到响应。");
            }
        }
        catch (Exception ex)
        {
            if (!_isClosing && gen == Volatile.Read(ref _connectionGeneration))
            {
                await CleanupFailedOrEndedSessionAsync(restoreDisplay: true, cancelRemoteStream: launchedRemoteStream);
                SetErrorStatus("远控连接失败", ex.Message);
            }
        }
    }

    private void StartConnectWatchdog(int generation)
    {
        _watchdogGeneration = generation;
        _firstFrameWatchdogTimer.Stop();
        _connectWatchdogTimer.Stop();
        _connectWatchdogTimer.Start();
    }

    private void StartFirstFrameWatchdog(int generation)
    {
        _watchdogGeneration = generation;
        _connectWatchdogTimer.Stop();
        _firstFrameWatchdogTimer.Stop();
        _firstFrameWatchdogTimer.Start();
    }

    private void MarkFirstFrameReceived()
    {
        if (_firstFrameReceived)
            return;

        _firstFrameReceived = true;
        _connectWatchdogTimer.Stop();
        _firstFrameWatchdogTimer.Stop();
        ToolbarStatusDot.Fill = Brush.Parse("#30D158");
        StatusCard.IsVisible = false;
        VideoSurface.FocusVideoSurface();
        ShowToast(
            VideoSurface.InputMode == ControlInputMode.GameRelativeLock
                ? "已进入游戏锁定模式 · 按 Ctrl+Alt 释放光标"
                : "已连接 · 办公自由模式 · F11 全屏 · Ctrl+Alt+H 查看提示",
            durationMs: 4200);
    }

    private async Task HandleWatchdogTimeoutAsync(string title, string detail)
    {
        _connectWatchdogTimer.Stop();
        _firstFrameWatchdogTimer.Stop();

        if (_isClosing || _watchdogGeneration != Volatile.Read(ref _connectionGeneration))
            return;

        Interlocked.Increment(ref _connectionGeneration);
        try { _connectCts?.Cancel(); } catch { }

        LinuxNativeStreamSession? staleSession;
        lock (this)
        {
            staleSession = _activeSession;
            _activeSession = null;
            VideoSurface.Session = null;
        }

        VideoSurface.SetInputMode(ControlInputMode.OfficeFreePointer, null);
        VideoSurface.ReleaseCaptureForDeactivation();

        if (staleSession is not null)
        {
            await Task.Run(() =>
            {
                try { staleSession.Dispose(); } catch { }
            });
        }

        await CleanupFailedOrEndedSessionAsync(restoreDisplay: true, cancelRemoteStream: true);
        if (!_isClosing)
            SetErrorStatus(title, detail);
    }

    private async Task CleanupFailedOrEndedSessionAsync(bool restoreDisplay, bool cancelRemoteStream = false)
    {
        _connectWatchdogTimer.Stop();
        _firstFrameWatchdogTimer.Stop();
        _sessionHeartbeatTimer.Stop();

        if (cancelRemoteStream && _gsClient is { } gsClient)
        {
            try
            {
                using var cancelCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(2500));
                await gsClient.CancelSessionAsync(_targetHost, cancelCts.Token);
            }
            catch
            {
            }
        }

        if (restoreDisplay &&
            _peerContext is not null &&
            _peerClient is not null &&
            (_displayOverrideApplied || _displayApplyAttempted || _autoMatchResolution))
        {
            try
            {
                using var restoreCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(2500));
                var res = await _peerClient.RestoreDisplayModeAsync(
                    _targetHost,
                    _peerContext.AgentPort,
                    _peerContext.AgentAuthKey,
                    restoreCts.Token);
                if (res.Ok)
                {
                    _displayOverrideApplied = false;
                    _displayApplyAttempted = false;
                }
            }
            catch
            {
            }
        }

        await ReleasePeerLockAsync();
        await ReleaseSyncLockAsync();
    }

    private void AttachSessionHandlers(LinuxNativeStreamSession session, int generation)
    {
        session.StageChanged += (stage, name) =>
        {
            Dispatcher.UIThread.Post(() =>
            {
                if (_isClosing || generation != Volatile.Read(ref _connectionGeneration))
                    return;
                SetConnectingStatus($"正在连接 {_device.Name}", $"握手阶段 {stage}：{name}");
            });
        };

        session.Connected += () =>
        {
            Dispatcher.UIThread.Post(() =>
            {
                if (_isClosing || generation != Volatile.Read(ref _connectionGeneration))
                    return;
                _hasConnectedOnce = true;
                _connectWatchdogTimer.Stop();
                ToolbarStatusDot.Fill = Brush.Parse("#30D158");

                if (!_firstFrameReceived)
                {
                    SetConnectingStatus("已连接 · 等待首帧…", $"正在接收 {_device.Name} 远程视频首帧");
                    StartFirstFrameWatchdog(generation);
                }
                else
                {
                    StatusCard.IsVisible = false;
                    VideoSurface.FocusVideoSurface();
                }
            });
        };

        session.FrameReady += _ =>
        {
            if (!_firstFrameReceived)
            {
                Dispatcher.UIThread.Post(() =>
                {
                    if (_isClosing || generation != Volatile.Read(ref _connectionGeneration) || _firstFrameReceived)
                        return;
                    MarkFirstFrameReceived();
                });
            }
        };

        session.Disconnected += (errorCode, message) =>
        {
            Dispatcher.UIThread.Post(async () =>
            {
                if (_isClosing || generation != Volatile.Read(ref _connectionGeneration))
                    return;
                _connectWatchdogTimer.Stop();
                _firstFrameWatchdogTimer.Stop();
                LinuxNativeStreamSession? ended = null;
                lock (this)
                {
                    if (ReferenceEquals(_activeSession, session))
                    {
                        ended = session;
                        _activeSession = null;
                        VideoSurface.Session = null;
                    }
                }
                if (ended is not null)
                {
                    _ = Task.Run(() =>
                    {
                        try { ended.Dispose(); } catch { }
                    });
                }

                VideoSurface.SetInputMode(ControlInputMode.OfficeFreePointer, null);
                VideoSurface.ReleaseCaptureForDeactivation();
                ToolbarStatusDot.Fill = Brush.Parse("#FF453A");
                var title = errorCode == 0 ? "远控会话已结束" : $"远控连接已断开 ({errorCode})";
                SetErrorStatus(title, message);
                await CleanupFailedOrEndedSessionAsync(restoreDisplay: true);
            });
        };

        session.ConnectionQualityChanged += isPoor =>
        {
            Dispatcher.UIThread.Post(() =>
            {
                if (_isClosing || generation != Volatile.Read(ref _connectionGeneration))
                    return;
                ToolbarStatusDot.Fill = Brush.Parse(isPoor ? "#FF9F0A" : "#30D158");
                if (isPoor)
                    ShowToast("当前网络波动较大，建议在「画质」中适当降低码率");
            });
        };

        session.StatsUpdated += stats =>
        {
            Dispatcher.UIThread.Post(() =>
            {
                if (_isClosing || generation != Volatile.Read(ref _connectionGeneration))
                    return;

                if (!_firstFrameReceived && (stats.RenderedFps > 0 || stats.ReceivedFps > 0))
                    MarkFirstFrameReceived();

                var isPoor = stats.RttMs > 120 || stats.DroppedFrames > 20;
                ToolbarStatusDot.Fill = Brush.Parse(isPoor ? "#FF9F0A" : "#30D158");
                UpdateHudStats(stats);
            });
        };
    }

    private void UpdateHudStats(RdStreamStats stats)
    {
        var mbps = stats.BitrateKbps > 0 ? stats.BitrateKbps / 1000.0 : _currentOptions.BitrateMbps;
        var resText = stats.VideoWidth > 0 && stats.VideoHeight > 0
            ? $"{stats.VideoWidth}×{stats.VideoHeight}"
            : $"{_currentOptions.Width}×{_currentOptions.Height}";
        HudHeaderText.Text = $"性能仪表盘 · {_linkHint} · {resText}";
        HudFpsText.Text = string.Create(CultureInfo.InvariantCulture,
            $"FPS: {stats.RenderedFps:0.0} (收帧 {stats.ReceivedFps:0.0}) · 丢帧 {stats.DroppedFrames}");
        HudDecodeText.Text = string.Create(CultureInfo.InvariantCulture,
            $"Decode: {stats.DecodeTimeMs:0.0} ms");
        HudNetworkText.Text = string.Create(CultureInfo.InvariantCulture,
            $"RTT: {(stats.RttMs > 0 ? $"{stats.RttMs} ms" : "--")} · Bitrate: {mbps:0.0} Mbps");
        HudCodecText.Text = $"{stats.CodecDisplayName} · {stats.QualitySummaryTag}";
    }

    private void SetConnectingStatus(string title, string detail)
    {
        ToolbarStatusDot.Fill = Brush.Parse("#FF9F0A");
        StatusCardTitle.Text = title;
        StatusCardDetail.Text = detail;
        CancelConnectButton.IsVisible = true;
        StatusCardActions.IsVisible = false;
        StatusCard.IsVisible = true;
    }

    private void SetErrorStatus(string title, string detail)
    {
        ToolbarStatusDot.Fill = Brush.Parse("#FF453A");
        StatusCardTitle.Text = title;
        StatusCardDetail.Text = detail;
        CancelConnectButton.IsVisible = false;
        StatusCardActions.IsVisible = true;
        StatusCard.IsVisible = true;
    }

    private void ShowToast(string message, int durationMs = 3200)
    {
        if (string.IsNullOrWhiteSpace(message))
            return;

        ToastText.Text = message;
        ToastBanner.IsVisible = true;
        _toastHideTimer.Stop();
        _toastHideTimer.Interval = TimeSpan.FromMilliseconds(Math.Clamp(durationMs, 1000, 10000));
        _toastHideTimer.Start();
    }

    // ==================== FULLSCREEN & DYNAMIC CAPSULE ====================

    private void ToggleFullscreen()
    {
        if (!_isFullscreen)
        {
            _savedWindowState = WindowState == WindowState.Minimized ? WindowState.Normal : WindowState;
            VideoSurface.ReleaseCaptureForDeactivation();
            WindowState = WindowState.FullScreen;
            _isFullscreen = true;
            FullscreenBtn.Content = "退出全屏";
            SetFullscreenCapsuleExpanded(false);
            ShowToast("已进入全屏模式 · 鼠标移至顶部唤出控制栏 · F11 退出");
        }
        else
        {
            VideoSurface.ReleaseCaptureForDeactivation();
            _isFullscreen = false;
            WindowState = _savedWindowState == WindowState.FullScreen ? WindowState.Normal : _savedWindowState;
            FullscreenBtn.Content = "全屏";
            FullscreenTopHoverZone.IsVisible = false;
            DynamicCapsuleBar.IsVisible = true;
            _capsuleAutoHideTimer.Stop();
        }
        VideoSurface.FocusVideoSurface();
    }

    private void SetFullscreenCapsuleExpanded(bool expanded)
    {
        if (!_isFullscreen)
        {
            FullscreenTopHoverZone.IsVisible = false;
            DynamicCapsuleBar.IsVisible = true;
            return;
        }

        FullscreenTopHoverZone.IsVisible = !expanded;
        DynamicCapsuleBar.IsVisible = expanded;
        if (expanded)
            _capsuleAutoHideTimer.Stop();
    }

    private void TopHoverZonePointerEntered(object? sender, PointerEventArgs e)
    {
        if (_isFullscreen)
            SetFullscreenCapsuleExpanded(true);
    }

    private void CapsuleBarPointerEntered(object? sender, PointerEventArgs e)
    {
        _isPointerInCapsule = true;
        _capsuleAutoHideTimer.Stop();
    }

    private void CapsuleBarPointerExited(object? sender, PointerEventArgs e)
    {
        _isPointerInCapsule = false;
        if (_isFullscreen && !HasOpenPopover())
            _capsuleAutoHideTimer.Start();
    }

    private bool HasOpenPopover() =>
        QualityPopoverCard.IsVisible || HotkeysPopoverCard.IsVisible || HelpPopoverCard.IsVisible;

    private void CloseAllPopovers()
    {
        QualityPopoverCard.IsVisible = false;
        HotkeysPopoverCard.IsVisible = false;
        HelpPopoverCard.IsVisible = false;
        VideoSurface.SuspendKeyboardCapture(false);
        ResetPowerConfirmButtons();
        if (_isFullscreen && !_isPointerInCapsule)
            _capsuleAutoHideTimer.Start();
    }

    private void ClosePopoversClicked(object? sender, RoutedEventArgs e)
    {
        CloseAllPopovers();
        VideoSurface.FocusVideoSurface();
    }

    // ==================== INPUT MODES & SHORTCUTS ====================

    private void OnVideoSurfaceInputModeChanged(ControlInputMode mode, bool isPointerLocked, string? toastReason)
    {
        var isGame = mode == ControlInputMode.GameRelativeLock;
        OfficeModeBtn.Tag = isGame ? null : "Selected";
        GameModeBtn.Tag = isGame ? "Selected" : null;
        LockHintBanner.IsVisible = isPointerLocked;

        if (!string.IsNullOrWhiteSpace(toastReason))
            ShowToast(toastReason);
    }

    private void OfficeModeClicked(object? sender, RoutedEventArgs e)
    {
        VideoSurface.SetInputMode(ControlInputMode.OfficeFreePointer, "已切换到办公自由指针模式", lockImmediately: false);
        VideoSurface.FocusVideoSurface();
    }

    private void GameModeClicked(object? sender, RoutedEventArgs e)
    {
        VideoSurface.SetInputMode(ControlInputMode.GameRelativeLock, "游戏锁定已就绪：点击画面锁鼠，按 Ctrl+Alt 随时释放", lockImmediately: false);
        VideoSurface.FocusVideoSurface();
    }

    private void OnWindowKeyDown(object? sender, KeyEventArgs e)
    {
        if (HasOpenPopover() && e.Key == Key.Escape)
        {
            CloseAllPopovers();
            VideoSurface.FocusVideoSurface();
            e.Handled = true;
            return;
        }

        if (VideoSurface.TryHandleWindowShortcut(e.Key, e.KeyModifiers))
            e.Handled = true;
    }

    private void ToggleHudClicked(object? sender, RoutedEventArgs e)
    {
        _isHudVisible = !_isHudVisible;
        TelemetryHudCard.IsVisible = _isHudVisible;
        HudBtn.Tag = _isHudVisible ? "Selected" : null;
        if (_hasConnectedOnce)
            ShowToast(_isHudVisible ? "已开启悬浮性能仪表盘" : "已隐藏悬浮性能仪表盘");
        VideoSurface.FocusVideoSurface();
    }

    private void MuteBtnClicked(object? sender, RoutedEventArgs e)
    {
        _isMuted = !_isMuted;
        _activeSession?.SetAudioMuted(_isMuted);
        MuteBtn.Content = _isMuted ? "已静音" : "声音";
        MuteBtn.Tag = _isMuted ? "MutedActive" : null;
        ShowToast(_isMuted ? "已静音远程声音" : "已恢复远程声音");
        VideoSurface.FocusVideoSurface();
    }

    private void FullscreenBtnClicked(object? sender, RoutedEventArgs e) => ToggleFullscreen();
    private void DisconnectBtnClicked(object? sender, RoutedEventArgs e) => Close();
    private void CancelConnectClicked(object? sender, RoutedEventArgs e)
    {
        Interlocked.Increment(ref _connectionGeneration);
        try { _connectCts?.Cancel(); } catch { }
        Close();
    }
    private async void RetryConnectClicked(object? sender, RoutedEventArgs e) => await StartOrReconnectAsync(cancelExistingRemoteSession: false);

    private void QualityBtnClicked(object? sender, RoutedEventArgs e)
    {
        var open = !QualityPopoverCard.IsVisible;
        CloseAllPopovers();
        if (open)
        {
            VideoSurface.ReleaseCaptureForDeactivation();
            VideoSurface.SuspendKeyboardCapture(true);
            SyncQualityPopupControls(_currentOptions);
            UpdateCodecCapabilityHint();
            QualityPopoverCard.IsVisible = true;
        }
    }

    private void HotkeysBtnClicked(object? sender, RoutedEventArgs e)
    {
        var open = !HotkeysPopoverCard.IsVisible;
        CloseAllPopovers();
        if (open)
        {
            VideoSurface.ReleaseCaptureForDeactivation();
            VideoSurface.SuspendKeyboardCapture(true);
            HotkeysPopoverCard.IsVisible = true;
        }
    }

    private void HelpBtnClicked(object? sender, RoutedEventArgs e) => ToggleHelpPopover();

    private void ToggleHelpPopover()
    {
        var open = !HelpPopoverCard.IsVisible;
        CloseAllPopovers();
        if (open)
        {
            VideoSurface.ReleaseCaptureForDeactivation();
            VideoSurface.SuspendKeyboardCapture(true);
            HelpPopoverCard.IsVisible = true;
        }
    }

    // ==================== QUALITY HOT-SWITCH ====================

    private void UpdateQualitySummaryButton() =>
        QualityBtn.Content = $"画质 · {_currentOptions.Height}p {_currentOptions.Fps}";

    private void UpdateCodecCapabilityHint()
    {
        _ = Task.Run(() =>
        {
            var mask = LinuxNativeStreamBridge.QuerySupportedCodecs();
            var summary = StreamViewportMapper.FormatCapabilitySummary(mask);
            Dispatcher.UIThread.Post(() =>
            {
                if (!_isClosing)
                    PopupCodecCapabilityHint.Text = summary;
            });
        });
    }

    private void PopulatePopupResolutionItems(int currentW, int currentH)
    {
        var screen = Screens.ScreenFromVisual(this) ?? Screens.Primary;
        var nw = screen?.Bounds.Width > 0 ? screen.Bounds.Width : 1920;
        var nh = screen?.Bounds.Height > 0 ? screen.Bounds.Height : 1080;
        (nw, nh) = StreamViewportMapper.NormalizeEvenResolution(nw, nh);
        var nativeTag = $"{nw}x{nh}";

        var presets = new (string Tag, string Label)[]
        {
            ("1280x720", "1280 × 720"),
            ("1920x1080", "1920 × 1080"),
            ("2560x1440", "2560 × 1440"),
            ("2560x1600", "2560 × 1600"),
            ("3840x2160", "3840 × 2160"),
        };

        var items = new List<ComboBoxItem>
        {
            new() { Content = $"本机原生 ({nw} × {nh})", Tag = nativeTag },
        };
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { nativeTag };
        foreach (var (tag, label) in presets)
        {
            if (seen.Add(tag))
                items.Add(new ComboBoxItem { Content = label, Tag = tag });
        }

        var currentTag = $"{currentW}x{currentH}";
        if (seen.Add(currentTag))
            items.Add(new ComboBoxItem { Content = $"{currentW} × {currentH}", Tag = currentTag });

        PopupResolutionCombo.ItemsSource = items;
    }

    private void SyncQualityPopupControls(StreamOptions options)
    {
        _suppressPopupUiSync = true;
        try
        {
            _pendingPreset = options.Preset;
            PopulatePopupResolutionItems(options.Width, options.Height);
            SelectComboItemByTag(PopupResolutionCombo, $"{options.Width}x{options.Height}");
            SelectComboItemByTag(PopupFpsCombo, options.Fps.ToString(CultureInfo.InvariantCulture));
            SelectComboItemByTag(PopupCodecCombo, options.Codec.ToString());
            PopupBitrateSlider.Value = Math.Clamp(options.BitrateMbps, StreamOptions.MinBitrateMbps, StreamOptions.MaxBitrateMbps);
            PopupBitrateValueText.Text = $"{(int)Math.Round(PopupBitrateSlider.Value)} Mbps";
            PopupHwDecodeCheck.IsChecked = options.HardwareDecoding;
            PopupFullRangeCheck.IsChecked = options.FullColorRange;
            Popup10BitCheck.IsChecked = options.Enable10Bit;
            PopupYuv444Check.IsChecked = options.EnableYuv444;
            PopupSharpeningSlider.Value = Math.Clamp(options.SharpeningPercent, StreamOptions.MinSharpeningPercent, StreamOptions.MaxSharpeningPercent);
            PopupSharpeningValueText.Text = $"{(int)Math.Round(PopupSharpeningSlider.Value)}%";
            PopupAutoMatchResCheck.IsChecked = _autoMatchResolution;

            Preset1080_120Btn.Tag = options is { Width: 1920, Height: 1080, Fps: 120 } ? "Selected" : null;
            Preset2K60Btn.Tag = options is { Width: 2560, Height: 1440, Fps: 60 } ? "Selected" : null;
            Preset4K60Btn.Tag = options is { Width: 3840, Height: 2160, Fps: 60 } ? "Selected" : null;
            PresetSaverBtn.Tag = options.Preset == StreamPresetKind.Saver ? "Selected" : null;
        }
        finally
        {
            _suppressPopupUiSync = false;
        }
    }

    private static void SelectComboItemByTag(ComboBox combo, string tag)
    {
        if (combo.ItemsSource is IEnumerable<ComboBoxItem> src)
        {
            foreach (var item in src)
            {
                if (string.Equals(item.Tag as string, tag, StringComparison.OrdinalIgnoreCase))
                {
                    combo.SelectedItem = item;
                    return;
                }
            }
        }

        foreach (var obj in combo.Items)
        {
            if (obj is ComboBoxItem item && string.Equals(item.Tag as string, tag, StringComparison.OrdinalIgnoreCase))
            {
                combo.SelectedItem = item;
                return;
            }
        }
    }

    private void PresetQuickClicked(object? sender, RoutedEventArgs e)
    {
        var fullRange = PopupFullRangeCheck.IsChecked ?? true;
        var enable10Bit = Popup10BitCheck.IsChecked ?? false;
        var enable444 = PopupYuv444Check.IsChecked ?? false;
        var sharpening = Math.Clamp((int)Math.Round(PopupSharpeningSlider.Value), StreamOptions.MinSharpeningPercent, StreamOptions.MaxSharpeningPercent);

        StreamOptions? presetOpts = null;
        if (ReferenceEquals(sender, Preset1080_120Btn))
            presetOpts = StreamOptions.FromPreset(StreamPresetKind.Ultra120);
        else if (ReferenceEquals(sender, Preset2K60Btn))
            presetOpts = StreamOptions.FromPreset(StreamPresetKind.High2K);
        else if (ReferenceEquals(sender, Preset4K60Btn))
            presetOpts = StreamOptions.Create(StreamPresetKind.Custom, 3840, 2160, 60, 65, VideoCodecPreference.H265, true);
        else if (ReferenceEquals(sender, PresetSaverBtn))
            presetOpts = StreamOptions.FromPreset(StreamPresetKind.Saver);

        if (presetOpts is not null)
        {
            SyncQualityPopupControls(presetOpts with
            {
                FullColorRange = fullRange,
                Enable10Bit = enable10Bit,
                EnableYuv444 = enable444,
                SharpeningPercent = sharpening,
            });
        }
    }

    private void PopupBitrateSliderChanged(object? sender, RangeBaseValueChangedEventArgs e)
    {
        if (!_suppressPopupUiSync && PopupBitrateValueText is not null)
            PopupBitrateValueText.Text = $"{(int)Math.Round(e.NewValue)} Mbps";
    }

    private void PopupSharpeningSliderChanged(object? sender, RangeBaseValueChangedEventArgs e)
    {
        if (PopupSharpeningValueText is null)
            return;
        var val = Math.Clamp((int)Math.Round(e.NewValue), StreamOptions.MinSharpeningPercent, StreamOptions.MaxSharpeningPercent);
        PopupSharpeningValueText.Text = $"{val}%";
        if (!_suppressPopupUiSync)
            _activeSession?.SetSharpening(val);
    }

    private void AutoMatchResCheckChanged(object? sender, RoutedEventArgs e)
    {
        if (_suppressPopupUiSync)
            return;
        _autoMatchResolution = PopupAutoMatchResCheck.IsChecked ?? true;
        _onSessionPrefsChanged?.Invoke(_autoMatchResolution, _clipboardSyncEnabled);
    }

    private async void RestoreResolutionClicked(object? sender, RoutedEventArgs e)
    {
        if (_peerContext is null || _peerClient is null)
            return;

        CloseAllPopovers();
        var res = await _peerClient.RestoreDisplayModeAsync(_targetHost, _peerContext.AgentPort, _peerContext.AgentAuthKey);
        if (res.Ok)
        {
            _displayOverrideApplied = false;
            _displayApplyAttempted = false;
        }
        ShowToast(res.Message ?? "已发送恢复原分辨率请求");
    }

    private async void ApplyQualityClicked(object? sender, RoutedEventArgs e)
    {
        var (w, h) = (_currentOptions.Width, _currentOptions.Height);
        var resTag = (PopupResolutionCombo.SelectedItem as ComboBoxItem)?.Tag as string;
        if (!string.IsNullOrWhiteSpace(resTag))
        {
            var parts = resTag.Split('x');
            if (parts.Length == 2 &&
                int.TryParse(parts[0], NumberStyles.Integer, CultureInfo.InvariantCulture, out var pw) &&
                int.TryParse(parts[1], NumberStyles.Integer, CultureInfo.InvariantCulture, out var ph))
            {
                w = pw;
                h = ph;
            }
        }

        var fpsTag = (PopupFpsCombo.SelectedItem as ComboBoxItem)?.Tag as string;
        var fps = int.TryParse(fpsTag, NumberStyles.Integer, CultureInfo.InvariantCulture, out var parsedFps) ? parsedFps : _currentOptions.Fps;

        var codecTag = (PopupCodecCombo.SelectedItem as ComboBoxItem)?.Tag as string;
        var codec = Enum.TryParse<VideoCodecPreference>(codecTag, out var parsedCodec) ? parsedCodec : _currentOptions.Codec;

        var bitrate = Math.Clamp((int)Math.Round(PopupBitrateSlider.Value), StreamOptions.MinBitrateMbps, StreamOptions.MaxBitrateMbps);
        var hwDecode = PopupHwDecodeCheck.IsChecked ?? true;
        var fullRange = PopupFullRangeCheck.IsChecked ?? true;
        var enable10Bit = Popup10BitCheck.IsChecked ?? false;
        var enable444 = PopupYuv444Check.IsChecked ?? false;
        var sharpening = Math.Clamp((int)Math.Round(PopupSharpeningSlider.Value), StreamOptions.MinSharpeningPercent, StreamOptions.MaxSharpeningPercent);

        var nextOptions = StreamOptions.Create(_pendingPreset, w, h, fps, bitrate, codec, hwDecode, fullRange, enable10Bit, enable444, sharpening);
        var onlySharpeningChanged = (_currentOptions with { Preset = nextOptions.Preset, SharpeningPercent = nextOptions.SharpeningPercent }) == nextOptions;

        _currentOptions = nextOptions;
        UpdateQualitySummaryButton();
        CloseAllPopovers();
        _activeSession?.SetSharpening(sharpening);

        if (_onStreamOptionsChanged is not null)
        {
            try { await _onStreamOptionsChanged(nextOptions); } catch { }
        }

        if (onlySharpeningChanged && _activeSession is not null)
        {
            ShowToast($"已实时更新 CAS 锐化强度：{sharpening}%");
            return;
        }

        ShowToast($"正在以 {w}×{h} @ {fps}fps / {bitrate}Mbps 平滑重连…");
        await StartOrReconnectAsync(cancelExistingRemoteSession: true);
    }

    // ==================== HOTKEYS & REMOTE POWER ====================

    private void SendHotkeyBtnClicked(object? sender, RoutedEventArgs e)
    {
        if (sender is Button btn && int.TryParse(btn.Tag as string, NumberStyles.Integer, CultureInfo.InvariantCulture, out var hotkeyId))
        {
            _activeSession?.SendHotkey(hotkeyId);
            CloseAllPopovers();
            VideoSurface.FocusVideoSurface();
            ShowToast($"已向远程主机发送 {btn.Content}");
        }
    }

    private async void PowerLockClicked(object? sender, RoutedEventArgs e)
    {
        if (_peerContext is null || _peerClient is null)
            return;

        CloseAllPopovers();
        var res = await _peerClient.ExecutePowerActionAsync(_targetHost, _peerContext.AgentPort, _peerContext.AgentAuthKey, "lock");
        ShowToast(res.Message ?? "已发送远程锁屏指令");
    }

    private async void PowerRestartClicked(object? sender, RoutedEventArgs e) =>
        await HandleConfirmedPowerActionAsync("restart", PowerRestartBtn, "重启远程电脑", "再次点击确认重启");

    private async void PowerShutdownClicked(object? sender, RoutedEventArgs e) =>
        await HandleConfirmedPowerActionAsync("shutdown", PowerShutdownBtn, "关闭远程电脑", "再次点击确认关机");

    private async Task HandleConfirmedPowerActionAsync(string action, Button button, string defaultLabel, string confirmLabel)
    {
        if (_peerContext is null || _peerClient is null)
            return;

        if (!string.Equals(_pendingPowerConfirmAction, action, StringComparison.Ordinal))
        {
            ResetPowerConfirmButtons();
            _pendingPowerConfirmAction = action;
            button.Content = confirmLabel;
            _powerConfirmResetTimer.Start();
            return;
        }

        ResetPowerConfirmButtons();
        CloseAllPopovers();
        var res = await _peerClient.ExecutePowerActionAsync(_targetHost, _peerContext.AgentPort, _peerContext.AgentAuthKey, action);
        ShowToast(res.Message ?? $"已发送 {defaultLabel} 指令");
    }

    private void ResetPowerConfirmButtons()
    {
        _powerConfirmResetTimer.Stop();
        _pendingPowerConfirmAction = null;
        PowerRestartBtn.Content = "重启远程电脑";
        PowerShutdownBtn.Content = "关闭远程电脑";
    }

    // ==================== FILE UPLOAD & DRAG-DROP ====================

    private async void UploadFilesBtnClicked(object? sender, RoutedEventArgs e)
    {
        if (_peerContext is null)
        {
            ShowToast("需使用云同步设备且对方开启守护服务才支持文件快传");
            return;
        }

        VideoSurface.ReleaseCaptureForDeactivation();
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions
        {
            Title = $"发送文件到 {_device.Name}",
            AllowMultiple = true,
        });

        var paths = files
            .Select(f => f.Path.LocalPath)
            .Where(p => !string.IsNullOrWhiteSpace(p) && File.Exists(p))
            .ToArray();
        if (paths.Length > 0)
            await UploadFilesAsync(paths);
    }

    private void OnWindowDragOver(object? sender, DragEventArgs e)
    {
        if (e.Data.Contains(DataFormats.Files))
        {
            e.DragEffects = DragDropEffects.Copy;
            e.Handled = true;
        }
    }

    private void OnWindowDrop(object? sender, DragEventArgs e)
    {
        var files = e.Data.GetFiles();
        if (files is null)
            return;

        var paths = files
            .Select(f => f.Path.LocalPath)
            .Where(p => !string.IsNullOrWhiteSpace(p) && File.Exists(p))
            .ToArray();
        if (paths.Length > 0)
        {
            e.Handled = true;
            _ = UploadFilesAsync(paths);
        }
    }

    private async Task UploadFilesAsync(string[] rawPaths)
    {
        if (_peerContext is null || _peerClient is null)
        {
            ShowToast("需同账号云同步设备才支持拖拽/按钮文件快传");
            return;
        }

        var files = rawPaths.Where(File.Exists).ToArray();
        if (files.Length == 0)
        {
            ShowToast("仅支持直接发送文件（暂不支持直接拖拽整个文件夹）");
            return;
        }

        await _uploadLock.WaitAsync();
        try
        {
            var succeeded = 0;
            string? lastSaved = null;
            for (var i = 0; i < files.Length; i++)
            {
                if (_isClosing)
                    break;

                var file = files[i];
                var fileName = Path.GetFileName(file);
                var lastPct = -10;
                var progress = new Progress<double>(pct =>
                {
                    var rounded = (int)Math.Floor(pct / 10.0) * 10;
                    if (rounded >= lastPct + 10 || rounded >= 100)
                    {
                        lastPct = rounded;
                        Dispatcher.UIThread.Post(() => ShowToast($"正在发送 ({i + 1}/{files.Length}) {fileName} · {pct:0}%"));
                    }
                });

                var res = await _peerClient.UploadFileAsync(
                    _targetHost,
                    _peerContext.AgentPort,
                    _peerContext.AgentAuthKey,
                    file,
                    progress);

                if (res.Ok)
                {
                    succeeded++;
                    lastSaved = res.SavedPath ?? fileName;
                }
                else
                {
                    ShowToast($"文件 {fileName} 发送失败：{res.Message}");
                }
            }

            if (succeeded > 0)
            {
                ShowToast(succeeded == 1
                    ? $"文件已发送至远程：{lastSaved}"
                    : $"已成功发送 {succeeded}/{files.Length} 个文件至远程下载目录");
            }
        }
        finally
        {
            _uploadLock.Release();
        }
    }

    // ==================== BIDIRECTIONAL CLIPBOARD SYNC ====================

    private void ClipboardSyncBtnClicked(object? sender, RoutedEventArgs e)
    {
        if (_peerContext is null)
            return;

        _clipboardSyncEnabled = !_clipboardSyncEnabled;
        if (_clipboardSyncEnabled)
            _clipboardPollTimer.Start();
        else
            _clipboardPollTimer.Stop();

        UpdateClipboardUi();
        _onSessionPrefsChanged?.Invoke(_autoMatchResolution, _clipboardSyncEnabled);
        ShowToast(_clipboardSyncEnabled ? "已开启双向剪贴板同步（文本与截图）" : "已暂停双向剪贴板同步");
        VideoSurface.FocusVideoSurface();
    }

    private void UpdateClipboardUi()
    {
        ClipboardSyncBtn.Content = _clipboardSyncEnabled ? "剪贴板" : "剪贴板关";
        ClipboardSyncBtn.Tag = _clipboardSyncEnabled && _peerContext is not null ? "Selected" : null;
    }

    private async Task SyncBidirectionalClipboardTickAsync()
    {
        if (_clipboardPollInFlight ||
            !_clipboardSyncEnabled ||
            _peerContext is null ||
            _peerClient is null ||
            _isClosing ||
            !_hasConnectedOnce)
        {
            return;
        }

        _clipboardPollInFlight = true;
        try
        {
            // 1. Check local clipboard for changes and push if different from _lastClipboardSha256
            await PushLocalClipboardIfChangedAsync();

            // 2. Poll remote clipboard and apply locally if changed
            var (ok, clip, _) = await _peerClient.GetClipboardAsync(_targetHost, _peerContext.AgentPort, _peerContext.AgentAuthKey);
            if (!ok || clip is null || _isClosing || !_clipboardSyncEnabled)
                return;

            if (clip.Kind == "none" || string.IsNullOrEmpty(clip.Sha256))
                return;

            if (string.Equals(clip.Sha256, _lastClipboardSha256, StringComparison.Ordinal))
                return;

            _lastClipboardSha256 = clip.Sha256;
            if (clip.Kind == "text" && clip.Text is not null)
            {
                var clipboard = TopLevel.GetTopLevel(this)?.Clipboard;
                if (clipboard is not null)
                    await clipboard.SetTextAsync(clip.Text);
            }
            else if (clip.Kind == "image" && !string.IsNullOrEmpty(clip.ImageBase64))
            {
                var png = Convert.FromBase64String(clip.ImageBase64);
                await TryWriteLinuxClipboardPngAsync(png);
            }
        }
        catch
        {
        }
        finally
        {
            _clipboardPollInFlight = false;
        }
    }

    private async Task PushLocalClipboardIfChangedAsync()
    {
        if (_peerContext is null || _peerClient is null || _isClosing)
            return;

        AgentClipboardSetRequestDto? payload = null;
        string? sha = null;

        var clipboard = TopLevel.GetTopLevel(this)?.Clipboard;
        if (clipboard is not null)
        {
            var text = await clipboard.GetTextAsync();
            if (!string.IsNullOrEmpty(text) && text.Length <= MaxClipboardTextLength)
            {
                sha = ComputeClipboardSha256("text", Encoding.UTF8.GetBytes(text));
                if (!string.Equals(sha, _lastClipboardSha256, StringComparison.Ordinal))
                    payload = new AgentClipboardSetRequestDto("text", text, null);
            }
        }

        if (payload is null && OperatingSystem.IsLinux())
        {
            var png = await TryReadLinuxClipboardPngAsync();
            if (png is { Length: > 0 and <= MaxClipboardImagePngBytes })
            {
                sha = ComputeClipboardSha256("image", png);
                if (!string.Equals(sha, _lastClipboardSha256, StringComparison.Ordinal))
                    payload = new AgentClipboardSetRequestDto("image", null, Convert.ToBase64String(png));
            }
        }

        if (payload is null || sha is null)
            return;

        _lastClipboardSha256 = sha;
        await _peerClient.SetClipboardAsync(_targetHost, _peerContext.AgentPort, _peerContext.AgentAuthKey, payload);
    }

    private async Task<byte[]?> TryReadLinuxClipboardPngAsync()
    {
        if (_desktopInfo.DisplayServer == LinuxDisplayServer.Wayland && _desktopInfo.HasWlClipboard)
        {
            var types = await RunClipboardTextToolAsync("wl-paste", ["--list-types"]);
            if (types is not null && types.Contains("image/png", StringComparison.OrdinalIgnoreCase))
                return await RunClipboardBytesToolAsync("wl-paste", ["--type", "image/png"]);
        }

        if (_desktopInfo.HasXclip)
        {
            var targets = await RunClipboardTextToolAsync("xclip", ["-selection", "clipboard", "-t", "TARGETS", "-o"]);
            if (targets is not null && targets.Contains("image/png", StringComparison.OrdinalIgnoreCase))
                return await RunClipboardBytesToolAsync("xclip", ["-selection", "clipboard", "-t", "image/png", "-o"]);
        }

        return null;
    }

    private async Task TryWriteLinuxClipboardPngAsync(byte[] pngBytes)
    {
        if (!OperatingSystem.IsLinux() || pngBytes.Length == 0)
            return;

        if (_desktopInfo.DisplayServer == LinuxDisplayServer.Wayland && _desktopInfo.HasWlClipboard)
        {
            await RunClipboardWriteToolAsync("wl-copy", ["--type", "image/png"], pngBytes);
            return;
        }

        if (_desktopInfo.HasXclip)
        {
            await RunClipboardWriteToolAsync("xclip", ["-selection", "clipboard", "-t", "image/png", "-i"], pngBytes);
        }
    }

    private static async Task<string?> RunClipboardTextToolAsync(string tool, string[] args)
    {
        var bytes = await RunClipboardBytesToolAsync(tool, args);
        return bytes is null ? null : Encoding.UTF8.GetString(bytes);
    }

    private static async Task<byte[]?> RunClipboardBytesToolAsync(string tool, string[] args)
    {
        try
        {
            var psi = new ProcessStartInfo(tool)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            foreach (var a in args)
                psi.ArgumentList.Add(a);

            using var proc = Process.Start(psi);
            if (proc is null)
                return null;

            using var cts = new CancellationTokenSource(800);
            using var ms = new MemoryStream();
            await proc.StandardOutput.BaseStream.CopyToAsync(ms, cts.Token);
            await proc.WaitForExitAsync(cts.Token);
            return proc.ExitCode == 0 ? ms.ToArray() : null;
        }
        catch
        {
            return null;
        }
    }

    private static async Task RunClipboardWriteToolAsync(string tool, string[] args, byte[] stdinBytes)
    {
        try
        {
            var psi = new ProcessStartInfo(tool)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardError = true,
            };
            foreach (var a in args)
                psi.ArgumentList.Add(a);

            using var proc = Process.Start(psi);
            if (proc is null)
                return;

            using var cts = new CancellationTokenSource(1000);
            await proc.StandardInput.BaseStream.WriteAsync(stdinBytes, cts.Token);
            proc.StandardInput.Close();
            await proc.WaitForExitAsync(cts.Token);
        }
        catch
        {
        }
    }

    private static string ComputeClipboardSha256(string kind, byte[] payloadBytes)
    {
        var prefix = Encoding.ASCII.GetBytes(kind + ":");
        var combined = new byte[prefix.Length + payloadBytes.Length];
        Buffer.BlockCopy(prefix, 0, combined, 0, prefix.Length);
        Buffer.BlockCopy(payloadBytes, 0, combined, prefix.Length, payloadBytes.Length);
        return Convert.ToHexString(SHA256.HashData(combined)).ToLowerInvariant();
    }

    // ==================== PRIVACY & SESSION LOCKS ====================

    private async void PrivacyBtnClicked(object? sender, RoutedEventArgs e)
    {
        if (_peerContext is null || _peerClient is null)
            return;

        var targetState = !_privacyEnabled;
        var res = await _peerClient.SetPrivacyScreenAsync(_targetHost, _peerContext.AgentPort, _peerContext.AgentAuthKey, targetState);
        if (res.Ok)
        {
            _privacyEnabled = res.Enabled;
            UpdatePrivacyUi();
            ShowToast(res.Message ?? (_privacyEnabled ? "已开启防窥黑屏" : "已关闭防窥黑屏"));
        }
        else
        {
            ShowToast(res.Message ?? "防窥黑屏切换失败");
        }
        VideoSurface.FocusVideoSurface();
    }

    private void UpdatePrivacyUi()
    {
        PrivacyBtn.Content = _privacyEnabled ? "防窥中" : "防窥";
        PrivacyBtn.Tag = _privacyEnabled ? "MutedActive" : null;
    }

    private void OnWindowClosing(object? sender, CancelEventArgs e)
    {
        _isClosing = true;
        Interlocked.Increment(ref _connectionGeneration);
        VideoSurface.SetInputMode(ControlInputMode.OfficeFreePointer, null);
        VideoSurface.ReleaseCaptureForDeactivation();

        _clipboardPollTimer.Stop();
        _sessionHeartbeatTimer.Stop();
        _connectWatchdogTimer.Stop();
        _firstFrameWatchdogTimer.Stop();
        _powerConfirmResetTimer.Stop();
        _toastHideTimer.Stop();
        _capsuleAutoHideTimer.Stop();

        try { _connectCts?.Cancel(); } catch { }
        _connectCts?.Dispose();
        _connectCts = null;

        LinuxNativeStreamSession? session;
        lock (this)
        {
            session = _activeSession;
            _activeSession = null;
        }
        VideoSurface.Session = null;
        VideoSurface.Dispose();

        var gsClient = _gsClient;
        _gsClient = null;
        var identity = _identity;
        _identity = null;

        var peerClient = _peerClient;
        var peerCtx = _peerContext;
        var shouldRestoreDisplay = peerCtx is not null && (_displayOverrideApplied || _displayApplyAttempted || _autoMatchResolution);
        var releasePeerLock = _peerLockAcquired;
        _peerLockAcquired = false;
        _peerClient = null;

        var syncClient = _syncApiClient;
        var lockCtx = _lockContext;
        var releaseSyncLock = _syncLockAcquired;
        _syncLockAcquired = false;
        _syncApiClient = null;

        _teardownTask = Task.Run(async () =>
        {
            try
            {
                // 1. Stop native stream off the Avalonia UI thread.
                if (session is not null)
                {
                    try { session.Dispose(); } catch { }
                }

                // 2. Cancel remote Sunshine session (bounded ~2.5s) while _identity is still alive.
                if (gsClient is not null)
                {
                    try
                    {
                        using var cancelCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(2500));
                        await gsClient.CancelSessionAsync(_targetHost, cancelCts.Token).ConfigureAwait(false);
                    }
                    catch
                    {
                    }
                }

                // 3. Disable privacy screen (best-effort if peer context active).
                if (peerClient is not null && peerCtx is not null)
                {
                    try
                    {
                        using var privacyCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(1500));
                        await peerClient.SetPrivacyScreenAsync(_targetHost, peerCtx.AgentPort, peerCtx.AgentAuthKey, false, privacyCts.Token).ConfigureAwait(false);
                    }
                    catch
                    {
                    }
                }

                // 4. Restore remote display mode whenever applied, attempted, or auto-match is enabled.
                if (peerClient is not null && peerCtx is not null && shouldRestoreDisplay)
                {
                    try
                    {
                        using var restoreCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(2500));
                        await peerClient.RestoreDisplayModeAsync(_targetHost, peerCtx.AgentPort, peerCtx.AgentAuthKey, restoreCts.Token).ConfigureAwait(false);
                    }
                    catch
                    {
                    }
                }

                // 5. Release peer lock and sync lock.
                if (peerClient is not null && peerCtx is not null && releasePeerLock)
                {
                    try
                    {
                        using var relPeerCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(2000));
                        await peerClient.ReleaseSessionAsync(_targetHost, peerCtx.AgentPort, peerCtx.AgentAuthKey, _sessionId, relPeerCts.Token).ConfigureAwait(false);
                    }
                    catch
                    {
                    }
                }

                if (syncClient is not null && lockCtx is not null && releaseSyncLock &&
                    !string.IsNullOrEmpty(lockCtx.SyncServerUrl) &&
                    !string.IsNullOrEmpty(lockCtx.SyncSessionToken))
                {
                    try
                    {
                        using var relSyncCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(2000));
                        var rel = await syncClient.ReleaseRemoteSessionAsync(
                            lockCtx.SyncServerUrl,
                            lockCtx.SyncSessionToken,
                            _sessionId,
                            lockCtx.LocalDeviceKey,
                            lockCtx.SyncServerCertThumbprint,
                            relSyncCts.Token).ConfigureAwait(false);
                        if (rel.Devices is not null && lockCtx.OnSyncedDevicesUpdated is not null)
                            Dispatcher.UIThread.Post(() => lockCtx.OnSyncedDevicesUpdated(rel.Devices));
                    }
                    catch
                    {
                    }
                }
            }
            finally
            {
                // 6. Dispose clients & _identity ONLY after CancelSessionAsync and peer cleanup finish.
                try { peerClient?.Dispose(); } catch { }
                try { identity?.Dispose(); } catch { }
            }
        });
    }

    private async Task<(bool Ok, string? Error)> AcquireSyncLockAsync(CancellationToken ct)
    {
        if (_syncApiClient is null ||
            _lockContext is null ||
            string.IsNullOrEmpty(_lockContext.SyncServerUrl) ||
            string.IsNullOrEmpty(_lockContext.SyncSessionToken) ||
            string.IsNullOrEmpty(_lockContext.TargetDeviceKey))
        {
            return (true, null);
        }

        try
        {
            var res = await _syncApiClient.AcquireRemoteSessionAsync(
                _lockContext.SyncServerUrl,
                _lockContext.SyncSessionToken,
                _sessionId,
                _lockContext.LocalDeviceKey,
                _lockContext.TargetDeviceKey,
                _lockContext.SyncServerCertThumbprint,
                ct);

            if (!res.Ok)
                return (false, res.Message ?? "目标设备当前处于远控占用状态。");

            if (!res.UnsupportedByServer)
                _syncLockAcquired = true;

            if (res.Devices is not null)
                _lockContext.OnSyncedDevicesUpdated?.Invoke(res.Devices);

            return (true, null);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested)
        {
            throw;
        }
        catch
        {
            return (true, null);
        }
    }

    private async Task<(bool Ok, string? Error)> AcquirePeerLockAsync(CancellationToken ct)
    {
        if (_peerClient is null || _peerContext is null)
            return (true, null);

        var localKey = _lockContext?.LocalDeviceKey ?? Environment.MachineName;
        var localName = _lockContext?.LocalDeviceName ?? Environment.MachineName;
        var res = await _peerClient.ClaimSessionAsync(
            _targetHost,
            _peerContext.AgentPort,
            _peerContext.AgentAuthKey,
            _sessionId,
            localKey,
            localName,
            ct);

        if (!res.Ok)
        {
            if (string.Equals(res.Error, "NETWORK_ERROR", StringComparison.Ordinal))
                return (true, null);
            return (false, res.Message ?? "目标设备当前处于远控占用状态。");
        }

        if (!res.Unsupported)
            _peerLockAcquired = true;

        return (true, null);
    }

    private async Task HeartbeatSessionLocksAsync()
    {
        if (_sessionHeartbeatInFlight || _isClosing)
            return;

        _sessionHeartbeatInFlight = true;
        try
        {
            if (_syncLockAcquired &&
                _syncApiClient is not null &&
                _lockContext is { SyncServerUrl.Length: > 0, SyncSessionToken.Length: > 0, TargetDeviceKey.Length: > 0 })
            {
                try
                {
                    var hb = await _syncApiClient.HeartbeatRemoteSessionAsync(
                        _lockContext.SyncServerUrl,
                        _lockContext.SyncSessionToken,
                        _sessionId,
                        _lockContext.LocalDeviceKey,
                        _lockContext.TargetDeviceKey,
                        _lockContext.SyncServerCertThumbprint);
                    if (hb.Devices is not null && !_isClosing)
                        _lockContext.OnSyncedDevicesUpdated?.Invoke(hb.Devices);
                }
                catch
                {
                }
            }

            if (_peerLockAcquired && _peerClient is not null && _peerContext is not null)
            {
                try
                {
                    var localKey = _lockContext?.LocalDeviceKey ?? Environment.MachineName;
                    var localName = _lockContext?.LocalDeviceName ?? Environment.MachineName;
                    await _peerClient.ClaimSessionAsync(
                        _targetHost,
                        _peerContext.AgentPort,
                        _peerContext.AgentAuthKey,
                        _sessionId,
                        localKey,
                        localName);
                }
                catch
                {
                }
            }

            if (!_isClosing && _lockContext?.OnRenewLocalControllingLeaseAsync is { } renewLocalAsync)
            {
                try
                {
                    using var renewCts = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                    await renewLocalAsync(_sessionId, renewCts.Token);
                }
                catch
                {
                }
            }
        }
        finally
        {
            _sessionHeartbeatInFlight = false;
        }
    }

    private async Task ReleasePeerLockAsync()
    {
        if (!_peerLockAcquired || _peerClient is null || _peerContext is null)
            return;

        _peerLockAcquired = false;
        await _peerClient.ReleaseSessionAsync(_targetHost, _peerContext.AgentPort, _peerContext.AgentAuthKey, _sessionId);
    }

    private async Task ReleaseSyncLockAsync()
    {
        if (!_syncLockAcquired ||
            _syncApiClient is null ||
            _lockContext is null ||
            string.IsNullOrEmpty(_lockContext.SyncServerUrl) ||
            string.IsNullOrEmpty(_lockContext.SyncSessionToken))
        {
            return;
        }

        _syncLockAcquired = false;
        try
        {
            var rel = await _syncApiClient.ReleaseRemoteSessionAsync(
                _lockContext.SyncServerUrl,
                _lockContext.SyncSessionToken,
                _sessionId,
                _lockContext.LocalDeviceKey,
                _lockContext.SyncServerCertThumbprint);
            if (rel.Devices is not null)
                _lockContext.OnSyncedDevicesUpdated?.Invoke(rel.Devices);
        }
        catch
        {
        }
    }
}
