using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;

namespace RemoteDesk.Linux.Streaming;

internal sealed class StreamVideoSurface : Control, IDisposable
{
    private readonly LinuxDesktopSessionInfo _desktopInfo = LinuxDesktopSessionInfo.DetectCurrent();
    private readonly object _frameLock = new();

    private LinuxNativeStreamSession? _session;
    private WriteableBitmap? _bitmap;
    private int _streamWidth = 1920;
    private int _streamHeight = 1080;
    private ulong _lastRenderedFrameIndex;
    private RdVideoFrameInfo _latestNotifiedFrame;
    private int _renderScheduled;

    private ControlInputMode _inputMode = ControlInputMode.OfficeFreePointer;
    private bool _isPointerLocked;
    private bool _suppressNextLeftButtonUp;
    private bool _keyboardSuspended;
    private SessionModifierState _modifiers;
    private Point? _lastPointerPos;
    private bool _ignoreNextWarpMove;
    private bool _hasShownWaylandWarning;
    private IntPtr _x11Display;

    public StreamVideoSurface()
    {
        Focusable = true;
        ClipToBounds = true;
        DragDrop.SetAllowDrop(this, true);
        RenderOptions.SetBitmapInterpolationMode(this, BitmapInterpolationMode.HighQuality);

        AddHandler(DragDrop.DropEvent, OnDrop);
        AddHandler(DragDrop.DragOverEvent, OnDragOver);
    }

    public event Action<ControlInputMode, bool, string?>? InputModeChanged;
    public event Action? FullscreenToggleRequested;
    public event Action? DisconnectRequested;
    public event Action? HelpToggleRequested;
    public event Action<string[]>? FilesDropped;

    public ControlInputMode InputMode => _inputMode;
    public bool IsPointerLocked => _isPointerLocked;

    public LinuxNativeStreamSession? Session
    {
        get => _session;
        set
        {
            if (ReferenceEquals(_session, value))
                return;

            if (_session is not null)
                _session.FrameReady -= OnNativeFrameReady;

            _session = value;
            _lastRenderedFrameIndex = 0;
            _latestNotifiedFrame = default;

            if (_session is not null)
                _session.FrameReady += OnNativeFrameReady;
        }
    }

    public void UpdateStreamDimensions(int width, int height)
    {
        _streamWidth = Math.Max(1, width);
        _streamHeight = Math.Max(1, height);
        InvalidateVisual();
    }

    public (int Width, int Height) GetCurrentPixelSize()
    {
        var scaling = TopLevel.GetTopLevel(this)?.RenderScaling ?? 1.0;
        var w = Math.Max(1, (int)Math.Round(Bounds.Width * scaling));
        var h = Math.Max(1, (int)Math.Round(Bounds.Height * scaling));
        return (w, h);
    }

    public void FocusVideoSurface()
    {
        Focus();
    }

    public void SuspendKeyboardCapture(bool suspend)
    {
        _keyboardSuspended = suspend;
        if (suspend)
            SendReleaseAllModifiers();
    }

    public void SetInputMode(ControlInputMode mode, string? toastReason, bool lockImmediately = false)
    {
        _inputMode = mode;
        if (mode == ControlInputMode.OfficeFreePointer)
        {
            ExitGameLock();
            InputModeChanged?.Invoke(_inputMode, false, toastReason);
            return;
        }

        if (lockImmediately)
        {
            EnterGameLock();
            InputModeChanged?.Invoke(_inputMode, _isPointerLocked, toastReason);
        }
        else
        {
            ExitGameLock();
            InputModeChanged?.Invoke(_inputMode, false, toastReason);
        }
    }

    public void ReleaseCaptureForDeactivation()
    {
        var wasLocked = _isPointerLocked;
        ExitGameLock();
        SendReleaseAllModifiers();
        if (wasLocked)
            InputModeChanged?.Invoke(_inputMode, false, "已释放光标锁定（窗口失焦）");
    }

    public bool TryHandleWindowShortcut(Key key, KeyModifiers mods)
    {
        if (!LinuxKeyMapper.TryMapKey(key, out var vk, out _))
            return false;

        var ctrl = mods.HasFlag(KeyModifiers.Control);
        var alt = mods.HasFlag(KeyModifiers.Alt);
        var shift = mods.HasFlag(KeyModifiers.Shift);

        var action = SessionInputPolicy.ResolveShortcut(vk, isKeyDown: true, ctrl, alt, shift, _isPointerLocked);
        return ExecuteShortcutAction(action);
    }

