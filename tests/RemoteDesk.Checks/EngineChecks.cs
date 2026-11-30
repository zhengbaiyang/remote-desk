using System.IO.Compression;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;

namespace RemoteDesk;

internal static class EngineChecks
{
    public static IReadOnlyList<(string Name, Action Run)> CreateTests(string tempRoot) =>
    [
        ("EngineCatalog.ApplyMirror handles valid, invalid, and non-GitHub URLs safely", () =>
        {
            const string ghUrl = "https://github.com/moonlight-stream/moonlight-qt/releases/download/v6.1.0/MoonlightPortable-x64-6.1.0.zip";
            Equal("https://ghfast.top/" + ghUrl, EngineCatalog.ApplyMirror(ghUrl, "https://ghfast.top"));
            Equal("https://ghfast.top/" + ghUrl, EngineCatalog.ApplyMirror(ghUrl, "https://ghfast.top/"));
            Equal("https://mirror.example.com/proxy/" + ghUrl, EngineCatalog.ApplyMirror(ghUrl, "  https://mirror.example.com/proxy  "));

            // Blank or invalid prefixes must leave the URL untouched.
            Equal(ghUrl, EngineCatalog.ApplyMirror(ghUrl, null));
            Equal(ghUrl, EngineCatalog.ApplyMirror(ghUrl, "   "));
            Equal(ghUrl, EngineCatalog.ApplyMirror(ghUrl, "http://insecure.example.com"));
            Equal(ghUrl, EngineCatalog.ApplyMirror(ghUrl, "not-a-url"));
            Equal(ghUrl, EngineCatalog.ApplyMirror(ghUrl, "https://user:pass@mirror.example.com"));
            Equal(ghUrl, EngineCatalog.ApplyMirror(ghUrl, "https://mirror.example.com/?x=1"));
            Equal(ghUrl, EngineCatalog.ApplyMirror(ghUrl, "https://github.com/"));

            // Non-GitHub or non-HTTPS URLs must remain untouched.
            const string nonGhUrl = "https://example.com/files/engine.zip";
            const string spoofGhUrl = "https://github.com.evil.example/a/b.zip";
            const string apiUrl = "https://api.github.com/repos/rustdesk/rustdesk/releases/latest";
            const string httpGhUrl = "http://github.com/rustdesk/rustdesk/releases/download/1.0/rustdesk.zip";
            Equal(nonGhUrl, EngineCatalog.ApplyMirror(nonGhUrl, "https://ghfast.top"));
            Equal(spoofGhUrl, EngineCatalog.ApplyMirror(spoofGhUrl, "https://ghfast.top"));
            Equal(apiUrl, EngineCatalog.ApplyMirror(apiUrl, "https://ghfast.top"));
            Equal(httpGhUrl, EngineCatalog.ApplyMirror(httpGhUrl, "https://ghfast.top"));
        }),

        ("EngineCatalog.SelectBestAsset picks portable x64 assets for Sunshine and EasyTier", () =>
        {
            var sunshinePrimary = EngineCatalog.SelectBestAsset(
                EngineCatalog.GetForPlatform(EngineKind.Sunshine, isLinux: false),
                [
                    ("sunshine-windows-installer.exe", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-windows-installer.exe"),
                    ("sunshine-windows-portable-arm64.zip", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-windows-portable-arm64.zip"),
                    ("sunshine-windows-debug.zip", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-windows-debug.zip"),
                    ("sunshine-windows-portable.zip", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-windows-portable.zip"),
                ]);
            Equal("sunshine-windows-portable.zip", sunshinePrimary?.Name);

            var sunshineFallback = EngineCatalog.SelectBestAsset(
                EngineCatalog.GetForPlatform(EngineKind.Sunshine, isLinux: false),
                [
                    ("sunshine-windows-installer.exe", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-windows-installer.exe"),
                    ("Sunshine-Windows-2025-Portable.zip", "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/Sunshine-Windows-2025-Portable.zip"),
                ]);
            Equal("Sunshine-Windows-2025-Portable.zip", sunshineFallback?.Name);

            // Real 2026 Sunshine assets: prefer Windows AMD64 lite zip over MSI, skip ARM64 & debuginfo.7z
            var sunshine2026Zip = EngineCatalog.SelectBestAsset(
                EngineCatalog.GetForPlatform(EngineKind.Sunshine, isLinux: false),
                [
                    ("Sunshine-Windows-ARM64-lite.zip", "https://github.com/LizardByte/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-ARM64-lite.zip"),
                    ("Sunshine-Windows-AMD64-debuginfo.7z", "https://github.com/LizardByte/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-AMD64-debuginfo.7z"),
                    ("Sunshine-Windows-AMD64-installer.msi", "https://github.com/LizardByte/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-AMD64-installer.msi"),
                    ("Sunshine-Windows-AMD64-lite.zip", "https://github.com/LizardByte/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-AMD64-lite.zip"),
                ]);
            Equal("Sunshine-Windows-AMD64-lite.zip", sunshine2026Zip?.Name);

            // MSI-only Sunshine release fallback selects AMD64 .msi
            var sunshineMsiFallback = EngineCatalog.SelectBestAsset(
                EngineCatalog.GetForPlatform(EngineKind.Sunshine, isLinux: false),
                [
                    ("Sunshine-Windows-ARM64-installer.msi", "https://github.com/LizardByte/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-ARM64-installer.msi"),
                    ("Sunshine-Windows-AMD64-debuginfo.7z", "https://github.com/LizardByte/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-AMD64-debuginfo.7z"),
                    ("Sunshine-Windows-AMD64-installer.msi", "https://github.com/LizardByte/Sunshine/releases/download/v2026.914.233613/Sunshine-Windows-AMD64-installer.msi"),
                ]);
            Equal("Sunshine-Windows-AMD64-installer.msi", sunshineMsiFallback?.Name);

            var msiPath = Path.Combine(tempRoot, "sunshine.msi");
            var msiOutDir = Path.Combine(tempRoot, "out");
            var args = EngineManager.BuildMsiExtractArguments(msiPath, msiOutDir + Path.DirectorySeparatorChar);
            Equal($"/a \"{msiPath}\" /qn TARGETDIR=\"{msiOutDir}\"", args);
            Throws<ArgumentException>(() => EngineManager.BuildMsiExtractArguments(Path.Combine(tempRoot, "\"bad.msi"), msiOutDir));
            Throws<ArgumentException>(() => EngineManager.BuildMsiExtractArguments(msiPath, Path.Combine(tempRoot, "bad\nout")));

            var easyTier = EngineCatalog.SelectBestAsset(
                EngineCatalog.GetForPlatform(EngineKind.EasyTier, isLinux: false),
                [
                    ("easytier-gui-windows-x86_64.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.2.0/easytier-gui-windows-x86_64.zip"),
                    ("easytier-linux-x86_64.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.2.0/easytier-linux-x86_64.zip"),
                    ("easytier-windows-x86_64-v2.2.0.zip", "https://github.com/EasyTier/EasyTier/releases/download/v2.2.0/easytier-windows-x86_64-v2.2.0.zip"),
                ]);
            Equal("easytier-windows-x86_64-v2.2.0.zip", easyTier?.Name);

            var none = EngineCatalog.SelectBestAsset(
                EngineCatalog.GetForPlatform(EngineKind.Sunshine, isLinux: false),
                [("sunshine-windows-portable.zip", "http://github.com/insecure.zip")]);
            Equal(true, none is null);
        }),

        ("EngineManager.InstallFromLocalFileAsync imports nested zip and direct exe", () =>
        {
            var root = Path.Combine(tempRoot, "engine-local-" + Guid.NewGuid().ToString("N"));
            var manager = new EngineManager(Path.Combine(root, "engines"));
            var sunshineExeName = EngineCatalog.Get(EngineKind.Sunshine).ExecutableName;
            var easyTierExeName = EngineCatalog.Get(EngineKind.EasyTier).ExecutableName;

            // Nested zip (depth 2) for Sunshine
            var zipPath = Path.Combine(root, "sunshine-portable.zip");
            CreateZip(zipPath,
                ($"Sunshine/bin/{sunshineExeName}", "MZ-SUNSHINE"u8.ToArray()),
                ("Sunshine/README.txt", "ok"u8.ToArray()));

            var reported = new List<EngineInstallProgress>();
            var progress = new SyncProgress<EngineInstallProgress>(reported.Add);

            var status = manager.InstallFromLocalFileAsync(EngineKind.Sunshine, zipPath, progress, CancellationToken.None)
                .GetAwaiter().GetResult();

            Equal(EngineInstallState.ManagedInstalled, status.State);
            Equal(true, status.ExecutablePath is not null && File.Exists(status.ExecutablePath));
            Equal(sunshineExeName, Path.GetFileName(status.ExecutablePath));
            Equal("local", status.InstalledVersion);
            Equal(true, reported.Count > 0 && reported[^1].Percentage == 100);
            Equal(true, File.Exists(Path.Combine(manager.GetEngineDirectory(EngineKind.Sunshine), "engine-meta.json")));

            // Direct executable for EasyTier
            var exePath = Path.Combine(root, easyTierExeName);
            byte[] directPayload = OperatingSystem.IsLinux()
                ? [0x7F, (byte)'E', (byte)'L', (byte)'F', (byte)'-', (byte)'E', (byte)'T']
                : "MZ-EASYTIER"u8.ToArray();
            File.WriteAllBytes(exePath, directPayload);

            var etStatus = manager.InstallFromLocalFileAsync(EngineKind.EasyTier, exePath, null, CancellationToken.None)
                .GetAwaiter().GetResult();

            Equal(EngineInstallState.ManagedInstalled, etStatus.State);
            Equal(true, etStatus.ExecutablePath is not null && File.Exists(etStatus.ExecutablePath));
            Equal(easyTierExeName, Path.GetFileName(etStatus.ExecutablePath));

            // Zip missing expected executable must fail without corrupting state
            var badZip = Path.Combine(root, "no-exe.zip");
            CreateZip(badZip, ("docs/readme.txt", "hello"u8.ToArray()));
            Throws<InvalidDataException>(() =>
                manager.InstallFromLocalFileAsync(EngineKind.EasyTier, badZip, null, CancellationToken.None)
                    .GetAwaiter().GetResult());
            Equal(EngineInstallState.ManagedInstalled, manager.Inspect(EngineKind.EasyTier).State);

            // Atomic replacement updates existing managed Sunshine cleanly
            var upgradedZip = Path.Combine(root, "sunshine-v2.zip");
            CreateZip(upgradedZip, (sunshineExeName, "MZ-SUNSHINE-V2"u8.ToArray()));
            var upgraded = manager.InstallFromLocalFileAsync(EngineKind.Sunshine, upgradedZip, null, CancellationToken.None)
                .GetAwaiter().GetResult();
            Equal(EngineInstallState.ManagedInstalled, upgraded.State);
            Equal("MZ-SUNSHINE-V2", File.ReadAllText(upgraded.ExecutablePath!));
        }),

        ("EngineManager rejects Zip Slip path traversal archives", () =>
        {
            var root = Path.Combine(tempRoot, "engine-zipslip-" + Guid.NewGuid().ToString("N"));
            var enginesRoot = Path.Combine(root, "engines");
            var manager = new EngineManager(enginesRoot);

            var traversalZip = Path.Combine(root, "zipslip.zip");
            CreateZip(traversalZip,
                ("../../evil.txt", "pwned"u8.ToArray()),
                ("sunshine.exe", "MZ"u8.ToArray()));

            Throws<InvalidDataException>(() =>
                manager.InstallFromLocalFileAsync(EngineKind.Sunshine, traversalZip, null, CancellationToken.None)
                    .GetAwaiter().GetResult());

            Equal(false, File.Exists(Path.Combine(root, "evil.txt")));
            Equal(false, File.Exists(Path.Combine(enginesRoot, "evil.txt")));
            Equal(EngineInstallState.NotInstalled, manager.Inspect(EngineKind.Sunshine).State);

            var nestedTraversalZip = Path.Combine(root, "zipslip-nested.zip");
            CreateZip(nestedTraversalZip,
                (@"sub\..\..\..\evil2.txt", "pwned"u8.ToArray()),
                ("easytier-core.exe", "MZ"u8.ToArray()));

            Throws<InvalidDataException>(() =>
                manager.InstallFromLocalFileAsync(EngineKind.EasyTier, nestedTraversalZip, null, CancellationToken.None)
                    .GetAwaiter().GetResult());
            Equal(EngineInstallState.NotInstalled, manager.Inspect(EngineKind.EasyTier).State);
        }),

        ("EngineManager.Inspect tracks NotInstalled -> SystemInstalled -> ManagedInstalled -> Uninstall -> NotInstalled", () =>
        {
            var root = Path.Combine(tempRoot, "engine-states-" + Guid.NewGuid().ToString("N"));
            var manager = new EngineManager(Path.Combine(root, "engines"));
            var sunshineExeName = EngineCatalog.Get(EngineKind.Sunshine).ExecutableName;

            // 1. NotInstalled
            var s0 = manager.Inspect(EngineKind.Sunshine);
            Equal(EngineInstallState.NotInstalled, s0.State);
            Equal<string?>(null, s0.ExecutablePath);

            // 2. SystemInstalled when fallback path exists
            var systemExe = Path.Combine(root, "ProgramFiles", "Sunshine", sunshineExeName);
            Directory.CreateDirectory(Path.GetDirectoryName(systemExe)!);
            File.WriteAllBytes(systemExe, "MZ-SYS"u8.ToArray());

            var s1 = manager.Inspect(EngineKind.Sunshine, systemExe);
            Equal(EngineInstallState.SystemInstalled, s1.State);
            Equal(systemExe, s1.ExecutablePath);

            // 3. ManagedInstalled takes precedence over fallback system path
            var zipPath = Path.Combine(root, "sunshine-portable.zip");
            CreateZip(zipPath, ($"sunshine/{sunshineExeName}", "MZ-MGD"u8.ToArray()));
            manager.InstallFromLocalFileAsync(EngineKind.Sunshine, zipPath, null, CancellationToken.None)
                .GetAwaiter().GetResult();

            var s2 = manager.Inspect(EngineKind.Sunshine, systemExe);
            Equal(EngineInstallState.ManagedInstalled, s2.State);
            Equal(false, string.Equals(systemExe, s2.ExecutablePath, StringComparison.OrdinalIgnoreCase));
            Equal("local", s2.InstalledVersion);

            // 4. UninstallManaged returns to NotInstalled (and SystemInstalled when fallback is provided)
            manager.UninstallManaged(EngineKind.Sunshine);
            Equal(false, Directory.Exists(manager.GetEngineDirectory(EngineKind.Sunshine)));
            Equal(EngineInstallState.NotInstalled, manager.Inspect(EngineKind.Sunshine).State);
            Equal(EngineInstallState.SystemInstalled, manager.Inspect(EngineKind.Sunshine, systemExe).State);
        }),

        ("EngineManager manages EasyTier as a live Phase 2 engine", () =>
        {
            var root = Path.Combine(tempRoot, "engine-phase2-" + Guid.NewGuid().ToString("N"));
            var manager = new EngineManager(Path.Combine(root, "engines"));
            var easyTierExeName = EngineCatalog.Get(EngineKind.EasyTier).ExecutableName;

            var dummyExe = Path.Combine(root, easyTierExeName);
            Directory.CreateDirectory(root);
            byte[] dummyPayload = OperatingSystem.IsLinux()
                ? [0x7F, (byte)'E', (byte)'L', (byte)'F', 0x02, 0x01]
                : "MZ"u8.ToArray();
            File.WriteAllBytes(dummyExe, dummyPayload);

            var systemStatus = manager.Inspect(EngineKind.EasyTier, dummyExe);
            Equal(EngineInstallState.SystemInstalled, systemStatus.State);
            Equal(false, systemStatus.Descriptor.IsPhase2Placeholder);
            Equal(dummyExe, systemStatus.ExecutablePath);

            var managedStatus = manager.InstallFromLocalFileAsync(EngineKind.EasyTier, dummyExe, null, CancellationToken.None)
                .GetAwaiter().GetResult();
            Equal(EngineInstallState.ManagedInstalled, managedStatus.State);
            Equal(easyTierExeName, Path.GetFileName(managedStatus.ExecutablePath));
        }),

        ("EngineManager.InstallFromGitHubAsync uses User-Agent, mirror fallback, and writes engine-meta.json", () =>
        {
            var root = Path.Combine(tempRoot, "engine-gh-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);

            byte[] payloadBytes;
            string assetName;
            string directAssetUrl;
            if (OperatingSystem.IsLinux())
            {
                assetName = "sunshine.AppImage";
                directAssetUrl = "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine.AppImage";
                payloadBytes = [0x7F, (byte)'E', (byte)'L', (byte)'F', (byte)'-', (byte)'G', (byte)'H'];
            }
            else
            {
                assetName = "sunshine-windows-portable.zip";
                directAssetUrl = "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-windows-portable.zip";
                var payloadZipPath = Path.Combine(root, "payload.zip");
                CreateZip(payloadZipPath, ("Sunshine/sunshine.exe", "MZ-GH"u8.ToArray()));
                payloadBytes = File.ReadAllBytes(payloadZipPath);
            }

            const string mirrorPrefix = "https://mirror.example.test";
            var mirroredAssetUrl = mirrorPrefix + "/" + directAssetUrl;

            var requestedUrls = new List<string>();
            string? capturedUserAgent = null;

            using var handler = new StubHttpMessageHandler(request =>
            {
                var uri = request.RequestUri!.AbsoluteUri;
                requestedUrls.Add(uri);
                capturedUserAgent ??= request.Headers.UserAgent.ToString();

                if (uri == EngineCatalog.Get(EngineKind.Sunshine).ReleasesApiUrl)
                {
                    var releaseJson = JsonSerializer.Serialize(new
                    {
                        tag_name = "v0.23.1",
                        assets = new[]
                        {
                            new { name = "sunshine-windows-installer.exe", browser_download_url = "https://github.com/LizardByte/Sunshine/releases/download/v0.23.1/sunshine-windows-installer.exe" },
                            new { name = assetName, browser_download_url = directAssetUrl },
                        },
                    });
                    return new HttpResponseMessage(HttpStatusCode.OK)
                    {
                        Content = new StringContent(releaseJson, Encoding.UTF8, "application/json"),
                    };
                }

                if (uri == mirroredAssetUrl)
                    return new HttpResponseMessage(HttpStatusCode.BadGateway);

                if (uri == directAssetUrl)
                {
                    var content = new ByteArrayContent(payloadBytes);
                    content.Headers.ContentLength = payloadBytes.Length;
                    return new HttpResponseMessage(HttpStatusCode.OK) { Content = content };
                }

                return new HttpResponseMessage(HttpStatusCode.NotFound);
            });

            using var httpClient = new HttpClient(handler);
            var manager = new EngineManager(Path.Combine(root, "engines"), httpClient);
            var updates = new List<EngineInstallProgress>();

            var installed = manager.InstallFromGitHubAsync(
                EngineKind.Sunshine,
                mirrorPrefix,
                new SyncProgress<EngineInstallProgress>(updates.Add),
                CancellationToken.None).GetAwaiter().GetResult();

            Equal(EngineInstallState.ManagedInstalled, installed.State);
            Equal("v0.23.1", installed.InstalledVersion);
            Equal(true, capturedUserAgent is not null && capturedUserAgent.Contains("RemoteDesk", StringComparison.Ordinal));
            Equal(3, requestedUrls.Count);
            Equal(mirroredAssetUrl, requestedUrls[1]);
            Equal(directAssetUrl, requestedUrls[2]);
            Equal(true, updates.Any(u => u.Percentage is > 0 and <= 80));
            Equal(true, updates[^1].Percentage == 100);

            var metaPath = Path.Combine(manager.GetEngineDirectory(EngineKind.Sunshine), "engine-meta.json");
            using var metaDoc = JsonDocument.Parse(File.ReadAllText(metaPath));
            Equal("v0.23.1", metaDoc.RootElement.GetProperty("version").GetString());
            Equal(directAssetUrl, metaDoc.RootElement.GetProperty("sourceUrl").GetString());
            Equal(true, metaDoc.RootElement.TryGetProperty("installedAtUtc", out _));
        }),
    ];

    private static void CreateZip(string zipPath, params (string EntryName, byte[] Content)[] entries)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(zipPath)!);
        using var fs = new FileStream(zipPath, FileMode.Create, FileAccess.Write, FileShare.None);
        using var archive = new ZipArchive(fs, ZipArchiveMode.Create);
        foreach (var (entryName, content) in entries)
        {
            var entry = archive.CreateEntry(entryName);
            using var stream = entry.Open();
            stream.Write(content);
        }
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

    private sealed class SyncProgress<T>(Action<T> callback) : IProgress<T>
    {
        public void Report(T value) => callback(value);
    }

    private sealed class StubHttpMessageHandler(Func<HttpRequestMessage, HttpResponseMessage> responder) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(responder(request));
    }
}
