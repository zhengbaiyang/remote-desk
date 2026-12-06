import XCTest
import CoreGraphics
@testable import RemoteDeskCore

final class PoliciesAndKeyMapperTests: XCTestCase {
    func testStreamViewportMapperLetterboxAndCodecResolution() {
        let exact = StreamViewportMapper.computeLetterboxRect(hostWidth: 1920, hostHeight: 1080, streamWidth: 1920, streamHeight: 1080)
        XCTAssertEqual(exact, ViewportRect(offsetX: 0, offsetY: 0, drawWidth: 1920, drawHeight: 1080))

        // Ultrawide host displaying 16:9 stream -> pillarbox
        let wide = StreamViewportMapper.computeLetterboxRect(hostWidth: 2560, hostHeight: 1080, streamWidth: 1920, streamHeight: 1080)
        XCTAssertEqual(wide.drawWidth, 1920)
        XCTAssertEqual(wide.drawHeight, 1080)
        XCTAssertEqual(wide.offsetX, 320)
        XCTAssertEqual(wide.offsetY, 0)

        let center = StreamViewportMapper.mapClientToStream(clientX: 1280, clientY: 540, hostWidth: 2560, hostHeight: 1080, streamWidth: 1920, streamHeight: 1080)
        XCTAssertEqual(center.streamX, 960)
        XCTAssertEqual(center.streamY, 540)

        // Codec fallback resolution
        let h264Only = StreamViewportMapper.codecMaskH264
        let hevcMask = h264Only | StreamViewportMapper.codecMaskHevc | StreamViewportMapper.codecMaskHevc10Bit
        let av1Mask = hevcMask | StreamViewportMapper.codecMaskAv1

        let av1OnH264 = StreamViewportMapper.resolveEffectiveCodec(requested: .av1, supportedMask: h264Only)
        XCTAssertEqual(av1OnH264.effectiveCodec, .h264)
        XCTAssertTrue(av1OnH264.fellBackToH264)

        let av1OnHevc = StreamViewportMapper.resolveEffectiveCodec(requested: .av1, supportedMask: hevcMask)
        XCTAssertEqual(av1OnHevc.effectiveCodec, .h265)
        XCTAssertFalse(av1OnHevc.fellBackToH264)

        let av1OnAv1 = StreamViewportMapper.resolveEffectiveCodec(requested: .av1, supportedMask: av1Mask)
        XCTAssertEqual(av1OnAv1.effectiveCodec, .av1)
        XCTAssertEqual(av1OnAv1.nativeCodecId, StreamViewportMapper.nativePrefCodecAv1)

        XCTAssertTrue(StreamViewportMapper.formatCapabilitySummary(hevcMask).contains("HEVC"))
        XCTAssertTrue(StreamViewportMapper.formatCapabilitySummary(hevcMask).contains("10-bit"))

        let even = StreamViewportMapper.normalizeEvenResolution(width: 1921, height: 1081)
        XCTAssertEqual(even.width, 1920)
        XCTAssertEqual(even.height, 1080)
    }

