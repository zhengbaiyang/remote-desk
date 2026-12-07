import XCTest
@testable import RemoteDeskCore

final class RtspUrlRewriterTests: XCTestCase {
    func testRewriteIpv4HostPreservingPortPathAndQuery() {
        let input = "rtsp://10.126.126.10:48010"
        XCTAssertEqual(RtspUrlRewriter.rewriteHost(input, to: "127.0.0.1"), "rtsp://127.0.0.1:48010")

        let withPathAndQuery = "rtsp://192.168.1.50:48010/stream/main?session=abc-123&codec=hevc#live"
        XCTAssertEqual(
            RtspUrlRewriter.rewriteHost(withPathAndQuery, to: "127.0.0.1"),
            "rtsp://127.0.0.1:48010/stream/main?session=abc-123&codec=hevc#live"
        )

        let withUserInfo = "rtsp://moonlight:token@10.126.126.9:48010/live?v=1"
        XCTAssertEqual(
            RtspUrlRewriter.rewriteHost(withUserInfo, to: "127.0.0.1"),
            "rtsp://moonlight:token@127.0.0.1:48010/live?v=1"
        )
    }

    func testRewriteIpv6AndHostnameAndLaunchResult() {
        let ipv6Url = "rtsp://[2001:da8:201::10]:48010/session?id=9"
        XCTAssertEqual(
            RtspUrlRewriter.rewriteHost(ipv6Url, to: "127.0.0.1"),
            "rtsp://127.0.0.1:48010/session?id=9"
        )

        let hostnameUrl = "rtsp://gaming-pc.local:48010/app?x=1"
        XCTAssertEqual(
            RtspUrlRewriter.rewriteHost(hostnameUrl, to: "127.0.0.1"),
            "rtsp://127.0.0.1:48010/app?x=1"
        )

        let toIpv6 = RtspUrlRewriter.rewriteHost("rtsp://10.126.126.2:48010/stream?a=1", to: "::1")
        XCTAssertEqual(toIpv6, "rtsp://[::1]:48010/stream?a=1")

        let launch = GameStreamLaunchResult(
            sessionUrl: "rtsp://10.126.126.10:48010/stream?s=42",
            remoteInputAesKey: Data([1, 2, 3, 4]),
            remoteInputAesIv: Data([5, 6, 7, 8])
        )
        let rewritten = RtspUrlRewriter.rewriteLaunchResult(launch, to: "127.0.0.1")
        XCTAssertEqual(rewritten.sessionUrl, "rtsp://127.0.0.1:48010/stream?s=42")
        XCTAssertEqual(rewritten.remoteInputAesKey, launch.remoteInputAesKey)
        XCTAssertEqual(rewritten.remoteInputAesIv, launch.remoteInputAesIv)
    }

    func testEmptyOrMalformedInputsPassThroughSafely() {
        XCTAssertEqual(RtspUrlRewriter.rewriteHost("", to: "127.0.0.1"), "")
        XCTAssertEqual(RtspUrlRewriter.rewriteHost("   ", to: "127.0.0.1"), "")
        XCTAssertEqual(RtspUrlRewriter.rewriteHost("not-a-valid-url", to: "127.0.0.1"), "not-a-valid-url")
        XCTAssertEqual(RtspUrlRewriter.rewriteHost("rtsp://10.0.0.1:48010", to: "  "), "rtsp://10.0.0.1:48010")
    }

    func testExtractPortAndRtspEncScheme() {
        XCTAssertEqual(RtspUrlRewriter.extractPort("rtsp://10.126.126.4:48010"), 48010)
        XCTAssertEqual(RtspUrlRewriter.extractPort("rtspenc://10.126.126.4:48025/stream?a=1"), 48025)
        XCTAssertEqual(RtspUrlRewriter.extractPort("rtsp://[fd00::4]:49010/session"), 49010)
        XCTAssertNil(RtspUrlRewriter.extractPort("rtsp://10.126.126.4/stream"))
        XCTAssertNil(RtspUrlRewriter.extractPort(""))

        XCTAssertEqual(
            RtspUrlRewriter.rewriteHost("rtspenc://10.126.126.4:48010", to: "127.0.0.1"),
            "rtspenc://127.0.0.1:48010"
        )
    }
}
