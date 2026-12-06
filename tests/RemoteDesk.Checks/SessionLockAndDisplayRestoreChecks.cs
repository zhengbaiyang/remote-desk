using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;

namespace RemoteDesk;

internal static class SessionLockAndDisplayRestoreChecks
{
    private static readonly JsonSerializerOptions WebJson = new(JsonSerializerDefaults.Web);

    public static IReadOnlyList<(string Name, Action Run)> CreateTests(string tempRoot) =>
    [
        ("DisplayOverrideStateStore enforces save-if-absent, restart reload, idempotent clear, and corrupt-JSON recovery", () =>
        {
            var dir = Path.Combine(tempRoot, "display-store-" + Guid.NewGuid().ToString("N"));
            var path = DisplayOverrideStateStore.GetDefaultStatePath(dir);
            Equal(Path.Combine(dir, "display-override-state.json"), path);

            // Missing file returns null cleanly.
            Equal<DisplayOverrideSnapshot?>(null, DisplayOverrideStateStore.TryLoad(path));
            Equal(false, DisplayOverrideStateStore.Clear(path));

            // Invalid snapshots are rejected on save.
            Throws<ArgumentOutOfRangeException>(() =>
                DisplayOverrideStateStore.SaveIfAbsent(path, new DisplayOverrideSnapshot(0, 1080, 60)));
            Throws<ArgumentOutOfRangeException>(() =>
                DisplayOverrideStateStore.SaveIfAbsent(path, new DisplayOverrideSnapshot(1920, 1080, 0)));

            // First save writes atomically and leaves no temporary files behind.
            var first = new DisplayOverrideSnapshot(
                Width: 2560,
                Height: 1440,
                RefreshRate: 144,
                ExactRefreshRate: "143.98",
                OutputName: "DP-1",
                SessionId: "sess-first",
                SavedAtUtc: 1700000000);
            Equal(true, DisplayOverrideStateStore.SaveIfAbsent(path, first));
            Equal(0, Directory.GetFiles(dir, "*.tmp").Length);

            // Second-session override attempt must NOT clobber original snapshot.
            var second = new DisplayOverrideSnapshot(
                Width: 1920,
                Height: 1080,
                RefreshRate: 60,
                ExactRefreshRate: "60.00",
                OutputName: "DP-1",
                SessionId: "sess-second",
                SavedAtUtc: 1700000050);
            Equal(false, DisplayOverrideStateStore.SaveIfAbsent(path, second));

            // Simulated restart reload recovers original snapshot intact.
            var loaded = DisplayOverrideStateStore.TryLoad(path);
            Equal(first, loaded);
            Equal(new DisplayModeInfo(2560, 1440, 144), loaded!.ToDisplayModeInfo());

            // Clear deletes idempotently.
            Equal(true, DisplayOverrideStateStore.Clear(path));
            Equal(false, DisplayOverrideStateStore.Clear(path));
            Equal<DisplayOverrideSnapshot?>(null, DisplayOverrideStateStore.TryLoad(path));

            // Corrupt JSON or invalid values are ignored gracefully, and SaveIfAbsent heals them.
            File.WriteAllText(path, "{ broken json");
            Equal<DisplayOverrideSnapshot?>(null, DisplayOverrideStateStore.TryLoad(path));
            Equal(true, DisplayOverrideStateStore.SaveIfAbsent(path, new DisplayOverrideSnapshot(3840, 2160, 60)));
            var healed = DisplayOverrideStateStore.TryLoad(path);
            Equal(3840, healed?.Width);
            Equal(2160, healed?.Height);
            Equal(60, healed?.RefreshRate);
            Equal(true, (healed?.SavedAtUtc ?? 0) > 0);

            File.WriteAllText(path, """{"width":0,"height":1080,"refreshRate":60}""");
            Equal<DisplayOverrideSnapshot?>(null, DisplayOverrideStateStore.TryLoad(path));
        }),

        ("WindowsDisplayRestorePolicy masks unsafe DEVMODEW flags and follows 3-step restore fallback sequence", () =>
        {
            Equal(0x00580000u, WindowsDisplayRestorePolicy.ResolutionAndRefreshMask);
            Equal(0x00180000u, WindowsDisplayRestorePolicy.ResolutionOnlyMask);
            Equal(0x00580000u, WindowsDisplayRestorePolicy.BuildSafeRestoreDmFields(includeRefreshRate: true));
            Equal(0x00180000u, WindowsDisplayRestorePolicy.BuildSafeRestoreDmFields(includeRefreshRate: false));

            // Raw Win32 dmFields from EnumDisplaySettingsExW often includes DM_POSITION (0x20),
            // DM_DISPLAYORIENTATION (0x80), and DM_DISPLAYFIXEDOUTPUT (0x20000000) which must be stripped.
            const uint rawWin32Flags = 0x207C00A0u;
            var maskedWithHz = WindowsDisplayRestorePolicy.MaskDevModeFields(rawWin32Flags, includeRefreshRate: true);
            Equal(0x00580000u, maskedWithHz);
            Equal(0u, maskedWithHz & 0x20u);
            Equal(0u, maskedWithHz & 0x80u);
            Equal(0u, maskedWithHz & 0x20000000u);

            var snapshot = new DisplayOverrideSnapshot(2560, 1440, 165);
            var steps = WindowsDisplayRestorePolicy.BuildRestoreSequence(snapshot);
            Equal(3, steps.Count);
            Equal(WindowsDisplayRestoreStepKind.ExactModeWithRefresh, steps[0].Kind);
            Equal(0x00580000u, steps[0].DmFieldsMask);
            Equal(2560, steps[0].Width);
            Equal(1440, steps[0].Height);
            Equal(165, steps[0].RefreshRate);
            Equal(false, steps[0].UseNullDevMode);

            Equal(WindowsDisplayRestoreStepKind.ResolutionOnly, steps[1].Kind);
            Equal(0x00180000u, steps[1].DmFieldsMask);
            Equal(2560, steps[1].Width);
            Equal(1440, steps[1].Height);
            Equal(0, steps[1].RefreshRate);
            Equal(false, steps[1].UseNullDevMode);

            Equal(WindowsDisplayRestoreStepKind.RegistryReset, steps[2].Kind);
            Equal(0u, steps[2].DmFieldsMask);
            Equal(true, steps[2].UseNullDevMode);

            // Null snapshot falls directly back to RegistryReset.
            var nullSteps = WindowsDisplayRestorePolicy.BuildRestoreSequence((DisplayOverrideSnapshot?)null);
            Equal(1, nullSteps.Count);
            Equal(WindowsDisplayRestoreStepKind.RegistryReset, nullSteps[0].Kind);
            Equal(true, nullSteps[0].UseNullDevMode);

            // Fallback execution: step 1 fails (-5), step 2 fails (-2), step 3 succeeds (0).
            var seen = new List<WindowsDisplayRestoreStepKind>();
            var exec = WindowsDisplayRestorePolicy.ExecuteRestoreSequence(snapshot, attempt =>
            {
                seen.Add(attempt.Kind);
                return attempt.Kind switch
                {
                    WindowsDisplayRestoreStepKind.ExactModeWithRefresh => -5,
                    WindowsDisplayRestoreStepKind.ResolutionOnly => -2,
                    WindowsDisplayRestoreStepKind.RegistryReset => 0,
                    _ => -1,
                };
            });
            Equal(true, exec.Succeeded);
            Equal(0, exec.LastResultCode);
            Equal(WindowsDisplayRestoreStepKind.RegistryReset, exec.SucceededAttempt?.Kind);
            Equal("ExactModeWithRefresh,ResolutionOnly,RegistryReset", string.Join(',', seen));

            // Succeeds on step 1 without calling fallbacks.
            var seenFast = new List<WindowsDisplayRestoreStepKind>();
            var fast = WindowsDisplayRestorePolicy.ExecuteRestoreSequence(snapshot, attempt =>
            {
                seenFast.Add(attempt.Kind);
                return 0;
            });
            Equal(true, fast.Succeeded);
            Equal(1, seenFast.Count);
            Equal(WindowsDisplayRestoreStepKind.ExactModeWithRefresh, fast.SucceededAttempt?.Kind);
        }),

        ("PeerSessionLeaseTracker self-heals controlling leases via TTL/PID liveness and reports expired incoming once", () =>
        {
            var alivePids = new HashSet<int> { 4242 };
            var tracker = new PeerSessionLeaseTracker(
                leaseTtlSeconds: 30,
                isProcessAlive: pid => alivePids.Contains(pid));

            // Controlling lease active within TTL while owner PID is alive.
            tracker.SetControllingOther(true, ownerPid: 4242, leaseTtlSeconds: 20, sessionId: "out-1", nowUtc: 1000);
            var snapActive = tracker.GetSnapshot(nowUtc: 1015);
            Equal(true, snapActive.IsControllingOther);
            Equal(4242, snapActive.ControllingOwnerPid);
            Equal("out-1", snapActive.ControllingSessionId);
            Equal("HOST_IS_CONTROLLING", tracker.TryClaim("in-1", "dev-b", "PC-B", nowUtc: 1015).ErrorCode);

            // Renewal extends TTL beyond initial 1020 deadline.
            tracker.SetControllingOther(true, ownerPid: 4242, leaseTtlSeconds: 20, sessionId: "out-1", nowUtc: 1018);
            Equal(true, tracker.GetSnapshot(nowUtc: 1035).IsControllingOther);

            // Expires after TTL without heartbeat (1039 - 1018 = 21 > 20).
            Equal(false, tracker.GetSnapshot(nowUtc: 1039).IsControllingOther);
            Equal(true, tracker.TryClaim("in-1", "dev-b", "PC-B", nowUtc: 1039).Ok);
            Equal(true, tracker.Release("in-1", controllerDeviceId: "dev-b", nowUtc: 1040));
            Equal(false, tracker.Release("in-1", controllerDeviceId: "dev-b", nowUtc: 1040));

            // TTL clamping: < 10 clamped to 10; > 300 clamped to 300.
            tracker.SetControllingOther(true, ownerPid: 4242, leaseTtlSeconds: 2, nowUtc: 2000);
            Equal(true, tracker.GetSnapshot(nowUtc: 2009).IsControllingOther);
            Equal(false, tracker.GetSnapshot(nowUtc: 2011).IsControllingOther);

            tracker.SetControllingOther(true, ownerPid: 4242, leaseTtlSeconds: 9999, nowUtc: 3000);
            Equal(true, tracker.GetSnapshot(nowUtc: 3300).IsControllingOther);
            Equal(false, tracker.GetSnapshot(nowUtc: 3301).IsControllingOther);

            // Dead OwnerPid expires controlling lease IMMEDIATELY even within TTL.
            tracker.SetControllingOther(true, ownerPid: 4242, leaseTtlSeconds: 60, sessionId: "out-2", nowUtc: 4000);
            Equal(true, tracker.GetSnapshot(nowUtc: 4001).IsControllingOther);
            alivePids.Remove(4242);
            Equal(false, tracker.GetSnapshot(nowUtc: 4002).IsControllingOther);
            Equal(true, tracker.TryClaim("in-2", "dev-c", "PC-C", nowUtc: 4002).Ok);

            // Wrong session/controller cannot release active incoming session.
            Equal(false, tracker.Release("in-wrong"));
            Equal(false, tracker.Release("in-2", controllerDeviceId: "dev-wrong"));

            // PruneExpiredIncoming returns expired session ID exactly once even if GetSnapshot pruned first.
            Equal<string?>(null, tracker.PruneExpiredIncoming(nowUtc: 4030));
            Equal(false, tracker.GetSnapshot(nowUtc: 4040).IsBeingControlled);
            Equal("in-2", tracker.PruneExpiredIncoming(nowUtc: 4041));
            Equal<string?>(null, tracker.PruneExpiredIncoming(nowUtc: 4042));

            // SetControllingOther(false) clears immediately.
            alivePids.Add(4242);
            tracker.SetControllingOther(true, ownerPid: 4242, leaseTtlSeconds: 60, nowUtc: 5000);
            Equal(true, tracker.GetSnapshot(nowUtc: 5001).IsControllingOther);
            tracker.SetControllingOther(false);
            Equal(false, tracker.GetSnapshot(nowUtc: 5002).IsControllingOther);

            // ForceResetAll clears both incoming and controlling locks.
            Equal(true, tracker.TryClaim("in-3", "dev-d", "PC-D", nowUtc: 6000).Ok);
            Equal(true, tracker.ForceResetAll());
            Equal(false, tracker.ForceResetAll());
            var afterReset = tracker.GetSnapshot(nowUtc: 6001);
            Equal(false, afterReset.IsBeingControlled);
            Equal(false, afterReset.IsControllingOther);

            tracker.SetControllingOther(true, ownerPid: 4242, nowUtc: 6010);
            Equal(false, tracker.ForceResetAll());
            Equal(false, tracker.GetSnapshot(nowUtc: 6011).IsControllingOther);
        }),

        ("PeerSessionLeaseTracker process liveness treats access-denied exceptions as alive and handles invalid/dead PIDs safely", () =>
        {
            // DefaultIsProcessAlive handles invalid PIDs and live current PID safely.
            Equal(false, PeerSessionLeaseTracker.DefaultIsProcessAlive(0));
            Equal(false, PeerSessionLeaseTracker.DefaultIsProcessAlive(-42));
            Equal(true, PeerSessionLeaseTracker.DefaultIsProcessAlive(Environment.ProcessId));

            // Access-denied exceptions (e.g. hardened Linux /proc hidepid / AppArmor or cross-session Windows ACL)
            // must be treated as alive and never escape.
            Equal(true, PeerSessionLeaseTracker.EvaluateProcessLiveness(1234, _ => throw new Win32Exception(5, "Access is denied")));
            Equal(true, PeerSessionLeaseTracker.EvaluateProcessLiveness(1234, _ => throw new UnauthorizedAccessException("Access denied")));

            // Missing/exited process exceptions must be treated as dead.
            Equal(false, PeerSessionLeaseTracker.EvaluateProcessLiveness(1234, _ => throw new ArgumentException("Process not running")));
            Equal(false, PeerSessionLeaseTracker.EvaluateProcessLiveness(1234, _ => throw new InvalidOperationException("No process associated")));

            // Non-positive PIDs short-circuit without invoking probe.
            var probeCalled = false;
            Equal(false, PeerSessionLeaseTracker.EvaluateProcessLiveness(0, _ =>
            {
                probeCalled = true;
                return true;
            }));
            Equal(false, probeCalled);

            // End-to-end tracker integration: access-denied liveness probe keeps active lease intact without throwing.
            var accessDeniedTracker = new PeerSessionLeaseTracker(
                leaseTtlSeconds: 30,
                isProcessAlive: pid => PeerSessionLeaseTracker.EvaluateProcessLiveness(
                    pid,
                    _ => throw new UnauthorizedAccessException("hidepid")));
            accessDeniedTracker.SetControllingOther(true, ownerPid: 7777, leaseTtlSeconds: 30, sessionId: "out-acl", nowUtc: 1000);
            Equal(true, accessDeniedTracker.GetSnapshot(nowUtc: 1010).IsControllingOther);
            Equal("HOST_IS_CONTROLLING", accessDeniedTracker.TryClaim("in-acl", "dev-x", "PC-X", nowUtc: 1010).ErrorCode);
            Equal(false, accessDeniedTracker.GetSnapshot(nowUtc: 1031).IsControllingOther);
        }),

        ("AgentPeerServer /agent/v1/session/release triggers idempotent host teardown and tolerates handler failures", () =>
        {
            const string authKey = "release-cleanup-auth-key-0123456789abcdef";
            var state = new AgentPeerServerState("dev-host", "HOST-CLEANUP", true, 47989, authKey, false, null, null);

            // Case 1: Default fallback teardown (no OnSessionEndedAsync) -> SetPrivacyScreenAsync(false) + RestoreDisplayModeAsync.
            var privacyCalls = new List<bool>();
            var restoreCalls = 0;
            var failPrivacy = false;
            var tracker1 = new PeerSessionLeaseTracker();
            var handlers1 = new AgentPeerFeatureHandlers(
                RestoreDisplayModeAsync: _ =>
                {
                    restoreCalls++;
                    return Task.FromResult(new AgentDisplayApplyResultDto(true, true, Message: "restored"));
                },
                SetPrivacyScreenAsync: (enabled, _) =>
                {
                    privacyCalls.Add(enabled);
                    if (failPrivacy)
                        throw new InvalidOperationException("simulated privacy failure");
                    return Task.FromResult(new AgentPrivacyResultDto(true, enabled));
                });

            using (var server1 = new AgentPeerServer(() => state, (_, _, _) => Task.FromResult((true, "ok")), handlers1, tracker1))
            using (var bridge1 = new PeerServerBridgeHandler(server1))
            using (var client1 = new AgentPeerClient(bridge1))
            {
                Equal(true, client1.ClaimSessionAsync("10.126.126.9", 47999, authKey, "sess-rel-1", "dev-c1", "CTRL-1").GetAwaiter().GetResult().Ok);

                // Wrong session ID does not release or trigger cleanup.
                client1.ReleaseSessionAsync("10.126.126.9", 47999, authKey, "sess-other").GetAwaiter().GetResult();
                Equal(0, privacyCalls.Count);
                Equal(0, restoreCalls);
                Equal(true, tracker1.GetSnapshot().IsBeingControlled);

                // Matching release triggers privacy off + display restore once.
                client1.ReleaseSessionAsync("10.126.126.9", 47999, authKey, "sess-rel-1").GetAwaiter().GetResult();
                Equal(1, privacyCalls.Count);
                Equal(false, privacyCalls[0]);
                Equal(1, restoreCalls);

                // Duplicate release is strictly idempotent.
                client1.ReleaseSessionAsync("10.126.126.9", 47999, authKey, "sess-rel-1").GetAwaiter().GetResult();
                Equal(1, privacyCalls.Count);
                Equal(1, restoreCalls);

                // Privacy failure does not block display restore or HTTP 200 OK.
                failPrivacy = true;
                Equal(true, client1.ClaimSessionAsync("10.126.126.9", 47999, authKey, "sess-rel-2", "dev-c1", "CTRL-1").GetAwaiter().GetResult().Ok);
                client1.ReleaseSessionAsync("10.126.126.9", 47999, authKey, "sess-rel-2").GetAwaiter().GetResult();
                Equal(2, privacyCalls.Count);
                Equal(2, restoreCalls);
                Equal(false, tracker1.GetSnapshot().IsBeingControlled);
            }

            // Case 2: Unified OnSessionEndedAsync is invoked once and does NOT double-run privacy/restore handlers.
            var endedSessions = new List<string>();
            var directPrivacyCalls = 0;
            var directRestoreCalls = 0;
            var throwOnEnded = false;
            var tracker2 = new PeerSessionLeaseTracker();
            var handlers2 = new AgentPeerFeatureHandlers(
                RestoreDisplayModeAsync: _ =>
                {
                    directRestoreCalls++;
                    return Task.FromResult(new AgentDisplayApplyResultDto(true, true));
                },
                SetPrivacyScreenAsync: (enabled, _) =>
                {
                    directPrivacyCalls++;
                    return Task.FromResult(new AgentPrivacyResultDto(true, enabled));
                },
                OnSessionEndedAsync: (sessionId, _) =>
                {
                    endedSessions.Add(sessionId);
                    if (throwOnEnded)
                        throw new InvalidOperationException("simulated teardown failure");
                    return Task.CompletedTask;
                });

            using (var server2 = new AgentPeerServer(() => state, (_, _, _) => Task.FromResult((true, "ok")), handlers2, tracker2))
            using (var bridge2 = new PeerServerBridgeHandler(server2))
            using (var client2 = new AgentPeerClient(bridge2))
            {
                Equal(true, client2.ClaimSessionAsync("10.126.126.9", 47999, authKey, "sess-unified-1", "dev-c2", "CTRL-2").GetAwaiter().GetResult().Ok);
                client2.ReleaseSessionAsync("10.126.126.9", 47999, authKey, "sess-unified-1").GetAwaiter().GetResult();
                client2.ReleaseSessionAsync("10.126.126.9", 47999, authKey, "sess-unified-1").GetAwaiter().GetResult();

                Equal(1, endedSessions.Count);
                Equal("sess-unified-1", endedSessions[0]);
                Equal(0, directPrivacyCalls);
                Equal(0, directRestoreCalls);

                // Exception in OnSessionEndedAsync is swallowed cleanly and session remains released.
                throwOnEnded = true;
                Equal(true, client2.ClaimSessionAsync("10.126.126.9", 47999, authKey, "sess-unified-2", "dev-c2", "CTRL-2").GetAwaiter().GetResult().Ok);
                client2.ReleaseSessionAsync("10.126.126.9", 47999, authKey, "sess-unified-2").GetAwaiter().GetResult();
                Equal(2, endedSessions.Count);
                Equal("sess-unified-2", endedSessions[1]);
                Equal(false, tracker2.GetSnapshot().IsBeingControlled);
            }
        }),

        ("AgentSetControllingStatePayload preserves legacy JSON compatibility and IPC clients emit extended lease/reset commands", () =>
        {
            // Legacy JSON with only isControlling deserializes cleanly.
            var legacy = JsonSerializer.Deserialize<AgentSetControllingStatePayload>("""{"isControlling":true}""", WebJson);
            Equal(true, legacy is not null);
            Equal(true, legacy!.IsControlling);
            Equal<int?>(null, legacy.OwnerPid);
            Equal<long?>(null, legacy.LeaseTtlSeconds);
            Equal<string?>(null, legacy.SessionId);

            // Extended payload round-trips all fields.
            var extended = new AgentSetControllingStatePayload(true, 12345, 45, "sess-ipc-1");
            var extendedJson = JsonSerializer.Serialize(extended, WebJson);
            var parsed = JsonSerializer.Deserialize<AgentSetControllingStatePayload>(extendedJson, WebJson);
            Equal(extended, parsed);

            // Factory defaults OwnerPid to Environment.ProcessId when IsControlling == true.
            var autoTrue = AgentSetControllingStatePayload.Create(true);
            Equal(Environment.ProcessId, autoTrue.OwnerPid);
            var autoFalse = AgentSetControllingStatePayload.Create(false);
            Equal<int?>(null, autoFalse.OwnerPid);

            // Live UDS round-trip for LinuxAgentIpcClient.TrySetControllingStateAsync & TryResetSessionLocksAsync.
            var sockPath = Path.Combine(Path.GetTempPath(), $"rd-lock-ipc-{Guid.NewGuid():N}.sock");
            var received = new List<AgentIpcRequest>();
            try
            {
                using var listener = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
                listener.Bind(new UnixDomainSocketEndPoint(sockPath));
                listener.Listen(4);

                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(5));
                var serverTask = Task.Run(async () =>
                {
                    for (var i = 0; i < 2; i++)
                    {
                        using var conn = await listener.AcceptAsync(cts.Token).ConfigureAwait(false);
                        await using var ns = new NetworkStream(conn, ownsSocket: false);
                        using var reader = new StreamReader(ns, Encoding.UTF8, false, leaveOpen: true);
                        using var writer = new StreamWriter(ns, new UTF8Encoding(false), leaveOpen: true) { AutoFlush = true };

                        var line = await reader.ReadLineAsync(cts.Token).ConfigureAwait(false);
                        var req = JsonSerializer.Deserialize<AgentIpcRequest>(line!, WebJson)!;
                        received.Add(req);
                        await writer.WriteLineAsync(JsonSerializer.Serialize(new AgentIpcResponse(true), WebJson)).ConfigureAwait(false);
                    }
                }, cts.Token);

                Equal(true, LinuxAgentIpcClient.TrySetControllingStateAsync(
                    isControlling: true,
                    leaseTtlSeconds: 60,
                    sessionId: "sess-uds",
                    cancellationToken: cts.Token,
                    socketPathOverride: sockPath).GetAwaiter().GetResult());

                Equal(true, LinuxAgentIpcClient.TryResetSessionLocksAsync(
                    cancellationToken: cts.Token,
                    socketPathOverride: sockPath).GetAwaiter().GetResult());

                serverTask.GetAwaiter().GetResult();

                Equal(2, received.Count);
                Equal(AgentIpcConstants.CommandSetControllingState, received[0].Command);
                var sentPayload = JsonSerializer.Deserialize<AgentSetControllingStatePayload>(received[0].PayloadJson!, WebJson);
                Equal(true, sentPayload?.IsControlling);
                Equal(Environment.ProcessId, sentPayload?.OwnerPid);
                Equal(60L, sentPayload?.LeaseTtlSeconds);
                Equal("sess-uds", sentPayload?.SessionId);

                Equal(AgentIpcConstants.CommandResetSessionLocks, received[1].Command);
            }
            finally
            {
                if (File.Exists(sockPath))
                    File.Delete(sockPath);
            }
        }),
    ];

    private sealed class PeerServerBridgeHandler(AgentPeerServer server) : HttpMessageHandler
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var bodyBytes = request.Content is null
                ? []
                : await request.Content.ReadAsByteArrayAsync(cancellationToken).ConfigureAwait(false);

            var sb = new StringBuilder();
            sb.Append(request.Method.Method).Append(' ').Append(request.RequestUri!.PathAndQuery).Append(" HTTP/1.1\r\n");
            sb.Append("Host: ").Append(request.RequestUri.Authority).Append("\r\n");
            foreach (var header in request.Headers)
                sb.Append(header.Key).Append(": ").Append(string.Join(", ", header.Value)).Append("\r\n");
            if (request.Content is not null)
            {
                foreach (var header in request.Content.Headers)
                    sb.Append(header.Key).Append(": ").Append(string.Join(", ", header.Value)).Append("\r\n");
                sb.Append("Content-Length: ").Append(bodyBytes.Length.ToString(CultureInfo.InvariantCulture)).Append("\r\n");
            }
            sb.Append("\r\n");

            var reqHeaderBytes = Encoding.ASCII.GetBytes(sb.ToString());
            using var reqStream = new MemoryStream(reqHeaderBytes.Length + bodyBytes.Length);
            reqStream.Write(reqHeaderBytes, 0, reqHeaderBytes.Length);
            reqStream.Write(bodyBytes, 0, bodyBytes.Length);
            reqStream.Position = 0;

            using var respStream = new MemoryStream();
            using var split = new SplitStream(reqStream, respStream);
            await server.HandleConnectionStreamAsync(split, cancellationToken).ConfigureAwait(false);

            var rawResp = respStream.ToArray();
            var sep = FindHeaderBodySeparator(rawResp);
            var headText = Encoding.ASCII.GetString(rawResp, 0, sep);
            var headLines = headText.Split("\r\n", StringSplitOptions.None);
            var statusCode = (HttpStatusCode)int.Parse(headLines[0].Split(' ')[1], CultureInfo.InvariantCulture);

            var bodyOffset = sep + 4;
            var respBody = new byte[rawResp.Length - bodyOffset];
            Buffer.BlockCopy(rawResp, bodyOffset, respBody, 0, respBody.Length);

            return new HttpResponseMessage(statusCode)
            {
                Content = new ByteArrayContent(respBody),
            };
        }

        private static int FindHeaderBodySeparator(byte[] data)
        {
            for (var i = 0; i <= data.Length - 4; i++)
            {
                if (data[i] == '\r' && data[i + 1] == '\n' && data[i + 2] == '\r' && data[i + 3] == '\n')
                    return i;
            }
            throw new InvalidDataException("Missing HTTP header separator.");
        }
    }

    private sealed class SplitStream(Stream input, Stream output) : Stream
    {
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() => output.Flush();
        public override Task FlushAsync(CancellationToken cancellationToken) => output.FlushAsync(cancellationToken);
        public override int Read(byte[] buffer, int offset, int count) => input.Read(buffer, offset, count);
        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
            input.ReadAsync(buffer, offset, count, cancellationToken);
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) =>
            input.ReadAsync(buffer, cancellationToken);
        public override void Write(byte[] buffer, int offset, int count) => output.Write(buffer, offset, count);
        public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) =>
            output.WriteAsync(buffer, offset, count, cancellationToken);
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) =>
            output.WriteAsync(buffer, cancellationToken);
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
    }

    private static void Equal<T>(T expected, T actual)
    {
        if (!EqualityComparer<T>.Default.Equals(expected, actual))
            throw new InvalidOperationException($"Expected '{expected}', got '{actual}'.");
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
