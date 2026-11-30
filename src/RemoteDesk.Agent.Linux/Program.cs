using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;

namespace RemoteDesk;

internal static class Program
{
    private static async Task<int> Main(string[] args)
    {
        Console.OutputEncoding = Encoding.UTF8;
        Console.InputEncoding = Encoding.UTF8;

        if (args.Length == 0)
        {
            PrintHelp();
            return 0;
        }

        var cmd = args[0].Trim();
        var rest = args.Length > 1 ? args[1..] : [];

        switch (cmd.ToLowerInvariant())
        {
            case "--help":
            case "-h":
            case "help":
                PrintHelp();
                return 0;

            case "--version":
            case "-v":
            case "version":
                PrintVersion();
                return 0;

            case "--daemon":
                return await RunDaemonAsync(isSystemService: false).ConfigureAwait(false);

            case "--system-service":
                return await RunDaemonAsync(isSystemService: true).ConfigureAwait(false);

            case "--session-bridge":
                return await RunSessionBridgeAsync().ConfigureAwait(false);

            case "--install-service":
                return LinuxServiceInstaller.InstallOrUpdateAndStart();

            case "--uninstall-service":
            {
                var cleanup = rest.Any(a => string.Equals(a, "--cleanup-uninstall", StringComparison.OrdinalIgnoreCase) ||
                                            string.Equals(a, "--purge", StringComparison.OrdinalIgnoreCase));
                return LinuxServiceInstaller.StopAndUninstall(cleanupAllData: cleanup);
            }

            case "status":
                return await RunStatusCommandAsync().ConfigureAwait(false);

            case "login":
                return await RunAuthCommandAsync(isRegister: false, rest).ConfigureAwait(false);

            case "register":
                return await RunAuthCommandAsync(isRegister: true, rest).ConfigureAwait(false);

            case "host":
                return await RunHostCommandAsync(rest).ConfigureAwait(false);

            case "pair":
                return await RunPairCommandAsync(rest).ConfigureAwait(false);

            case "security-pin":
                return await RunSecurityPinCommandAsync(rest).ConfigureAwait(false);

            case "engines":
                return await RunEnginesCommandAsync(rest).ConfigureAwait(false);

            case "service":
                return RunServiceCommand(rest);

            default:
                Console.Error.WriteLine($"未知命令或参数：{cmd}");
                PrintHelp();
                return 1;
        }
    }

