import XCTest
@testable import RemoteDeskCore

final class StreamCoreAndIpcTests: XCTestCase {
    func testStreamCoreBridgeSymbolListAndStructUnpacking() {
        XCTAssertEqual(StreamCoreBridge.requiredSymbols.count, 16)
        XCTAssertTrue(StreamCoreBridge.requiredSymbols.contains("rd_stream_query_supported_codecs"))
        XCTAssertTrue(StreamCoreBridge.requiredSymbols.contains("rd_stream_copy_latest_frame"))
        XCTAssertTrue(StreamCoreBridge.requiredSymbols.contains("rd_input_send_hotkey"))

        // Candidate path ordering respects REMOTEDESK_STREAMCORE_PATH, Frameworks, exe dir, native/out
        let paths = StreamCoreBridge.candidateLibraryPaths(
            environment: [StreamCoreBridge.envLibraryPathKey: "/custom/libRemoteDesk.StreamCore.dylib"],
            executableURL: URL(fileURLWithPath: "/Applications/RemoteDesk.app/Contents/MacOS/RemoteDeskApp"),
            currentDirectoryURL: URL(fileURLWithPath: "/tmp/work/src/RemoteDesk.macOS")
        )
        XCTAssertEqual(paths.first, "/custom/libRemoteDesk.StreamCore.dylib")
        XCTAssertTrue(paths.contains("/Applications/RemoteDesk.app/Contents/Frameworks/libRemoteDesk.StreamCore.dylib"))
        XCTAssertTrue(paths.contains("/Applications/RemoteDesk.app/Contents/MacOS/libRemoteDesk.StreamCore.dylib"))
        XCTAssertTrue(paths.contains("/tmp/work/native/out/macos-universal/libRemoteDesk.StreamCore.dylib"))

        // Verify C struct unpacking matches LP64 ABI offsets of stream_core_api.h
        let statsBuf = UnsafeMutableRawBufferPointer.allocate(byteCount: StreamCoreBridge.streamStatsSize, alignment: 8)
        defer { statsBuf.deallocate() }
        statsBuf.initializeMemory(as: UInt8.self, repeating: 0)
        statsBuf.storeBytes(of: 120.5, toByteOffset: 0, as: Double.self)
        statsBuf.storeBytes(of: 119.8, toByteOffset: 8, as: Double.self)
        statsBuf.storeBytes(of: 1.75, toByteOffset: 16, as: Double.self)
        statsBuf.storeBytes(of: UInt32(4), toByteOffset: 24, as: UInt32.self)
        statsBuf.storeBytes(of: UInt32(1), toByteOffset: 28, as: UInt32.self)
        statsBuf.storeBytes(of: UInt32(45000), toByteOffset: 32, as: UInt32.self)
        statsBuf.storeBytes(of: UInt32(2), toByteOffset: 36, as: UInt32.self)
        statsBuf.storeBytes(of: Int32(2560), toByteOffset: 40, as: Int32.self)
        statsBuf.storeBytes(of: Int32(1440), toByteOffset: 44, as: Int32.self)
        statsBuf.storeBytes(of: Int32(2), toByteOffset: 48, as: Int32.self)
        statsBuf.storeBytes(of: Int32(1), toByteOffset: 52, as: Int32.self)
        statsBuf.storeBytes(of: Int32(10), toByteOffset: 56, as: Int32.self)
        statsBuf.storeBytes(of: Int32(1), toByteOffset: 60, as: Int32.self)
        statsBuf.storeBytes(of: Int32(1), toByteOffset: 64, as: Int32.self)
        statsBuf.storeBytes(of: Int32(1), toByteOffset: 68, as: Int32.self)
        statsBuf.storeBytes(of: Int32(1), toByteOffset: 72, as: Int32.self)

        let metrics = StreamCoreBridge.unpackStreamMetrics(statsBuf.baseAddress!)
        XCTAssertEqual(metrics.receivedFps, 120.5)
        XCTAssertEqual(metrics.decodeTimeMs, 1.75)
        XCTAssertEqual(metrics.rttMs, 4)
        XCTAssertEqual(metrics.bitrateKbps, 45000)
        XCTAssertEqual(metrics.videoWidth, 2560)
        XCTAssertEqual(metrics.codecDisplayName, "HEVC")
        XCTAssertTrue(metrics.hwAccelerated)
        XCTAssertEqual(metrics.activeBitDepth, 10)
        XCTAssertTrue(metrics.activeChroma444)
        XCTAssertTrue(metrics.activeHdr)
        XCTAssertEqual(metrics.qualitySummaryTag, "10bit 4:4:4 Full · HDR · HW")

        let frameBuf = UnsafeMutableRawBufferPointer.allocate(byteCount: StreamCoreBridge.videoFrameInfoSize, alignment: 8)
        defer { frameBuf.deallocate() }
        frameBuf.initializeMemory(as: UInt8.self, repeating: 0)
        frameBuf.storeBytes(of: Int32(1920), toByteOffset: 0, as: Int32.self)
        frameBuf.storeBytes(of: Int32(1080), toByteOffset: 4, as: Int32.self)
        frameBuf.storeBytes(of: Int32(7680), toByteOffset: 8, as: Int32.self)
        frameBuf.storeBytes(of: UInt64(999), toByteOffset: 16, as: UInt64.self)

        let frame = StreamCoreBridge.unpackVideoFrameInfo(frameBuf.baseAddress!)
        XCTAssertEqual(frame, VideoFrameInfo(width: 1920, height: 1080, stride: 7680, frameIndex: 999))
    }

