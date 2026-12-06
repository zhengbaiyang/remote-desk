using System.Formats.Tar;
using System.IO.Compression;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Avalonia.Input;
using RemoteDesk.Linux.Streaming;

namespace RemoteDesk;

internal static class LinuxSupportChecks
{
    private static readonly JsonSerializerOptions WebJsonOptions = new(JsonSerializerDefaults.Web);

    public static IReadOnlyList<(string Name, Action Run)> CreateTests(string tempRoot) =>
    [
        ("SecretProtector AES-256-GCM round-trips aesgcm-u/aesgcm-m and detects tampering", () =>
        {
            var keyDir = Path.Combine(tempRoot, "secret-keys-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(keyDir);

            Equal("", SecretProtector.ProtectWithAesGcm("", SecretProtectionScope.CurrentUser, keyDir));

            var userCipher = SecretProtector.ProtectWithAesGcm("user-token-42!@#", SecretProtectionScope.CurrentUser, keyDir);
            Equal(true, userCipher.StartsWith("aesgcm-u:", StringComparison.Ordinal));
            Equal("user-token-42!@#", SecretProtector.UnprotectAesGcm(userCipher, keyDir));
            Equal("user-token-42!@#", SecretProtector.Unprotect(userCipher, keyDir));
            Equal(true, SecretProtector.TryUnprotect(userCipher, out var userPlain, keyDir));
            Equal("user-token-42!@#", userPlain);

            var machineCipher = SecretProtector.ProtectWithAesGcm("machine-key-99", SecretProtectionScope.LocalMachine, keyDir);
            Equal(true, machineCipher.StartsWith("aesgcm-m:", StringComparison.Ordinal));
            Equal("machine-key-99", SecretProtector.UnprotectAesGcm(machineCipher, keyDir));
            Equal(true, SecretProtector.TryUnprotect(machineCipher, out var machinePlain, keyDir));
            Equal("machine-key-99", machinePlain);

            // Tampering with ciphertext/tag must fail GCM authentication.
            var rawPayload = Convert.FromBase64String(userCipher["aesgcm-u:".Length..]);
            rawPayload[^1] ^= 0xFF;
            var tampered = "aesgcm-u:" + Convert.ToBase64String(rawPayload);
            Throws<CryptographicException>(() => SecretProtector.UnprotectAesGcm(tampered, keyDir));
            Equal(false, SecretProtector.TryUnprotect(tampered, out _, keyDir));

            // Swapping scope prefix changes HKDF info and must fail authentication.
            var wrongScope = "aesgcm-m:" + userCipher["aesgcm-u:".Length..];
            Throws<CryptographicException>(() => SecretProtector.UnprotectAesGcm(wrongScope, keyDir));
        }),

        ("EngineCatalog.GetForPlatform selects Linux x64 assets for EasyTier and Sunshine", () =>
        {
            var easyTier = EngineCatalog.GetForPlatform(EngineKind.EasyTier, isLinux: true);
            Equal("easytier-core", easyTier.ExecutableName);

            var etZip = EngineCatalog.SelectBestAsset(easyTier, [
                ("easytier-windows-x86_64-v2.4.5.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.4.5/easytier-windows-x86_64-v2.4.5.zip"),
                ("easytier-linux-aarch64-v2.4.5.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.4.5/easytier-linux-aarch64-v2.4.5.zip"),
                ("easytier-linux-x86_64-musl-v2.4.5.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.4.5/easytier-linux-x86_64-musl-v2.4.5.zip"),
                ("easytier-linux-x86_64-v2.4.5.tar.gz", "https://github.com/EasyTier/EasyTier/releases/download/v2.4.5/easytier-linux-x86_64-v2.4.5.tar.gz"),
                ("easytier-linux-x86_64-v2.4.5.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.4.5/easytier-linux-x86_64-v2.4.5.zip"),
            ]);
            Equal("easytier-linux-x86_64-v2.4.5.zip", etZip?.Name);

            var etTar = EngineCatalog.SelectBestAsset(easyTier, [
                ("easytier-linux-arm64-v2.4.5.tar.gz", "https://github.com/EasyTier/EasyTier/releases/download/v2.4.5/easytier-linux-arm64-v2.4.5.tar.gz"),
                ("easytier-linux-x86_64-musl-v2.4.5.tar.gz", "https://github.com/EasyTier/EasyTier/releases/download/v2.4.5/easytier-linux-x86_64-musl-v2.4.5.tar.gz"),
                ("easytier-linux-x86_64-v2.4.5.tar.gz", "https://github.com/EasyTier/EasyTier/releases/download/v2.4.5/easytier-linux-x86_64-v2.4.5.tar.gz"),
            ]);
            Equal("easytier-linux-x86_64-v2.4.5.tar.gz", etTar?.Name);

            var sunshineGeneric = EngineCatalog.GetForPlatform(EngineKind.Sunshine, isLinux: true);
            Equal("sunshine", sunshineGeneric.ExecutableName);

            var sunAppImage = EngineCatalog.SelectBestAsset(sunshineGeneric, [
                ("sunshine-windows-portable.zip", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-windows-portable.zip"),
                ("sunshine-ubuntu-24.04-arm64.deb", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-ubuntu-24.04-arm64.deb"),
                ("sunshine-ubuntu-24.04-amd64.deb", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-ubuntu-24.04-amd64.deb"),
                ("sunshine.AppImage", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine.AppImage"),
            ]);
            Equal("sunshine.AppImage", sunAppImage?.Name);

            var sunshineUbuntu = EngineCatalog.GetForPlatform(EngineKind.Sunshine, isLinux: true, linuxDistroVersion: "24.04");
            var sunDeb = EngineCatalog.SelectBestAsset(sunshineUbuntu, [
                ("sunshine.AppImage", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine.AppImage"),
                ("sunshine-ubuntu-22.04-amd64.deb", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-ubuntu-22.04-amd64.deb"),
                ("sunshine-ubuntu-24.04-amd64.deb", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-ubuntu-24.04-amd64.deb"),
            ]);
            Equal("sunshine-ubuntu-24.04-amd64.deb", sunDeb?.Name);

            var sunTar = EngineCatalog.SelectBestAsset(sunshineGeneric, [
                ("sunshine-linux-arm64.tar.gz", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-linux-arm64.tar.gz"),
                ("sunshine-linux-x86_64.tar.gz", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-linux-x86_64.tar.gz"),
            ]);
            Equal("sunshine-linux-x86_64.tar.gz", sunTar?.Name);
        }),

        ("EngineManager.ExtractTarGzSafely validates entries, rejects traversal/symlinks, and supports .deb/.AppImage", () =>
        {
            var workDir = Path.Combine(tempRoot, "targz-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(workDir);

            // 1. Valid tar.gz extraction
            var validTarGz = Path.Combine(workDir, "valid.tar.gz");
            WriteTarGz(validTarGz, [
                ("./bin/easytier-core", TarEntryType.RegularFile, "ELF-BIN", null),
                ("config/default.toml", TarEntryType.RegularFile, "port = 11010", null),
            ]);
            var validDest = Path.Combine(workDir, "out-valid");
            EngineManager.ExtractTarGzSafely(validTarGz, validDest);
            Equal("ELF-BIN", File.ReadAllText(Path.Combine(validDest, "bin", "easytier-core")));
            Equal("port = 11010", File.ReadAllText(Path.Combine(validDest, "config", "default.toml")));

            // 2. Tar-Slip ../ traversal rejection
            var slipTarGz = Path.Combine(workDir, "slip.tar.gz");
            WriteTarGz(slipTarGz, [
                ("../escape.txt", TarEntryType.RegularFile, "pwn", null),
            ]);
            Throws<InvalidDataException>(() => EngineManager.ExtractTarGzSafely(slipTarGz, Path.Combine(workDir, "out-slip")));

            // 3. Absolute path rejection
            var absTarGz = Path.Combine(workDir, "abs.tar.gz");
            WriteTarGz(absTarGz, [
                ("/etc/passwd", TarEntryType.RegularFile, "pwn", null),
            ]);
            Throws<InvalidDataException>(() => EngineManager.ExtractTarGzSafely(absTarGz, Path.Combine(workDir, "out-abs")));

            // 4. Symbolic link rejection
            var symlinkTarGz = Path.Combine(workDir, "symlink.tar.gz");
            WriteTarGz(symlinkTarGz, [
                ("evil-link", TarEntryType.SymbolicLink, "", "/etc/shadow"),
            ]);
            Throws<InvalidDataException>(() => EngineManager.ExtractTarGzSafely(symlinkTarGz, Path.Combine(workDir, "out-sym")));

            // 5. .deb / .AppImage extension & local install validation
            Equal(true, EngineCatalog.IsSupportedPackageExtension("sunshine.AppImage"));
            Equal(true, EngineCatalog.IsSupportedPackageExtension("sunshine.deb"));
            Equal(true, EngineCatalog.IsSupportedPackageExtension("easytier.tar.gz"));
            Equal(false, EngineCatalog.IsSupportedPackageExtension("sunshine.rpm"));

            var engineRoot = Path.Combine(workDir, "engines");
            var manager = new EngineManager(engineRoot);

            var badPkg = Path.Combine(workDir, "bad.rpm");
            File.WriteAllText(badPkg, "not-supported");
            Throws<NotSupportedException>(() =>
                manager.InstallFromLocalFileAsync(EngineKind.EasyTier, badPkg).GetAwaiter().GetResult());

            if (OperatingSystem.IsLinux())
            {
                var appImagePath = Path.Combine(workDir, "Sunshine.AppImage");
                File.WriteAllBytes(appImagePath, [0x7F, (byte)'E', (byte)'L', (byte)'F', 0x02, 0x01, 0x01, 0x00]);
                var appImageStatus = manager.InstallFromLocalFileAsync(EngineKind.Sunshine, appImagePath).GetAwaiter().GetResult();
                Equal(EngineInstallState.ManagedInstalled, appImageStatus.State);
                Equal(true, !string.IsNullOrWhiteSpace(appImageStatus.ExecutablePath) && File.Exists(appImageStatus.ExecutablePath));

                var invalidDeb = Path.Combine(workDir, "broken.deb");
                File.WriteAllText(invalidDeb, "not-a-deb");
                Throws<InvalidDataException>(() =>
                    manager.InstallFromLocalFileAsync(EngineKind.Sunshine, invalidDeb).GetAwaiter().GetResult());
            }
            else
            {
                var fakeDeb = Path.Combine(workDir, "sunshine.deb");
                File.WriteAllText(fakeDeb, "deb-placeholder");
                Throws<NotSupportedException>(() =>
                    manager.InstallFromLocalFileAsync(EngineKind.Sunshine, fakeDeb).GetAwaiter().GetResult());
            }
        }),

        ("AppUpdateService.SelectSetupAsset(isLinux: true) picks .deb or tar.gz and builds install hint", () =>
        {
            ReleaseAssetInfo[] mixedAssets =
            [
                new("RemoteDesk.Windows-win-Setup.exe", "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.1.10/RemoteDesk.Windows-win-Setup.exe", 50_000_000),
                new("remotedesk_2.1.10_arm64.deb", "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.1.10/remotedesk_2.1.10_arm64.deb", 40_000_000),
                new("remotedesk_2.1.10_amd64.deb.sha256", "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.1.10/remotedesk_2.1.10_amd64.deb.sha256", 128),
                new("remotedesk-linux-x64.tar.gz", "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.1.10/remotedesk-linux-x64.tar.gz", 42_000_000),
                new("remotedesk_2.1.10_amd64.deb", "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.1.10/remotedesk_2.1.10_amd64.deb", 45_000_000),
            ];

            var debChoice = AppUpdateService.SelectSetupAsset(mixedAssets, isLinux: true);
            Equal("remotedesk_2.1.10_amd64.deb", debChoice?.Name);

            var tarFallback = AppUpdateService.SelectSetupAsset(
            [
                new("RemoteDesk.Windows-win-Setup.exe", "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.1.10/RemoteDesk.Windows-win-Setup.exe", 50_000_000),
                new("remotedesk-linux-arm64.tar.gz", "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.1.10/remotedesk-linux-arm64.tar.gz", 40_000_000),
                new("remotedesk-linux-x64.tar.gz", "https://github.com/zhengbaiyang/remote-desk/releases/download/v2.1.10/remotedesk-linux-x64.tar.gz", 42_000_000),
            ], isLinux: true);
            Equal("remotedesk-linux-x64.tar.gz", tarFallback?.Name);

            Equal("sudo apt install \"/tmp/remotedesk_2.1.10_amd64.deb\"", AppUpdateService.BuildLinuxDebInstallHint("  /tmp/remotedesk_2.1.10_amd64.deb  "));
            Throws<ArgumentException>(() => AppUpdateService.BuildLinuxDebInstallHint("   "));
        }),

        ("HostServiceManager blocks Linux virtual NICs and classifies Linux PCI GPU vendors", () =>
        {
            string[] virtualNics = ["docker0", "br-abc", "veth123", "tun0", "tap0", "wg0"];
            foreach (var nic in virtualNics)
                Equal(true, HostServiceManager.IsVirtualOrProxyAdapter(nic, null));

            string[] physicalNics = ["eth0", "enp3s0", "wlan0", "wlp2s0"];
            foreach (var nic in physicalNics)
                Equal(false, HostServiceManager.IsVirtualOrProxyAdapter(nic, null));

            var nv = HostServiceManager.ClassifyLinuxPciVendor("0x10de", "NVIDIA GeForce RTX 4070");
            Equal(new GpuEncoderInfo("NVIDIA GeForce RTX 4070", "NVIDIA", "NVENC"), nv);

            var intel = HostServiceManager.ClassifyLinuxPciVendor("0x8086");
            Equal(new GpuEncoderInfo("Intel GPU", "Intel", "VA-API/QSV"), intel);

            var amd = HostServiceManager.ClassifyLinuxPciVendor("0x1002", "AMD Radeon RX 7900");
            Equal(new GpuEncoderInfo("AMD Radeon RX 7900", "AMD", "VA-API/AMF"), amd);

            Equal<GpuEncoderInfo?>(null, HostServiceManager.ClassifyLinuxPciVendor("0x1234"));
        }),

        ("LinuxDesktopSessionInfo.ParseEnvironment classifies X11, Wayland, Headless, and Unknown", () =>
        {
            var x11 = LinuxDesktopSessionInfo.ParseEnvironment("x11", null, ":0", "GNOME");
            Equal(LinuxDisplayServer.X11, x11.DisplayServer);
            Equal(":0", x11.Display);
            Equal("GNOME", x11.DesktopEnvironment);

            var wayland = LinuxDesktopSessionInfo.ParseEnvironment("wayland", "wayland-0", ":0", "KDE");
            Equal(LinuxDisplayServer.Wayland, wayland.DisplayServer);
            Equal("wayland-0", wayland.WaylandDisplay);

            var headlessTty = LinuxDesktopSessionInfo.ParseEnvironment("tty", null, null, null);
            Equal(LinuxDisplayServer.Headless, headlessTty.DisplayServer);

            var headlessEmpty = LinuxDesktopSessionInfo.ParseEnvironment(null, null, null, null);
            Equal(LinuxDisplayServer.Headless, headlessEmpty.DisplayServer);

            var unknown = LinuxDesktopSessionInfo.ParseEnvironment("mir", null, null, null);
            Equal(LinuxDisplayServer.Unknown, unknown.DisplayServer);

            // Env var fallback when XDG_SESSION_TYPE is unset
            Equal(LinuxDisplayServer.Wayland, LinuxDesktopSessionInfo.ParseEnvironment(null, "wayland-1", ":0", null).DisplayServer);
            Equal(LinuxDisplayServer.X11, LinuxDesktopSessionInfo.ParseEnvironment(null, null, ":1", null).DisplayServer);
        }),

        ("LinuxXrandrParser parses multi-output xrandr fixtures and rejects injection in apply arguments", () =>
        {
            const string fixture = """
                Screen 0: minimum 320 x 200, current 2560 x 1440, maximum 16384 x 16384
                eDP-1 disconnected (normal left inverted right x axis y axis)
                HDMI-1 connected 1920x1080+2560+0 (normal left inverted right x axis y axis) 527mm x 296mm
                   1920x1080     60.00*+  50.00
                   1280x720      60.00
                DP-2 connected primary 2560x1440+0+0 (normal left inverted right x axis y axis) 597mm x 336mm
                   2560x1440    144.00*+  60.00 +  59.95
                   1920x1080    120.00    60.00
                   1920x1080     60.00
                """;

            var parsed = LinuxXrandrParser.Parse(fixture);
            Equal("DP-2", parsed.PrimaryOutput);
            Equal(new DisplayModeInfo(2560, 1440, 144), parsed.CurrentMode);
            Equal(4, parsed.SupportedModes.Length);
            Equal(new DisplayModeInfo(2560, 1440, 144), parsed.SupportedModes[0]);
            Equal(new DisplayModeInfo(2560, 1440, 60), parsed.SupportedModes[1]);
            Equal(new DisplayModeInfo(1920, 1080, 120), parsed.SupportedModes[2]);
            Equal(new DisplayModeInfo(1920, 1080, 60), parsed.SupportedModes[3]);

            var args = LinuxXrandrParser.BuildXrandrApplyArguments("DP-2", 2560, 1440, 144);
            Equal("--output|DP-2|--mode|2560x1440|--rate|144", string.Join('|', args));

            string[] badOutputs = ["", "   ", "-DP-2", "DP-2;rm -rf /", "DP-2 && calc", "DP 2", "DP-2\nid"];
            foreach (var bad in badOutputs)
                Throws<ArgumentException>(() => LinuxXrandrParser.BuildXrandrApplyArguments(bad, 1920, 1080, 60));

            Throws<ArgumentOutOfRangeException>(() => LinuxXrandrParser.BuildXrandrApplyArguments("DP-2", 0, 1080, 60));
            Throws<ArgumentOutOfRangeException>(() => LinuxXrandrParser.BuildXrandrApplyArguments("DP-2", 1920, 99999, 60));
            Throws<ArgumentOutOfRangeException>(() => LinuxXrandrParser.BuildXrandrApplyArguments("DP-2", 1920, 1080, 0));
        }),

        ("LinuxXrandrParser preserves fractional refresh rates, rejects malformed rates, and builds 3-step restore chain", () =>
        {
            const string fixture5995 = """
                Screen 0: minimum 320 x 200, current 1920 x 1080, maximum 16384 x 16384
                HDMI-1 connected primary 1920x1080+0+0 (normal left inverted right x axis y axis) 527mm x 296mm
                   1920x1080     60.00 +  59.95*   50.00
                   1280x720      60.00
                """;
            var parsed5995 = LinuxXrandrParser.Parse(fixture5995);
            Equal("HDMI-1", parsed5995.PrimaryOutput);
            Equal(new DisplayModeInfo(1920, 1080, 60), parsed5995.CurrentMode);
            Equal("59.95", parsed5995.CurrentExactRefreshRate);

            const string fixture14398 = """
                Screen 0: minimum 320 x 200, current 2560 x 1440, maximum 16384 x 16384
                DP-2 connected primary 2560x1440+0+0 (normal left inverted right x axis y axis) 597mm x 336mm
                   2560x1440    143.98*+  60.00
                """;
            var parsed14398 = LinuxXrandrParser.Parse(fixture14398);
            Equal("DP-2", parsed14398.PrimaryOutput);
            Equal(new DisplayModeInfo(2560, 1440, 144), parsed14398.CurrentMode);
            Equal("143.98", parsed14398.CurrentExactRefreshRate);

            // Valid fractional & integer refresh rates pass strict regex validation.
            Equal(true, LinuxXrandrParser.TryValidateExactRefreshRate("59.95", out var norm5995));
            Equal("59.95", norm5995);
            Equal(true, LinuxXrandrParser.TryValidateExactRefreshRate(" 143.98 ", out var norm14398));
            Equal("143.98", norm14398);
            Equal(true, LinuxXrandrParser.TryValidateExactRefreshRate("60", out var norm60));
            Equal("60", norm60);

            // Malformed, out-of-range, and command-injection strings must be rejected.
            string?[] badRates =
            [
                null,
                "",
                "   ",
                "0",
                "0.00",
                "-60",
                "1000.01",
                "60.1.2",
                "60.",
                ".95",
                "59.95Hz",
                "59.95;rm -rf /",
                "59.95 && id",
                "59.95\n--off",
                "NaN",
                "Infinity",
            ];
            foreach (var bad in badRates)
                Equal(false, LinuxXrandrParser.TryValidateExactRefreshRate(bad, out _));

            // 3-step fallback chain when exact fractional refresh rate is valid.
            var chain14398 = LinuxXrandrParser.BuildRestoreArgumentChain("DP-2", 2560, 1440, "143.98");
            Equal(3, chain14398.Count);
            Equal("--output|DP-2|--mode|2560x1440|--rate|143.98", string.Join('|', chain14398[0]));
            Equal("--output|DP-2|--mode|2560x1440", string.Join('|', chain14398[1]));
            Equal("--output|DP-2|--preferred", string.Join('|', chain14398[2]));

            var chain5995 = LinuxXrandrParser.BuildRestoreArgumentChain("HDMI-1", 1920, 1080, "59.95");
            Equal(3, chain5995.Count);
            Equal("--output|HDMI-1|--mode|1920x1080|--rate|59.95", string.Join('|', chain5995[0]));
            Equal("--output|HDMI-1|--mode|1920x1080", string.Join('|', chain5995[1]));
            Equal("--output|HDMI-1|--preferred", string.Join('|', chain5995[2]));

            // Invalid/injected rate omits --rate step and safely falls back to 2-step chain.
            var chainInjected = LinuxXrandrParser.BuildRestoreArgumentChain("DP-2", 2560, 1440, "59.95; rm -rf /");
            Equal(2, chainInjected.Count);
            Equal("--output|DP-2|--mode|2560x1440", string.Join('|', chainInjected[0]));
            Equal("--output|DP-2|--preferred", string.Join('|', chainInjected[1]));

            var chainNull = LinuxXrandrParser.BuildRestoreArgumentChain("DP-2", 2560, 1440, null);
            Equal(2, chainNull.Count);
            Equal("--output|DP-2|--mode|2560x1440", string.Join('|', chainNull[0]));
            Equal("--output|DP-2|--preferred", string.Join('|', chainNull[1]));

            Throws<ArgumentException>(() => LinuxXrandrParser.BuildRestoreArgumentChain("DP-2;id", 1920, 1080, "59.95"));
            Throws<ArgumentOutOfRangeException>(() => LinuxXrandrParser.BuildRestoreArgumentChain("DP-2", 0, 1080, "59.95"));
            Throws<ArgumentOutOfRangeException>(() => LinuxXrandrParser.BuildRestoreArgumentChain("DP-2", 1920, -1, "59.95"));
        }),

        ("LinuxKeyMapper.TryMapKey maps A-Z, D0-D9, F1-F12, modifiers, navigation, and arrows", () =>
        {
            for (var i = 0; i < 26; i++)
            {
                var key = (Key)((int)Key.A + i);
                Equal(true, LinuxKeyMapper.TryMapKey(key, out var vk, out var ext));
                Equal((short)('A' + i), vk);
                Equal(false, ext);
            }

            for (var i = 0; i < 10; i++)
            {
                var key = (Key)((int)Key.D0 + i);
                Equal(true, LinuxKeyMapper.TryMapKey(key, out var vk, out var ext));
                Equal((short)('0' + i), vk);
                Equal(false, ext);
            }

            for (var i = 0; i < 12; i++)
            {
                var key = (Key)((int)Key.F1 + i);
                Equal(true, LinuxKeyMapper.TryMapKey(key, out var vk, out var ext));
                Equal((short)(0x70 + i), vk);
                Equal(false, ext);
            }

            AssertKey(Key.LeftShift, 0xA0, false);
            AssertKey(Key.RightCtrl, 0xA3, true);
            AssertKey(Key.LWin, 0x5B, true);
            AssertKey(Key.LeftAlt, 0xA4, false);
            AssertKey(Key.Delete, 0x2E, true);
            AssertKey(Key.Enter, 0x0D, false);
            AssertKey(Key.Escape, 0x1B, false);
            AssertKey(Key.Left, 0x25, true);
            AssertKey(Key.Up, 0x26, true);
            AssertKey(Key.Right, 0x27, true);
            AssertKey(Key.Down, 0x28, true);

            Equal(false, LinuxKeyMapper.TryMapKey(Key.None, out _, out _));
        }),

        ("LinuxAgentIpcClient completes Unix Domain Socket round-trip against live local listener", () =>
        {
            var sockPath = Path.Combine(Path.GetTempPath(), $"rd-ipc-{Guid.NewGuid():N}"[..16] + ".sock");
            if (File.Exists(sockPath))
                File.Delete(sockPath);

            var expectedStatus = new AgentRuntimeStatus(
                ServiceRunning: true,
                IsSystemService: false,
                EasyTierRunning: true,
                EasyTierVirtualIpv4: "10.126.126.5",
                EasyTierPeers: [],
                EasyTierDetail: "ready",
                SunshineRunning: true,
                SunshineManagedReady: true,
                AgentPort: AgentIpcConstants.DefaultAgentPort,
                HostModeEnabled: true,
                SecurityPinRequired: true,
                LastCheckinUtc: 1700000000,
                LastError: null);

            using var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            listener.Bind(new UnixDomainSocketEndPoint(sockPath));
            listener.Listen(4);

            string? receivedCommand = null;
            var serverTask = Task.Run(async () =>
            {
                using var client = await listener.AcceptAsync().ConfigureAwait(false);
                using var stream = new NetworkStream(client, ownsSocket: false);
                using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);
                using var writer = new StreamWriter(stream, new UTF8Encoding(false), leaveOpen: true) { AutoFlush = true };

                var line = await reader.ReadLineAsync().ConfigureAwait(false);
                var req = JsonSerializer.Deserialize<AgentIpcRequest>(line!, WebJsonOptions);
                receivedCommand = req?.Command;

                var resp = new AgentIpcResponse(true, JsonSerializer.Serialize(expectedStatus, WebJsonOptions));
                await writer.WriteLineAsync(JsonSerializer.Serialize(resp, WebJsonOptions)).ConfigureAwait(false);
            });

            try
            {
                var status = LinuxAgentIpcClient.TryGetStatusAsync(socketPathOverride: sockPath).GetAwaiter().GetResult();
                serverTask.GetAwaiter().GetResult();

                Equal("get_status", receivedCommand);
                Equal(true, status is not null);
                Equal(true, status!.ServiceRunning);
                Equal("10.126.126.5", status.EasyTierVirtualIpv4);
                Equal(AgentIpcConstants.DefaultAgentPort, status.AgentPort);
                Equal(true, status.SecurityPinRequired);

                var missingStatus = LinuxAgentIpcClient.TryGetStatusAsync(socketPathOverride: sockPath + ".missing").GetAwaiter().GetResult();
                Equal(true, missingStatus is null);
            }
            finally
            {
                if (File.Exists(sockPath))
                    File.Delete(sockPath);
            }
        }),
    ];

    private static void WriteTarGz(
        string archivePath,
        IEnumerable<(string Name, TarEntryType Type, string Content, string? LinkName)> entries)
    {
        using var fs = new FileStream(archivePath, FileMode.Create, FileAccess.Write, FileShare.None);
        using var gz = new GZipStream(fs, CompressionLevel.Fastest);
        using var writer = new TarWriter(gz, TarEntryFormat.Pax);

        foreach (var (name, type, content, linkName) in entries)
        {
            var entry = new PaxTarEntry(type, name);
            if (type == TarEntryType.SymbolicLink && linkName is not null)
            {
                entry.LinkName = linkName;
            }
            else if (type == TarEntryType.RegularFile)
            {
                var bytes = Encoding.UTF8.GetBytes(content);
                entry.DataStream = new MemoryStream(bytes);
            }

            writer.WriteEntry(entry);
        }
    }

    private static void AssertKey(Key key, short expectedVk, bool expectedExtended)
    {
        Equal(true, LinuxKeyMapper.TryMapKey(key, out var vk, out var ext));
        Equal(expectedVk, vk);
        Equal(expectedExtended, ext);
    }

    private static void Equal<T>(T expected, T actual)
    {
        if (!EqualityComparer<T>.Default.Equals(expected, actual))
            throw new InvalidOperationException($"Expected {expected}, got {actual}.");
    }

    private static void Throws<T>(Action action) where T : Exception
    {
        try
        {
            action();
        }
        catch (T)
        {
            return;
        }

        throw new InvalidOperationException($"Expected {typeof(T).Name}.");
    }
}