    private void OnNativeFrameReady(RdVideoFrameInfo info)
    {
        lock (_frameLock)
        {
            _latestNotifiedFrame = info;
        }

        if (Interlocked.Exchange(ref _renderScheduled, 1) == 0)
        {
            Dispatcher.UIThread.Post(PullLatestFrameAndInvalidate, DispatcherPriority.Render);
        }
    }

    private void PullLatestFrameAndInvalidate()
    {
        Interlocked.Exchange(ref _renderScheduled, 0);

        var session = _session;
        if (session is null)
            return;

        RdVideoFrameInfo hinted;
        lock (_frameLock)
        {
            hinted = _latestNotifiedFrame;
        }

        var targetW = hinted.Width > 0 ? hinted.Width : _streamWidth;
        var targetH = hinted.Height > 0 ? hinted.Height : _streamHeight;
        if (targetW <= 0 || targetH <= 0)
            return;

        EnsureBitmap(targetW, targetH);
        if (_bitmap is null)
            return;

        var outInfo = new RdVideoFrameInfo();
        int copied;
        using (var fb = _bitmap.Lock())
        {
            copied = session.CopyLatestFrame(_lastRenderedFrameIndex, fb.Address, fb.RowBytes * fb.Size.Height, ref outInfo);
        }

        if (outInfo.Width > 0 && outInfo.Height > 0 &&
            (outInfo.Width != _bitmap.PixelSize.Width || outInfo.Height != _bitmap.PixelSize.Height))
        {
            EnsureBitmap(outInfo.Width, outInfo.Height);
            if (_bitmap is not null)
            {
                using var fbRetry = _bitmap.Lock();
                copied = session.CopyLatestFrame(_lastRenderedFrameIndex, fbRetry.Address, fbRetry.RowBytes * fbRetry.Size.Height, ref outInfo);
            }
        }

        if (copied > 0 && outInfo.FrameIndex > 0)
        {
            _lastRenderedFrameIndex = outInfo.FrameIndex;
            if (outInfo.Width > 0 && outInfo.Height > 0)
            {
                _streamWidth = outInfo.Width;
                _streamHeight = outInfo.Height;
            }
            InvalidateVisual();
        }
    }

    private void EnsureBitmap(int width, int height)
    {
        if (width <= 0 || height <= 0)
            return;

        if (_bitmap is not null &&
            _bitmap.PixelSize.Width == width &&
            _bitmap.PixelSize.Height == height)
        {
            return;
        }

        _bitmap?.Dispose();
        _bitmap = new WriteableBitmap(
            new PixelSize(width, height),
            new Vector(96, 96),
            PixelFormat.Bgra8888,
            AlphaFormat.Opaque);
    }

    public override void Render(DrawingContext context)
    {
        base.Render(context);

        var hostW = Math.Max(1, (int)Math.Round(Bounds.Width));
        var hostH = Math.Max(1, (int)Math.Round(Bounds.Height));
        context.FillRectangle(Brushes.Black, new Rect(0, 0, Bounds.Width, Bounds.Height));

        if (_bitmap is null)
            return;

        var rect = StreamViewportMapper.ComputeLetterboxRect(hostW, hostH, _streamWidth, _streamHeight);
        var dest = new Rect(rect.OffsetX, rect.OffsetY, rect.DrawWidth, rect.DrawHeight);
        var src = new Rect(0, 0, _bitmap.PixelSize.Width, _bitmap.PixelSize.Height);
        context.DrawImage(_bitmap, src, dest);
    }

    protected override void OnSizeChanged(SizeChangedEventArgs e)
    {
        base.OnSizeChanged(e);
        var (pxW, pxH) = GetCurrentPixelSize();
        _session?.Resize(pxW, pxH);
    }

    protected override void OnLostFocus(Avalonia.Interactivity.RoutedEventArgs e)
    {
        base.OnLostFocus(e);
        ReleaseCaptureForDeactivation();
    }

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        Focus();

        var props = e.GetCurrentPoint(this).Properties;
        if (_inputMode == ControlInputMode.GameRelativeLock && !_isPointerLocked && props.IsLeftButtonPressed)
        {
            EnterGameLock();
            _suppressNextLeftButtonUp = true;
            var msg = _desktopInfo.DisplayServer == LinuxDisplayServer.Wayland && !_hasShownWaylandWarning
                ? "已进入相对控制（当前为 Wayland 会话，光标回中受限；按 Ctrl+Alt 释放）"
                : "已锁定鼠标 · 按 Ctrl+Alt 释放 · Ctrl+Alt+Shift+Q 断开";
            if (_desktopInfo.DisplayServer == LinuxDisplayServer.Wayland)
                _hasShownWaylandWarning = true;
            InputModeChanged?.Invoke(_inputMode, true, msg);
            e.Handled = true;
            return;
        }