    private static async Task<int> RunDaemonAsync(bool isSystemService)
    {
        using var cts = new CancellationTokenSource();
        using var signalRegistrations = RegisterShutdownSignals(cts);

        using var runtime = new LinuxAgentDaemonRuntime(
            isSystemService: isSystemService,
            onStopRequested: () =>
            {
                try { cts.Cancel(); } catch { }
            });

        await runtime.StartAsync(cts.Token).ConfigureAwait(false);

        try
        {
            await Task.Delay(Timeout.Infinite, cts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
        }

        await runtime.StopAsync().ConfigureAwait(false);
        return 0;
    }

    private static async Task<int> RunSessionBridgeAsync()
    {
        using var cts = new CancellationTokenSource();
        using var signalRegistrations = RegisterShutdownSignals(cts);

        using var server = new LinuxSessionBridgeServer(logger: msg => Console.Error.WriteLine(msg));
        server.Start();

        try
        {
            await Task.Delay(Timeout.Infinite, cts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
        }

        await server.StopAsync().ConfigureAwait(false);
        return 0;
    }

    private static IDisposable RegisterShutdownSignals(CancellationTokenSource cts)
    {
        var registrations = new List<IDisposable>(2);

        try
        {
            registrations.Add(PosixSignalRegistration.Create(PosixSignal.SIGTERM, ctx =>
            {
                ctx.Cancel = true;
                try { cts.Cancel(); } catch { }
            }));
        }
        catch (PlatformNotSupportedException)
        {
        }

        try
        {
            registrations.Add(PosixSignalRegistration.Create(PosixSignal.SIGINT, ctx =>
            {
                ctx.Cancel = true;
                try { cts.Cancel(); } catch { }
            }));
        }
        catch (PlatformNotSupportedException)
        {
        }

        return new CompositeDisposable(registrations);
    }

    private static async Task<int> RunStatusCommandAsync()
    {
        var store = new SettingsStore();
        var settings = store.Load();
        var daemonStatus = await LinuxAgentIpcClient.TryGetStatusAsync().ConfigureAwait(false);
        var systemd = LinuxServiceInstaller.GetServiceStatus();
        var bridge = LinuxServiceInstaller.GetSessionBridgeServiceStatus();
        var desktop = LinuxDesktopSessionInfo.DetectCurrent();
        var net = HostServiceManager.GetLocalNetworkInfo();
        var gpus = HostServiceManager.DetectGpuEncoders();
        var engineManager = new EngineManager();
        var etEngine = engineManager.Inspect(EngineKind.EasyTier, settings.EasyTierPath);
        var ssEngine = engineManager.Inspect(EngineKind.Sunshine, settings.SunshinePath);

        Console.WriteLine($"RemoteDesk Linux Agent v{GetVersionString()}");
        Console.WriteLine($"操作系统:       {AgentIpcConstants.GetOsVersionDisplay()}");
        Console.WriteLine($"主机名:         {net.HostName} ({settings.LocalDeviceName ?? "未自定义"})");
        Console.WriteLine($"设备标识:       {settings.LocalDeviceKey ?? "(未生成)"}");
        Console.WriteLine($"桌面会话:       {desktop.DisplayServer} (DISPLAY={desktop.Display ?? "-"}, WAYLAND_DISPLAY={desktop.WaylandDisplay ?? "-"})");
        Console.WriteLine($"桌面工具:       xclip={YesNo(desktop.HasXclip)}, xsel={YesNo(desktop.HasXsel)}, wl-clipboard={YesNo(desktop.HasWlClipboard)}, xrandr={YesNo(desktop.HasXrandr)}");
        Console.WriteLine($"系统服务:       installed={YesNo(systemd.UnitInstalled)}, enabled={YesNo(systemd.Enabled)}, active={YesNo(systemd.Active)}");
        Console.WriteLine($"会话桥接服务:   installed={YesNo(bridge.Installed)}, enabled={YesNo(bridge.Enabled)}, active={YesNo(bridge.Active)}");

        if (daemonStatus is not null)
        {
            Console.WriteLine($"守护进程 IPC:   运行中 (systemService={daemonStatus.IsSystemService}, agentPort={daemonStatus.AgentPort})");
            Console.WriteLine($"EasyTier 状态:  {(daemonStatus.EasyTierRunning ? "运行中" : "未运行")} (虚拟 IP: {daemonStatus.EasyTierVirtualIpv4 ?? "-"}, {daemonStatus.EasyTierDetail ?? ""})");
            Console.WriteLine($"Sunshine 状态:  {(daemonStatus.SunshineRunning ? "运行中" : "未运行")} (托管就绪: {YesNo(daemonStatus.SunshineManagedReady)})");
            Console.WriteLine($"本机被控模式:   {(daemonStatus.HostModeEnabled ? "已开启" : "已关闭")} | 独立安全密码: {(daemonStatus.SecurityPinRequired ? "已开启" : "已关闭")}");
            if (!string.IsNullOrWhiteSpace(daemonStatus.LastError))
                Console.WriteLine($"最近错误:       {daemonStatus.LastError}");
        }
        else
        {
            Console.WriteLine("守护进程 IPC:   未连接（remotedesk-agent 未运行）");
            Console.WriteLine($"本机被控配置:   {(settings.HostModeEnabled ? "已开启" : "已关闭")} | 独立安全密码: {(settings.SecurityPinRequired ? "已开启" : "已关闭")}");
        }

        Console.WriteLine($"同步账号:       {(settings.Account is { Username.Length: > 0 } acc ? $"{acc.Username} @ {acc.ServerUrl}" : "未登录")}");
        Console.WriteLine($"EasyTier 引擎:  {etEngine.State} ({etEngine.ExecutablePath ?? "-"})");
        Console.WriteLine($"Sunshine 引擎:  {ssEngine.State} ({ssEngine.ExecutablePath ?? "-"})");
        Console.WriteLine($"局域网 IPv4:    {(net.IPv4Addresses.Count > 0 ? string.Join(", ", net.IPv4Addresses) : "-")}");
        Console.WriteLine($"GPU 硬编检测:   {(gpus.Count > 0 ? string.Join(", ", gpus.Select(g => $"{g.AdapterName} [{g.EncoderName}]")) : "无 / 软件编码")}");

        return 0;
    }

    private static async Task<int> RunAuthCommandAsync(bool isRegister, string[] args)
    {
        var opts = ParseOptions(args);
        var serverUrl = opts.GetValueOrDefault("server") ?? opts.GetValueOrDefault("url");
        var username = opts.GetValueOrDefault("user") ?? opts.GetValueOrDefault("username");
        var password = opts.GetValueOrDefault("password");
        var inviteCode = opts.GetValueOrDefault("invite") ?? opts.GetValueOrDefault("invite-code");
        var autoTrust = opts.ContainsKey("trust");

        var store = new SettingsStore();
        var settings = store.Load();

        if (string.IsNullOrWhiteSpace(serverUrl))
            serverUrl = PromptLine("同步服务器地址 (例如 https://example.com:11020)", settings.Account?.ServerUrl);
        if (string.IsNullOrWhiteSpace(username))
            username = PromptLine("用户名", settings.Account?.Username);
        if (string.IsNullOrWhiteSpace(password))
            password = PromptSecret("密码");
        if (isRegister && string.IsNullOrWhiteSpace(inviteCode))
            inviteCode = PromptLine("注册邀请码");

        if (string.IsNullOrWhiteSpace(serverUrl) || string.IsNullOrWhiteSpace(username) || string.IsNullOrWhiteSpace(password))
        {
            Console.Error.WriteLine("服务器地址、用户名和密码不能为空。");
            return 1;
        }

        if (isRegister && string.IsNullOrWhiteSpace(inviteCode))
        {
            Console.Error.WriteLine("注册账号需要提供邀请码。");
            return 1;
        }

        var normalizedUrl = SyncApiClient.NormalizeServerUrl(serverUrl);
        var client = new SyncApiClient();
        var expectedThumbprint = string.Equals(settings.Account?.ServerUrl, normalizedUrl, StringComparison.OrdinalIgnoreCase)
            ? settings.Account?.ServerCertThumbprint
            : null;

        try
        {
            var (health, observedThumbprint) = await client.CheckHealthAsync(
                normalizedUrl,
                expectedThumbprint,
                allowTrustOnFirstUse: true).ConfigureAwait(false);

            if (!string.IsNullOrWhiteSpace(observedThumbprint) &&
                !string.Equals(expectedThumbprint, observedThumbprint, StringComparison.OrdinalIgnoreCase))
            {
                if (!autoTrust && !ConfirmTofuThumbprint(normalizedUrl, observedThumbprint))
                {
                    Console.Error.WriteLine("已取消连接（未信任服务器证书指纹）。");
                    return 1;
                }
                expectedThumbprint = observedThumbprint;
            }

            SyncAuthResult auth = isRegister
                ? await client.RegisterAsync(normalizedUrl, username.Trim(), password, inviteCode!.Trim(), expectedThumbprint, allowTrustOnFirstUse: false).ConfigureAwait(false)
                : await client.LoginAsync(normalizedUrl, username.Trim(), password, expectedThumbprint, allowTrustOnFirstUse: false).ConfigureAwait(false);

            var deviceKey = EnsureLocalDeviceKey(settings, out settings);
            var net = HostServiceManager.GetLocalNetworkInfo();
            var localName = DeviceIdentityHelper.GetEffectiveLocalDeviceName(settings.LocalDeviceName, net.HostName);
            var gpus = HostServiceManager.DetectGpuEncoders();
            var ssExe = HostServiceManager.FindSunshineExecutable(settings.SunshinePath, null);
            var hostStatus = HostServiceManager.GetHostStatus(ssExe);

            var checkin = await client.CheckinDeviceAsync(
                normalizedUrl,
                auth.Token,
                new SyncCheckinRequest(
                    DeviceKey: deviceKey,
                    Name: localName,
                    Hostname: net.HostName,
                    LanIpv4: net.IPv4Addresses.FirstOrDefault(),
                    LanIpv6: net.IPv6Addresses.FirstOrDefault(),
                    SunshineReady: hostStatus.SunshineInstalled && hostStatus.SunshineRunning,
                    SunshinePort: SunshineManager.DefaultStreamPort,
                    AgentPort: AgentIpcConstants.DefaultAgentPort,
                    SecurityPinRequired: settings.SecurityPinRequired,
                    GpuEncoder: gpus.FirstOrDefault()?.EncoderName,
                    OsVersion: AgentIpcConstants.GetOsVersionDisplay()),
                expectedThumbprint).ConfigureAwait(false);

            var assignedIp = checkin.Device.VirtualIpv4;
            var protectedMesh = auth.MeshConfig with
            {
                NetworkSecret = SecretProtector.ProtectCurrentUser(auth.MeshConfig.NetworkSecret),
                AgentAuthKey = SecretProtector.ProtectCurrentUser(auth.MeshConfig.AgentAuthKey),
            };

            var updatedAccount = new AccountSettings
            {
                ServerUrl = normalizedUrl,
                ServerCertThumbprint = expectedThumbprint,
                UserId = auth.User.Id,
                Username = auth.User.Username,
                ProtectedSessionToken = SecretProtector.ProtectCurrentUser(auth.Token),
                MeshConfig = protectedMesh,
                AssignedVirtualIpv4 = assignedIp,
                AutoSyncEnabled = true,
            };

            var updatedEasyTier = new EasyTierConfig
            {
                Enabled = true,
                PeerUrl = auth.MeshConfig.PeerUrl,
                FallbackPeerUrl = string.IsNullOrWhiteSpace(auth.MeshConfig.FallbackWsUrl) ? null : auth.MeshConfig.FallbackWsUrl.Trim(),
                NetworkName = auth.MeshConfig.NetworkName,
                NetworkSecret = auth.MeshConfig.NetworkSecret,
                AutoAssignIpv4 = string.IsNullOrWhiteSpace(assignedIp),
                VirtualIpv4 = string.IsNullOrWhiteSpace(assignedIp) ? null : $"{assignedIp}/24",
                EnableRelayFallback = true,
                AutoStartWithApp = true,
            };

            var updatedSettings = settings with
            {
                Account = updatedAccount,
                EasyTier = updatedEasyTier,
            };
            store.Save(updatedSettings);

            await PushConfigToRunningDaemonAsync(updatedSettings, auth.MeshConfig.AgentAuthKey, auth.Token).ConfigureAwait(false);

            Console.WriteLine($"{(isRegister ? "注册" : "登录")}成功：{auth.User.Username}（虚拟 IP：{assignedIp ?? "动态分配"}，同步节点：{checkin.Devices.Count} 台）");
            return 0;
        }
        catch (SyncCertificateMismatchException ex)
        {
            Console.Error.WriteLine($"TLS 证书校验失败：{ex.Message}");
            Console.Error.WriteLine("如确认服务器已合法更换证书，可加 --trust 重新信任。");
            return 1;
        }
        catch (Exception ex) when (ex is SyncApiException or ArgumentException or IOException or HttpRequestException)
        {
            Console.Error.WriteLine($"{(isRegister ? "注册" : "登录")}失败：{ex.Message}");
            return 1;
        }
    }

    private static async Task<int> RunHostCommandAsync(string[] args)
    {
        if (args.Length == 0 || args[0].ToLowerInvariant() is not ("on" or "off"))
        {
            Console.Error.WriteLine("用法：remotedesk-agent host <on|off>");
            return 1;
        }

        var enable = string.Equals(args[0], "on", StringComparison.OrdinalIgnoreCase);
        var store = new SettingsStore();
        var settings = store.Load();
        var updated = settings with { HostModeEnabled = enable };
        store.Save(updated);

        var pushed = await PushConfigToRunningDaemonAsync(updated).ConfigureAwait(false);
        if (pushed)
        {
            var (ok, _, err) = enable
                ? await LinuxAgentIpcClient.StartSunshineAsync().ConfigureAwait(false)
                : await LinuxAgentIpcClient.StopSunshineAsync().ConfigureAwait(false);

            if (!ok)
            {
                Console.Error.WriteLine(err ?? "守护服务更新被控模式失败。");
                return 1;
            }

            Console.WriteLine(enable
                ? "已开启本机被控模式，并通知后台守护服务启动 Sunshine。"
                : "已关闭本机被控模式，并已停止 Sunshine。");
            return 0;
        }

        Console.WriteLine(enable
            ? "已保存本机被控模式为「开启」。当前后台守护服务未运行，请启动 remotedesk-agent.service 或 --daemon。"
            : "已保存本机被控模式为「关闭」。");
        return 0;
    }

    private static async Task<int> RunPairCommandAsync(string[] args)
    {
        var opts = ParseOptions(args);
        var pin = opts.GetValueOrDefault("pin");
        if (string.IsNullOrWhiteSpace(pin) && args.Length > 0 && !args[0].StartsWith('-'))
            pin = args[0];

        if (string.IsNullOrWhiteSpace(pin))
            pin = PromptLine("请输入 4 位 Moonlight/RemoteDesk 配对 PIN 码");

        pin = pin?.Trim() ?? "";
        if (pin.Length != 4 || !pin.All(char.IsAsciiDigit))
        {
            Console.Error.WriteLine("PIN 码必须为 4 位数字。");
            return 1;
        }

        var clientName = opts.GetValueOrDefault("name") ?? Environment.MachineName;
        var (ok, msg) = await LinuxAgentIpcClient.SubmitLocalPinAsync(pin, clientName).ConfigureAwait(false);
        if (ok)
        {
            Console.WriteLine(msg);
            return 0;
        }

        Console.Error.WriteLine(msg);
        return 1;
    }

    private static async Task<int> RunSecurityPinCommandAsync(string[] args)
    {
        var sub = args.Length > 0 ? args[0].ToLowerInvariant() : "status";
        var store = new SettingsStore();
        var settings = store.Load();

        switch (sub)
        {
            case "status":
                Console.WriteLine($"独立安全密码：{(settings.SecurityPinRequired ? "已开启" : "已关闭")}");
                return 0;

            case "off":
            {
                var updated = settings with
                {
                    SecurityPinRequired = false,
                    SecurityPinSalt = null,
                    SecurityPinHash = null,
                };
                store.Save(updated);

                if (await LinuxAgentIpcClient.TryGetStatusAsync().ConfigureAwait(false) is not null)
                {
                    var (ok, _, err) = await LinuxAgentIpcClient.SetSecurityPinAsync(required: false, newPin: null).ConfigureAwait(false);
                    if (!ok)
                    {
                        Console.Error.WriteLine(err ?? "守护服务同步安全密码状态失败。");
                        return 1;
                    }
                }

                Console.WriteLine("已关闭独立安全密码验证。");
                return 0;
            }

            case "on":
            {
                var pin = args.Length > 1 ? args[1] : PromptSecret("请输入 4~64 位独立安全密码");
                try
                {
                    var (salt, hash) = SecurityPinHasher.HashPin(pin ?? "");
                    var updated = settings with
                    {
                        SecurityPinRequired = true,
                        SecurityPinSalt = salt,
                        SecurityPinHash = hash,
                    };
                    store.Save(updated);

                    if (await LinuxAgentIpcClient.TryGetStatusAsync().ConfigureAwait(false) is not null)
                    {
                        var (ok, _, err) = await LinuxAgentIpcClient.SetSecurityPinAsync(required: true, newPin: pin).ConfigureAwait(false);
                        if (!ok)
                        {
                            Console.Error.WriteLine(err ?? "守护服务更新安全密码失败。");
                            return 1;
                        }
                    }

                    Console.WriteLine("已开启并保存独立安全密码。");
                    return 0;
                }
                catch (ArgumentException ex)
                {
                    Console.Error.WriteLine(ex.Message);
                    return 1;
                }
            }

            default:
                Console.Error.WriteLine("用法：remotedesk-agent security-pin <status|on [pin]|off>");
                return 1;
        }
    }

    private static async Task<int> RunEnginesCommandAsync(string[] args)
    {
        var sub = args.Length > 0 ? args[0].ToLowerInvariant() : "status";
        var store = new SettingsStore();
        var settings = store.Load();
        var manager = new EngineManager();

        if (sub is "status" or "list")
        {
            var et = manager.Inspect(EngineKind.EasyTier, settings.EasyTierPath);
            var ss = manager.Inspect(EngineKind.Sunshine, settings.SunshinePath);
            Console.WriteLine($"引擎根目录: {manager.RootDirectory}");
            Console.WriteLine($"- EasyTier: {et.State} | 版本: {et.InstalledVersion ?? "-"} | 路径: {et.ExecutablePath ?? "-"} ({et.DetailMessage})");
            Console.WriteLine($"- Sunshine: {ss.State} | 版本: {ss.InstalledVersion ?? "-"} | 路径: {ss.ExecutablePath ?? "-"} ({ss.DetailMessage})");
            return 0;
        }

        if (sub == "install")
        {
            if (args.Length < 2 || !TryParseEngineKind(args[1], out var kind))
            {
                Console.Error.WriteLine("用法：remotedesk-agent engines install <easytier|sunshine> [--mirror <prefix>]");
                return 1;
            }

            var opts = ParseOptions(args[2..]);
            var mirror = opts.GetValueOrDefault("mirror") ?? settings.DownloadMirrorPrefix;
            var progress = new Progress<EngineInstallProgress>(p =>
            {
                var pct = p.Percentage is double v ? $" ({v:F0}%)" : "";
                Console.WriteLine($"[{p.Kind}] {p.Stage}{pct}");
            });

            try
            {
                var status = await manager.InstallFromGitHubAsync(kind, mirror, progress).ConfigureAwait(false);
                Console.WriteLine($"安装完成：{status.Descriptor.DisplayName} -> {status.ExecutablePath}");
                return 0;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"安装失败：{ex.Message}");
                return 1;
            }
        }

        if (sub == "import")
        {
            if (args.Length < 3 || !TryParseEngineKind(args[1], out var kind))
            {
                Console.Error.WriteLine("用法：remotedesk-agent engines import <easytier|sunshine> <local-file-path>");
                return 1;
            }

            try
            {
                var status = await manager.InstallFromLocalFileAsync(kind, args[2]).ConfigureAwait(false);
                Console.WriteLine($"导入完成：{status.Descriptor.DisplayName} -> {status.ExecutablePath}");
                return 0;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"导入失败：{ex.Message}");
                return 1;
            }
        }

        if (sub == "uninstall")
        {
            if (args.Length < 2 || !TryParseEngineKind(args[1], out var kind))
            {
                Console.Error.WriteLine("用法：remotedesk-agent engines uninstall <easytier|sunshine>");
                return 1;
            }

            manager.UninstallManaged(kind);
            Console.WriteLine($"已卸载托管引擎：{kind}");
            return 0;
        }

        Console.Error.WriteLine("用法：remotedesk-agent engines <status|install|import|uninstall> ...");
        return 1;
    }