    func testStreamCoreBridgeLiveDylibLoadIfPresent() throws {
        let bridge = StreamCoreBridge()
        let candidate = StreamCoreBridge.candidateLibraryPaths().first { FileManager.default.fileExists(atPath: $0) }
        guard let dylibPath = candidate else {
            // Skip live dylib probe if StreamCore hasn't been built yet.
            return
        }
        try bridge.ensureLoaded(explicitPath: dylibPath)
        XCTAssertTrue(bridge.isLoaded)
        let mask = bridge.querySupportedCodecs()
        XCTAssertNotEqual(mask & StreamViewportMapper.codecMaskH264, 0, "StreamCore must support H.264")
        bridge.streamStop()
    }

    func testAgentIpcUnixSocketRoundTrip() async throws {
        // Keep path short for sockaddr_un (<= 103 bytes)
        let sockPath = "/tmp/rd-ipc-\(UUID().uuidString.prefix(8)).sock"
        defer { try? FileManager.default.removeItem(atPath: sockPath) }

        let statusObj = AgentRuntimeStatus(
            serviceRunning: true,
            isSystemService: false,
            easyTierRunning: true,
            easyTierVirtualIpv4: "10.126.126.8",
            easyTierPeers: [],
            easyTierDetail: "OK",
            sunshineRunning: true,
            sunshineManagedReady: true,
            agentPort: 47999,
            hostModeEnabled: true,
            securityPinRequired: false
        )

        let server = AgentIpcServer(socketPath: sockPath) { req in
            let enc = JSONEncoder()
            switch req.command {
            case AgentIpcCommand.getStatus.rawValue:
                let json = String(data: try! enc.encode(statusObj), encoding: .utf8)!
                return AgentIpcResponse(ok: true, payloadJson: json)
            case AgentIpcCommand.getSunshineCreds.rawValue:
                let creds = AgentSunshineCredsDto(username: "remotedesk", password: "secret")
                let json = String(data: try! enc.encode(creds), encoding: .utf8)!
                return AgentIpcResponse(ok: true, payloadJson: json)
            case AgentIpcCommand.submitLocalPin.rawValue:
                return AgentIpcResponse(ok: true, payloadJson: "配对完成")
            case AgentIpcCommand.setControllingState.rawValue, AgentIpcCommand.stopSelf.rawValue:
                return AgentIpcResponse(ok: true)
            default:
                return AgentIpcResponse(ok: false, error: "UNKNOWN_COMMAND")
            }
        }

        try server.start()
        defer { server.stop() }

        let client = AgentIpcClient()
        let status = await client.tryGetStatus(socketPathOverride: sockPath)
        XCTAssertEqual(status?.easyTierVirtualIpv4, "10.126.126.8")
        XCTAssertEqual(status?.sunshineRunning, true)

        let creds = await client.tryGetSunshineCredentials(socketPathOverride: sockPath)
        XCTAssertEqual(creds, AgentSunshineCredsDto(username: "remotedesk", password: "secret"))

        let (pinOk, pinMsg) = await client.submitLocalPin(pin: "1234", clientName: "Mac", socketPathOverride: sockPath)
        XCTAssertTrue(pinOk)
        XCTAssertEqual(pinMsg, "配对完成")

        let ctrlOk = await client.trySetControllingState(isControlling: true, socketPathOverride: sockPath)
        XCTAssertTrue(ctrlOk)

        let stopOk = await client.tryRequestServiceStop(socketPathOverride: sockPath)
        XCTAssertTrue(stopOk)
    }

    func testHostNetworkInfoFilters() {
        XCTAssertTrue(HostNetworkInfoProvider.isVirtualOrProxyInterface("utun3"))
        XCTAssertTrue(HostNetworkInfoProvider.isVirtualOrProxyInterface("awdl0"))
        XCTAssertTrue(HostNetworkInfoProvider.isVirtualOrProxyInterface("lo0"))
        XCTAssertFalse(HostNetworkInfoProvider.isVirtualOrProxyInterface("en0"))

        XCTAssertFalse(HostNetworkInfoProvider.isValidLanIpv4("127.0.0.1"))
        XCTAssertFalse(HostNetworkInfoProvider.isValidLanIpv4("169.254.1.2"))
        XCTAssertFalse(HostNetworkInfoProvider.isValidLanIpv4("198.18.0.5"))
        XCTAssertTrue(HostNetworkInfoProvider.isValidLanIpv4("192.168.1.20"))
        XCTAssertTrue(HostNetworkInfoProvider.isValidLanIpv4("10.0.1.5"))

        XCTAssertFalse(HostNetworkInfoProvider.isValidLanIpv6("fe80::1"))
        XCTAssertFalse(HostNetworkInfoProvider.isValidLanIpv6("::1"))
        XCTAssertTrue(HostNetworkInfoProvider.isValidLanIpv6("2001:da8:201::1"))
    }
}