    func testDisplayResolutionPlannerAndFileTransferPathHelper() throws {
        let current = DisplayModeInfo(width: 2560, height: 1440, refreshRate: 60)
        let supported = [
            DisplayModeInfo(width: 1920, height: 1080, refreshRate: 60),
            DisplayModeInfo(width: 1920, height: 1080, refreshRate: 120),
            DisplayModeInfo(width: 1920, height: 1080, refreshRate: 144),
            DisplayModeInfo(width: 2560, height: 1440, refreshRate: 60),
            DisplayModeInfo(width: 2560, height: 1440, refreshRate: 144),
        ]

        // Exact match picks smallest refresh rate >= target
        let picked1 = try DisplayResolutionPlanner.selectBestMode(targetWidth: 1920, targetHeight: 1080, targetRefreshRate: 100, currentMode: current, supportedModes: supported)
        XCTAssertEqual(picked1, DisplayModeInfo(width: 1920, height: 1080, refreshRate: 120))

        // Aspect ratio match for 4K -> 2560x1440 (not larger than target)
        let picked2 = try DisplayResolutionPlanner.selectBestMode(targetWidth: 3840, targetHeight: 2160, targetRefreshRate: 60, currentMode: current, supportedModes: supported)
        XCTAssertEqual(picked2, DisplayModeInfo(width: 2560, height: 1440, refreshRate: 60))

        // FileTransferPathHelper
        XCTAssertEqual(try FileTransferPathHelper.sanitizeFileName("report 2026.pdf"), "report 2026.pdf")
        XCTAssertEqual(try FileTransferPathHelper.sanitizeFileName("dir/sub/测试:文件?.txt"), "测试_文件_.txt")
        XCTAssertThrowsError(try FileTransferPathHelper.sanitizeFileName("../etc/passwd"))
        XCTAssertThrowsError(try FileTransferPathHelper.sanitizeFileName("CON.txt"))
        XCTAssertThrowsError(try FileTransferPathHelper.sanitizeFileName("NUL"))
        XCTAssertThrowsError(try FileTransferPathHelper.sanitizeFileName("bad\u{0000}name.bin"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rd-path-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let u1 = try FileTransferPathHelper.resolveUniqueTargetURL(in: dir, sanitizedFileName: "demo.txt")
        XCTAssertEqual(u1.lastPathComponent, "demo.txt")
        try Data("a".utf8).write(to: u1)
        let u2 = try FileTransferPathHelper.resolveUniqueTargetURL(in: dir, sanitizedFileName: "demo.txt")
        XCTAssertEqual(u2.lastPathComponent, "demo (1).txt")
    }

    func testSessionInputPolicyAndModifierState() {
        XCTAssertEqual(
            SessionInputPolicy.resolveShortcut(vkCode: Int(Character("G").asciiValue!), isKeyDown: true, ctrlDown: true, altDown: true, shiftDown: false, isPointerLocked: false),
            .toggleInputMode
        )
        XCTAssertEqual(
            SessionInputPolicy.resolveShortcut(vkCode: Int(Character("Q").asciiValue!), isKeyDown: true, ctrlDown: true, altDown: true, shiftDown: true, isPointerLocked: true),
            .disconnectSession
        )
        XCTAssertEqual(
            SessionInputPolicy.resolveShortcut(vkCode: SessionInputPolicy.vkF11, isKeyDown: true, ctrlDown: false, altDown: false, shiftDown: false, isPointerLocked: false),
            .toggleFullscreen
        )
        XCTAssertEqual(
            SessionInputPolicy.resolveShortcut(vkCode: SessionInputPolicy.vkLMenu, isKeyDown: true, ctrlDown: true, altDown: true, shiftDown: false, isPointerLocked: true),
            .releasePointerLock
        )
        XCTAssertTrue(SessionInputPolicy.shouldIgnoreKeyInOfficeMode(vkCode: SessionInputPolicy.vkLWin, isPointerLocked: false))
        XCTAssertFalse(SessionInputPolicy.shouldIgnoreKeyInOfficeMode(vkCode: SessionInputPolicy.vkLWin, isPointerLocked: true))

        var mods = SessionModifierState()
        mods.update(normalizedVk: SessionInputPolicy.vkLControl, isDown: true)
        mods.update(normalizedVk: SessionInputPolicy.vkLShift, isDown: true)
        XCTAssertEqual(UInt8(bitPattern: mods.toMoonlightModifiers(isExtended: true)), SessionInputPolicy.modMaskCtrl | SessionInputPolicy.modMaskShift | SessionInputPolicy.modMaskExtended)
        mods.reset()
        XCTAssertEqual(mods.toMoonlightModifiers(isExtended: false), 0)
    }

    func testRemoteControlLockPolicyAndLeaseTracker() {
        let tracker = PeerSessionLeaseTracker(leaseTtlSeconds: 45)
        let c1 = tracker.tryClaim(sessionId: "sess-1", controllerDeviceKey: "dev-a", controllerName: "Mac A", nowUtc: 1000)
        XCTAssertTrue(c1.ok)

        // Renew same session succeeds
        let renew = tracker.tryClaim(sessionId: "sess-1", controllerDeviceKey: "dev-a", controllerName: "Mac A", nowUtc: 1020)
        XCTAssertTrue(renew.ok)

        // Conflicting session rejected
        let conflict = tracker.tryClaim(sessionId: "sess-2", controllerDeviceKey: "dev-b", controllerName: "Mac B", nowUtc: 1030)
        XCTAssertFalse(conflict.ok)
        XCTAssertEqual(conflict.errorCode, "HOST_BEING_CONTROLLED")

        // After TTL expires, new claim succeeds
        let expired = tracker.tryClaim(sessionId: "sess-2", controllerDeviceKey: "dev-b", controllerName: "Mac B", nowUtc: 1100)
        XCTAssertTrue(expired.ok)

        // Release and mark controlling other
        XCTAssertTrue(tracker.release(sessionId: "sess-2"))
        XCTAssertFalse(tracker.release(sessionId: "sess-2"))
        tracker.setControllingOther(true, nowUtc: 1105)
        let blocked = tracker.tryClaim(sessionId: "sess-3", controllerDeviceKey: "dev-c", controllerName: "Mac C", nowUtc: 1110)
        XCTAssertFalse(blocked.ok)
        XCTAssertEqual(blocked.errorCode, "HOST_IS_CONTROLLING")

        // Controlling lease expires after TTL without heartbeat
        let afterTtl = tracker.tryClaim(sessionId: "sess-3", controllerDeviceKey: "dev-c", controllerName: "Mac C", nowUtc: 1160)
        XCTAssertTrue(afterTtl.ok)
        XCTAssertEqual(tracker.pruneExpiredIncoming(nowUtc: 1210), "sess-3")
        XCTAssertNil(tracker.pruneExpiredIncoming(nowUtc: 1215))

        // Dead ownerPid clears controlling lease immediately
        let pidTracker = PeerSessionLeaseTracker(leaseTtlSeconds: 45, isProcessAlive: { pid in pid == 4242 })
        pidTracker.setControllingOther(true, ownerPid: 4242, leaseTtlSeconds: 45, sessionId: "ctrl-live", nowUtc: 2000)
        XCTAssertTrue(pidTracker.getSnapshot(nowUtc: 2010).isControllingOther)
        pidTracker.setControllingOther(true, ownerPid: 9999, leaseTtlSeconds: 45, sessionId: "ctrl-dead", nowUtc: 2010)
        XCTAssertFalse(pidTracker.getSnapshot(nowUtc: 2011).isControllingOther)
        XCTAssertTrue(pidTracker.tryClaim(sessionId: "sess-4", controllerDeviceKey: "dev-d", controllerName: "Mac D", nowUtc: 2012).ok)
        XCTAssertTrue(pidTracker.forceResetAll())
        XCTAssertFalse(pidTracker.getSnapshot(nowUtc: 2012).isBeingControlled)

        XCTAssertEqual(RemoteControlLockPolicy.parseStatus("controlled"), .beingControlled)
        XCTAssertEqual(RemoteControlLockPolicy.parseStatus("controlling"), .controlling)
        XCTAssertFalse(RemoteControlLockPolicy.canInitiateConnection(targetStatus: .beingControlled, isControlledByLocal: false).allowed)
        XCTAssertTrue(RemoteControlLockPolicy.canInitiateConnection(targetStatus: .beingControlled, isControlledByLocal: true).allowed)
    }

    func testTargetHostResolverAndDeviceIdentityHelper() throws {
        let synced = SyncedDeviceInfo(
            id: "dev-1",
            deviceKey: "key-1",
            name: "Studio",
            hostname: "studio",
            virtualIpv4: "10.126.126.10",
            lanIpv4: "192.168.1.55",
            sunshineReady: true,
            sunshinePort: 47989,
            agentPort: 47999,
            securityPinRequired: false,
            lastSeenAtUtc: 1700000000,
            isOnline: true
        )

        // When virtual peer is visible in EasyTier, virtual IP is tried first
        let meshPeers = [
            EasyTierPeerInfo(hostname: "studio", virtualIpv4: "10.126.126.10", connectionType: EasyTierManager.connectionTypeP2P, latencyMs: 1.5, protocolName: "udp", isSelf: false),
        ]
        let c1 = TargetHostResolver.buildCandidates(synced: synced, easyTierPeers: meshPeers)
        XCTAssertEqual(c1.map(\.host), ["10.126.126.10", "192.168.1.55"])
        XCTAssertFalse(c1[0].isLanFallback)
        XCTAssertTrue(c1[1].isLanFallback)

        // When mesh peer not visible, LAN IP is probed first
        let c2 = TargetHostResolver.buildCandidates(synced: synced, easyTierPeers: [])
        XCTAssertEqual(c2.map(\.host), ["192.168.1.55", "10.126.126.10"])
        XCTAssertTrue(c2[0].isLanFallback)

        // Peer classification
        let clsSynced = DeviceIdentityHelper.classifyPeer(meshPeers[0], isSelf: false, syncedDevices: [synced], localDevices: [])
        XCTAssertEqual(clsSynced.state, .alreadySynced)

        let relayPeer = EasyTierPeerInfo(hostname: "aliyun-relay-server", virtualIpv4: "", connectionType: EasyTierManager.connectionTypeRelay, isSelf: false)
        XCTAssertEqual(DeviceIdentityHelper.classifyPeer(relayPeer, isSelf: false, syncedDevices: [], localDevices: []).state, .relayOnly)
    }

    func testMacKeyMapper() {
        XCTAssertEqual(MacKeyMapper.mapKeyCode(0x00), MappedWindowsKey(vkCode: 0x41, isExtended: false)) // A
        XCTAssertEqual(MacKeyMapper.mapKeyCode(0x24), MappedWindowsKey(vkCode: 0x0D, isExtended: false)) // Return
        XCTAssertEqual(MacKeyMapper.mapKeyCode(0x35), MappedWindowsKey(vkCode: 0x1B, isExtended: false)) // Escape
        XCTAssertEqual(MacKeyMapper.mapKeyCode(0x37), MappedWindowsKey(vkCode: 0x5B, isExtended: true))  // Left Cmd -> LWin
        XCTAssertEqual(MacKeyMapper.mapKeyCode(0x3A), MappedWindowsKey(vkCode: 0xA4, isExtended: false)) // Left Opt -> LAlt
        XCTAssertEqual(MacKeyMapper.mapKeyCode(0x7B), MappedWindowsKey(vkCode: 0x25, isExtended: true))  // Left Arrow
        XCTAssertEqual(MacKeyMapper.mapKeyCode(0x67), MappedWindowsKey(vkCode: 0x7A, isExtended: false)) // F11
        XCTAssertNil(MacKeyMapper.mapKeyCode(0xFFFF))

        let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]
        let modByte = UInt8(bitPattern: MacKeyMapper.moonlightModifiers(from: flags, isExtended: false))
        XCTAssertEqual(modByte, SessionInputPolicy.modMaskCtrl | SessionInputPolicy.modMaskAlt | SessionInputPolicy.modMaskShift)
    }
}