    private static int RunServiceCommand(string[] args)
    {
        var sub = args.Length > 0 ? args[0].ToLowerInvariant() : "status";
        switch (sub)
        {
            case "status":
            {
                var sys = LinuxServiceInstaller.GetServiceStatus();
                var bridge = LinuxServiceInstaller.GetSessionBridgeServiceStatus();
                Console.WriteLine($"系统服务 ({LinuxServiceInstaller.SystemdUnitName}):");
                Console.WriteLine($"  installed={YesNo(sys.UnitInstalled)}, enabled={YesNo(sys.Enabled)}, active={YesNo(sys.Active)}, unit={sys.UnitPath ?? "-"}");
                Console.WriteLine($"用户会话桥接 ({LinuxServiceInstaller.SessionBridgeUnitName}):");
                Console.WriteLine($"  installed={YesNo(bridge.Installed)}, enabled={YesNo(bridge.Enabled)}, active={YesNo(bridge.Active)}");
                return 0;
            }

            case "install":
                return LinuxServiceInstaller.InstallOrUpdateAndStart();

            case "uninstall":
            {
                var purge = args.Any(a => string.Equals(a, "--purge", StringComparison.OrdinalIgnoreCase) ||
                                          string.Equals(a, "--cleanup-uninstall", StringComparison.OrdinalIgnoreCase));
                return LinuxServiceInstaller.StopAndUninstall(cleanupAllData: purge);
            }

            case "start":
            {
                var (ok, msg) = LinuxServiceInstaller.StartSystemService();
                Console.WriteLine(msg);
                return ok ? 0 : 1;
            }

            case "stop":
            {
                var (ok, msg) = LinuxServiceInstaller.StopSystemService();
                Console.WriteLine(msg);
                return ok ? 0 : 1;
            }

            default:
                Console.Error.WriteLine("用法：remotedesk-agent service <status|install|uninstall [--purge]|start|stop>");
                return 1;
        }
    }