        var btn = MapPressedButton(props.PointerUpdateKind);
        if (btn > 0)
            _session?.SendMouseButton(LinuxNativeStreamBridge.BtnActionPress, btn);

        e.Handled = true;
    }

    protected override void OnPointerReleased(PointerReleasedEventArgs e)
    {
        base.OnPointerReleased(e);
        var kind = e.GetCurrentPoint(this).Properties.PointerUpdateKind;
        if (kind == PointerUpdateKind.LeftButtonReleased && _suppressNextLeftButtonUp)
        {
            _suppressNextLeftButtonUp = false;
            e.Handled = true;
            return;
        }

        var btn = MapReleasedButton(kind);
        if (btn > 0)
            _session?.SendMouseButton(LinuxNativeStreamBridge.BtnActionRelease, btn);

        e.Handled = true;
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        var pos = e.GetPosition(this);

        if (_inputMode == ControlInputMode.GameRelativeLock && _isPointerLocked)
        {
            if (_ignoreNextWarpMove)
            {
                _ignoreNextWarpMove = false;
                _lastPointerPos = pos;
                return;
            }

            if (_lastPointerPos is { } prev)
            {
                var dx = (int)Math.Round(pos.X - prev.X);
                var dy = (int)Math.Round(pos.Y - prev.Y);
                if (dx != 0 || dy != 0)
                {
                    _session?.SendMouseMove(
                        (short)Math.Clamp(dx, short.MinValue, short.MaxValue),
                        (short)Math.Clamp(dy, short.MinValue, short.MaxValue));
                }
            }

            _lastPointerPos = pos;

            if (_desktopInfo.DisplayServer == LinuxDisplayServer.X11)
            {
                var center = new Point(Bounds.Width / 2.0, Bounds.Height / 2.0);
                if (Math.Abs(pos.X - center.X) > 24 || Math.Abs(pos.Y - center.Y) > 24)
                {
                    if (TryWarpCursorToCenterOnX11())
                        _lastPointerPos = center;
                }
            }

            e.Handled = true;
            return;
        }

        if (_session is not null)
        {
            var hostW = Math.Max(1, (int)Math.Round(Bounds.Width));
            var hostH = Math.Max(1, (int)Math.Round(Bounds.Height));
            var (sx, sy) = StreamViewportMapper.MapClientToStream(pos.X, pos.Y, hostW, hostH, _streamWidth, _streamHeight);
            _session.SendMousePosition(sx, sy, (short)Math.Max(1, _streamWidth), (short)Math.Max(1, _streamHeight));
        }

        _lastPointerPos = pos;
    }

    protected override void OnPointerWheelChanged(PointerWheelEventArgs e)
    {
        base.OnPointerWheelChanged(e);
        if (_session is null)
            return;

        if (Math.Abs(e.Delta.Y) > double.Epsilon)
        {
            var deltaV = (short)Math.Clamp(Math.Round(e.Delta.Y * 120.0), short.MinValue, short.MaxValue);
            if (deltaV != 0)
                _session.SendScrollV(deltaV);
        }

        if (Math.Abs(e.Delta.X) > double.Epsilon)
        {
            var deltaH = (short)Math.Clamp(Math.Round(e.Delta.X * 120.0), short.MinValue, short.MaxValue);
            if (deltaH != 0)
                _session.SendScrollH(deltaH);
        }

        e.Handled = true;
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (_keyboardSuspended)
            return;

        if (HandleKeyEvent(e.Key, e.KeyModifiers, isDown: true))
            e.Handled = true;
    }

    protected override void OnKeyUp(KeyEventArgs e)
    {
        base.OnKeyUp(e);
        if (_keyboardSuspended)
            return;

        if (HandleKeyEvent(e.Key, e.KeyModifiers, isDown: false))
            e.Handled = true;
    }

    protected override void OnTextInput(TextInputEventArgs e)
    {
        base.OnTextInput(e);
        if (_keyboardSuspended || _session is null || string.IsNullOrEmpty(e.Text))
            return;

        // Forward IME / composed UTF-8 text when not in raw game shortcut combinations.
        if (_inputMode == ControlInputMode.OfficeFreePointer &&
            !_modifiers.IsCtrlDown &&
            !_modifiers.IsAltDown &&
            !_modifiers.IsMetaDown &&
            e.Text.Any(c => !char.IsControl(c)))
        {
            _session.SendUtf8Text(e.Text);
            e.Handled = true;
        }
    }

    private bool HandleKeyEvent(Key key, KeyModifiers keyMods, bool isDown)
    {
        if (!LinuxKeyMapper.TryMapKey(key, out var vk, out var isExtended))
            return false;

        var ctrlDown = keyMods.HasFlag(KeyModifiers.Control) || _modifiers.IsCtrlDown;
        var altDown = keyMods.HasFlag(KeyModifiers.Alt) || _modifiers.IsAltDown;
        var shiftDown = keyMods.HasFlag(KeyModifiers.Shift) || _modifiers.IsShiftDown;

        var shortcut = SessionInputPolicy.ResolveShortcut(vk, isDown, ctrlDown, altDown, shiftDown, _isPointerLocked);
        if (shortcut != SessionShortcutAction.None)
            return ExecuteShortcutAction(shortcut);

        if (SessionInputPolicy.IsLocalOsEscapeKey(vk, altDown))
            return false;

        if (SessionInputPolicy.ShouldIgnoreKeyInOfficeMode(vk, _isPointerLocked))
            return false;

        _modifiers.Update(vk, isDown);
        var modsByte = _modifiers.ToMoonlightModifiers(isExtended);
        var action = isDown ? LinuxNativeStreamBridge.KeyDown : LinuxNativeStreamBridge.KeyUp;
        _session?.SendKeyEvent(SessionInputPolicy.ToMoonlightKeyCode(vk), action, modsByte);
        return true;
    }

    private bool ExecuteShortcutAction(SessionShortcutAction action)
    {
        switch (action)
        {
            case SessionShortcutAction.ReleasePointerLock:
                ExitGameLock();
                SendReleaseAllModifiers();
                InputModeChanged?.Invoke(_inputMode, false, "已释放光标锁定 · 点击画面可重新锁定");
                return true;

            case SessionShortcutAction.ToggleInputMode:
                var nextMode = _inputMode == ControlInputMode.OfficeFreePointer
                    ? ControlInputMode.GameRelativeLock
                    : ControlInputMode.OfficeFreePointer;
                var lockNow = nextMode == ControlInputMode.GameRelativeLock && IsPointerOver;
                SetInputMode(
                    nextMode,
                    nextMode == ControlInputMode.GameRelativeLock
                        ? (lockNow ? "已锁定鼠标 · 按 Ctrl+Alt 释放" : "游戏锁定已就绪：点击画面锁鼠")
                        : "已切换回办公自由指针模式",
                    lockImmediately: lockNow);
                return true;

            case SessionShortcutAction.ToggleFullscreen:
                FullscreenToggleRequested?.Invoke();
                return true;

            case SessionShortcutAction.DisconnectSession:
                DisconnectRequested?.Invoke();
                return true;

            case SessionShortcutAction.ToggleHelpOverlay:
                HelpToggleRequested?.Invoke();
                return true;

            default:
                return false;
        }
    }

    private void EnterGameLock()
    {
        _isPointerLocked = true;
        Cursor = new Cursor(StandardCursorType.None);
        if (_desktopInfo.DisplayServer == LinuxDisplayServer.X11)
        {
            TryWarpCursorToCenterOnX11();
            _lastPointerPos = new Point(Bounds.Width / 2.0, Bounds.Height / 2.0);
        }
    }

    private void ExitGameLock()
    {
        _isPointerLocked = false;
        _suppressNextLeftButtonUp = false;
        _ignoreNextWarpMove = false;
        Cursor = Cursor.Default;
    }

    private void SendReleaseAllModifiers()
    {
        if (_session is null)
        {
            _modifiers.Reset();
            return;
        }

        if (_modifiers.IsShiftDown)
            _session.SendKeyEvent(SessionInputPolicy.ToMoonlightKeyCode(SessionInputPolicy.VkLShift), LinuxNativeStreamBridge.KeyUp, 0);
        if (_modifiers.IsCtrlDown)
            _session.SendKeyEvent(SessionInputPolicy.ToMoonlightKeyCode(SessionInputPolicy.VkLControl), LinuxNativeStreamBridge.KeyUp, 0);
        if (_modifiers.IsAltDown)
            _session.SendKeyEvent(SessionInputPolicy.ToMoonlightKeyCode(SessionInputPolicy.VkLMenu), LinuxNativeStreamBridge.KeyUp, 0);
        if (_modifiers.IsMetaDown)
            _session.SendKeyEvent(SessionInputPolicy.ToMoonlightKeyCode(SessionInputPolicy.VkLWin), LinuxNativeStreamBridge.KeyUp, 0);

        _modifiers.Reset();
    }

    private static int MapPressedButton(PointerUpdateKind kind) => kind switch
    {
        PointerUpdateKind.LeftButtonPressed => LinuxNativeStreamBridge.BtnLeft,
        PointerUpdateKind.MiddleButtonPressed => LinuxNativeStreamBridge.BtnMiddle,
        PointerUpdateKind.RightButtonPressed => LinuxNativeStreamBridge.BtnRight,
        PointerUpdateKind.XButton1Pressed => LinuxNativeStreamBridge.BtnX1,
        PointerUpdateKind.XButton2Pressed => LinuxNativeStreamBridge.BtnX2,
        _ => 0,
    };

    private static int MapReleasedButton(PointerUpdateKind kind) => kind switch
    {
        PointerUpdateKind.LeftButtonReleased => LinuxNativeStreamBridge.BtnLeft,
        PointerUpdateKind.MiddleButtonReleased => LinuxNativeStreamBridge.BtnMiddle,
        PointerUpdateKind.RightButtonReleased => LinuxNativeStreamBridge.BtnRight,
        PointerUpdateKind.XButton1Released => LinuxNativeStreamBridge.BtnX1,
        PointerUpdateKind.XButton2Released => LinuxNativeStreamBridge.BtnX2,
        _ => 0,
    };

    private void OnDragOver(object? sender, DragEventArgs e)
    {
        if (e.Data.Contains(DataFormats.Files))
        {
            e.DragEffects = DragDropEffects.Copy;
            e.Handled = true;
        }
    }

    private void OnDrop(object? sender, DragEventArgs e)
    {
        var files = e.Data.GetFiles();
        if (files is null)
            return;

        var paths = files
            .Select(f => f.Path?.LocalPath)
            .Where(p => !string.IsNullOrWhiteSpace(p) && File.Exists(p))
            .Cast<string>()
            .ToArray();

        if (paths.Length > 0)
        {
            e.Handled = true;
            FilesDropped?.Invoke(paths);
        }
    }

    private bool TryWarpCursorToCenterOnX11()
    {
        if (!OperatingSystem.IsLinux())
            return false;

        try
        {
            var topLevel = TopLevel.GetTopLevel(this);
            var platformHandle = topLevel?.TryGetPlatformHandle();
            if (platformHandle is null || platformHandle.Handle == IntPtr.Zero)
                return false;

            if (_x11Display == IntPtr.Zero)
                _x11Display = XOpenDisplay(IntPtr.Zero);
            if (_x11Display == IntPtr.Zero)
                return false;

            var topLeft = this.TranslatePoint(new Point(0, 0), topLevel!);
            if (topLeft is null)
                return false;

            var scaling = topLevel!.RenderScaling;
            var centerX = (int)Math.Round((topLeft.Value.X + Bounds.Width / 2.0) * scaling);
            var centerY = (int)Math.Round((topLeft.Value.Y + Bounds.Height / 2.0) * scaling);

            _ignoreNextWarpMove = true;
            XWarpPointer(_x11Display, IntPtr.Zero, platformHandle.Handle, 0, 0, 0, 0, centerX, centerY);
            XFlush(_x11Display);
            return true;
        }
        catch (Exception ex) when (ex is DllNotFoundException or EntryPointNotFoundException)
        {
            return false;
        }
    }

    public void Dispose()
    {
        if (_session is not null)
        {
            _session.FrameReady -= OnNativeFrameReady;
            _session = null;
        }

        _bitmap?.Dispose();
        _bitmap = null;

        if (_x11Display != IntPtr.Zero)
        {
            try { XCloseDisplay(_x11Display); } catch { }
            _x11Display = IntPtr.Zero;
        }
    }

    [DllImport("libX11.so.6")]
    private static extern IntPtr XOpenDisplay(IntPtr displayName);

    [DllImport("libX11.so.6")]
    private static extern int XWarpPointer(
        IntPtr display,
        IntPtr srcW,
        IntPtr destW,
        int srcX,
        int srcY,
        uint srcWidth,
        uint srcHeight,
        int destX,
        int destY);

    [DllImport("libX11.so.6")]
    private static extern int XFlush(IntPtr display);

    [DllImport("libX11.so.6")]
    private static extern int XCloseDisplay(IntPtr display);
}