    private static async Task<bool> PushConfigToRunningDaemonAsync(
        AppSettings settings,
        string? plainAuthKeyOverride = null,
        string? plainTokenOverride = null)
    {
        if (await LinuxAgentIpcClient.TryGetStatusAsync().ConfigureAwait(false) is null)
            return false;

        var acc = settings.Account;
        var authKey = plainAuthKeyOverride;
        if (string.IsNullOrEmpty(authKey) && !string.IsNullOrEmpty(acc?.MeshConfig?.AgentAuthKey))
            SecretProtector.TryUnprotect(acc.MeshConfig.AgentAuthKey, out authKey);

        var sessionToken = plainTokenOverride;
        if (string.IsNullOrEmpty(sessionToken) && !string.IsNullOrEmpty(acc?.ProtectedSessionToken))
            SecretProtector.TryUnprotect(acc.ProtectedSessionToken, out sessionToken);

        var deviceKey = EnsureLocalDeviceKey(settings, out settings);
        var net = HostServiceManager.GetLocalNetworkInfo();
        var localName = DeviceIdentityHelper.GetEffectiveLocalDeviceName(settings.LocalDeviceName, net.HostName);

        var payload = new AgentApplyConfigPayload(
            EasyTierExecutablePath: EasyTierManager.FindCoreExecutable(settings.EasyTierPath, null),
            SunshineExecutablePath: HostServiceManager.FindSunshineExecutable(settings.SunshinePath, null),
            EasyTier: settings.EasyTier,
            HostModeEnabled: settings.HostModeEnabled,
            DeviceKey: deviceKey,
            DeviceName: localName,
            AccountId: acc is { UserId.Length: > 0 } ? acc.UserId : null,
            AgentAuthKey: authKey,
            AgentPort: AgentIpcConstants.DefaultAgentPort,
            SecurityPinRequired: settings.SecurityPinRequired,
            SecurityPinSalt: settings.SecurityPinSalt,
            SecurityPinHash: settings.SecurityPinHash,
            SyncServerUrl: acc is { ServerUrl.Length: > 0 } ? acc.ServerUrl : null,
            SyncServerCertThumbprint: acc?.ServerCertThumbprint,
            SyncSessionToken: sessionToken);

        var (ok, _, _) = await LinuxAgentIpcClient.ApplyConfigAsync(payload).ConfigureAwait(false);
        return ok;
    }

    private static string EnsureLocalDeviceKey(AppSettings current, out AppSettings updated)
    {
        if (!string.IsNullOrWhiteSpace(current.LocalDeviceKey))
        {
            updated = current;
            return current.LocalDeviceKey;
        }

        var key = $"dev-{Guid.NewGuid().ToString("N")[..16]}";
        updated = current with { LocalDeviceKey = key };
        try
        {
            new SettingsStore().Save(updated);
        }
        catch
        {
        }
        return key;
    }

    private static bool TryParseEngineKind(string raw, out EngineKind kind)
    {
        switch (raw.Trim().ToLowerInvariant())
        {
            case "easytier":
                kind = EngineKind.EasyTier;
                return true;
            case "sunshine":
                kind = EngineKind.Sunshine;
                return true;
            default:
                kind = default;
                return false;
        }
    }

    private static Dictionary<string, string> ParseOptions(string[] args)
    {
        var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        for (var i = 0; i < args.Length; i++)
        {
            var arg = args[i];
            if (!arg.StartsWith("--", StringComparison.Ordinal))
                continue;

            var key = arg[2..];
            var eq = key.IndexOf('=');
            if (eq > 0)
            {
                dict[key[..eq]] = key[(eq + 1)..];
            }
            else if (i + 1 < args.Length && !args[i + 1].StartsWith("--", StringComparison.Ordinal))
            {
                dict[key] = args[++i];
            }
            else
            {
                dict[key] = "true";
            }
        }
        return dict;
    }

    private static string PromptLine(string label, string? defaultValue = null)
    {
        Console.Write(string.IsNullOrWhiteSpace(defaultValue) ? $"{label}: " : $"{label} [{defaultValue}]: ");
        var line = Console.ReadLine()?.Trim();
        return string.IsNullOrEmpty(line) ? (defaultValue ?? "") : line;
    }

    private static string PromptSecret(string label)
    {
        Console.Write($"{label}: ");
        if (Console.IsInputRedirected)
            return (Console.ReadLine() ?? "").Trim();

        var sb = new StringBuilder();
        while (true)
        {
            var key = Console.ReadKey(intercept: true);
            if (key.Key == ConsoleKey.Enter)
            {
                Console.WriteLine();
                return sb.ToString();
            }
            if (key.Key == ConsoleKey.Backspace)
            {
                if (sb.Length > 0)
                    sb.Length--;
                continue;
            }
            if (!char.IsControl(key.KeyChar))
                sb.Append(key.KeyChar);
        }
    }

    private static bool ConfirmTofuThumbprint(string serverUrl, string thumbprint)
    {
        Console.WriteLine($"首次连接同步服务器 {serverUrl}，观测到 TLS 证书 SHA-256 指纹：");
        Console.WriteLine($"  {thumbprint}");
        Console.Write("是否信任该证书指纹并继续？[y/N]: ");
        var answer = Console.ReadLine()?.Trim();
        return string.Equals(answer, "y", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(answer, "yes", StringComparison.OrdinalIgnoreCase);
    }

    private static string GetVersionString()
    {
        var asm = typeof(Program).Assembly;
        var info = asm.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
        if (!string.IsNullOrWhiteSpace(info))
        {
            var plus = info.IndexOf('+');
            return plus > 0 ? info[..plus] : info;
        }
        return asm.GetName().Version?.ToString(3) ?? "2.1.10";
    }

    private static void PrintVersion() => Console.WriteLine($"remotedesk-agent {GetVersionString()}");

    private static string YesNo(bool value) => value ? "是" : "否";

    private static void PrintHelp()
    {
        Console.WriteLine($"""
            RemoteDesk Linux Host Agent v{GetVersionString()}

            用法:
              remotedesk-agent <命令> [选项]

            后台运行模式:
              --daemon                     以当前用户后台守护模式运行
              --system-service             以系统级 systemd 服务模式运行（需 root）
              --session-bridge             以桌面交互会话桥接模式运行（剪贴板/分辨率/锁屏）

            状态与账号:
              status                       查看守护进程、EasyTier、Sunshine、服务与硬件编码状态
              login [选项]                 登录同步账号并自动同步虚拟组网配置
                                           (--server <url> --user <name> --password <pw> [--trust])
              register [选项]              注册同步账号 (--invite <code> ...)

            被控与安全:
              host <on|off>                开启或关闭本机被控模式
              pair [--pin <4位>] [--name]  向本机 Sunshine 提交 4 位配对 PIN
              security-pin <status|on [pin]|off>
                                           管理本机独立安全密码

            引擎与系统服务:
              engines status               查看 EasyTier / Sunshine 托管引擎状态
              engines install <easytier|sunshine> [--mirror <url>]
                                           从 GitHub 下载安装托管引擎
              engines import <easytier|sunshine> <path>
                                           从本地安装包导入托管引擎
              engines uninstall <easytier|sunshine>
                                           卸载托管引擎
              service <status|install|uninstall [--purge]|start|stop>
                                           管理 remotedesk-agent.service（支持 pkexec/sudo 提权）

            其他:
              --version, -v                显示版本号
              --help, -h                   显示此帮助信息
            """);
    }

    private sealed class CompositeDisposable(IReadOnlyList<IDisposable> items) : IDisposable
    {
        public void Dispose()
        {
            foreach (var item in items)
            {
                try { item.Dispose(); } catch { }
            }
        }
    }
}
