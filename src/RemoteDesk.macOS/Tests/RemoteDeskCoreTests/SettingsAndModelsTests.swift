import XCTest
@testable import RemoteDeskCore

final class SettingsAndModelsTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteDeskCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testDeviceProfileNormalizationAndValidation() throws {
        let device = try DeviceProfile.create(name: "  家里的电脑  ", hostAddress: " 10.126.126.2 ")
        XCTAssertEqual(device.name, "家里的电脑")
        XCTAssertEqual(device.hostAddress, "10.126.126.2")
        XCTAssertEqual(device.streamAppName, "Desktop")
        XCTAssertEqual(device.stream, StreamOptions.fromPreset(.high2K))
        XCTAssertTrue(device.supportsStream)

        let ipv6 = try DeviceProfile.create(name: "校园网 IPv6", hostAddress: "2001:da8:201::1")
        XCTAssertEqual(ipv6.hostAddress, "2001:da8:201::1")

        let dns = try DeviceProfile.create(
            name: "宿舍主机",
            hostAddress: "dorm-pc.campus.edu.cn",
            stream: .fromPreset(.ultra120),
            streamAppName: "Steam Big Picture"
        )
        XCTAssertEqual(dns.hostAddress, "dorm-pc.campus.edu.cn")
        XCTAssertEqual(dns.streamAppName, "Steam Big Picture")

        // Reject injection vectors and invalid hosts
        let badHosts = [
            "", "   ", "--relay", "123 & calc", "123\n456", "999.999.999.999",
            "12345", "192.168.01.1", "host.123", "fe80::1%en0", "-bad.host",
        ]
        for bad in badHosts {
            XCTAssertThrowsError(try DeviceProfile.create(name: "Test", hostAddress: bad), "Should reject \(bad)")
        }
        XCTAssertThrowsError(try DeviceProfile.create(name: "   ", hostAddress: "10.0.0.1"))
        XCTAssertThrowsError(try DeviceProfile.create(name: "Test", hostAddress: "10.0.0.1", streamAppName: "-flag"))
    }

    func testStreamOptionsPresetsBoundariesAndNormalization() throws {
        let ultra = StreamOptions.fromPreset(.ultra120)
        XCTAssertEqual(ultra.width, 1920)
        XCTAssertEqual(ultra.height, 1080)
        XCTAssertEqual(ultra.fps, 120)
        XCTAssertEqual(ultra.bitrateMbps, 45)
        XCTAssertEqual(ultra.codec, .h265)
        XCTAssertTrue(ultra.hardwareDecoding)

        let high2k = StreamOptions.fromPreset(.high2K)
        XCTAssertEqual(high2k.width, 2560)
        XCTAssertEqual(high2k.height, 1440)
        XCTAssertEqual(high2k.fps, 60)
        XCTAssertEqual(high2k.bitrateMbps, 35)
        XCTAssertEqual(high2k.sharpeningPercent, 30)

        let saver = StreamOptions.fromPreset(.saver)
        XCTAssertEqual(saver.bitrateMbps, 12)
        XCTAssertEqual(saver.codec, .h264)
        XCTAssertEqual(saver.sharpeningPercent, 20)

        // Exact min & max boundaries succeed
        _ = try StreamOptions.create(preset: .custom, width: 640, height: 480, fps: 30, bitrateMbps: 2, codec: .auto, hardwareDecoding: false, fullColorRange: false, enable10Bit: false, enableYuv444: false, sharpeningPercent: 0)
        _ = try StreamOptions.create(preset: .custom, width: 7680, height: 4320, fps: 240, bitrateMbps: 150, codec: .av1, hardwareDecoding: true, fullColorRange: true, enable10Bit: true, enableYuv444: true, sharpeningPercent: 100)

        // Out-of-range values fail
        XCTAssertThrowsError(try StreamOptions(preset: .custom, width: 639, height: 1080, fps: 60, bitrateMbps: 20, codec: .h265, hardwareDecoding: true).validate())
        XCTAssertThrowsError(try StreamOptions(preset: .custom, width: 7681, height: 1080, fps: 60, bitrateMbps: 20, codec: .h265, hardwareDecoding: true).validate())
        XCTAssertThrowsError(try StreamOptions(preset: .custom, width: 1920, height: 479, fps: 60, bitrateMbps: 20, codec: .h265, hardwareDecoding: true).validate())
        XCTAssertThrowsError(try StreamOptions(preset: .custom, width: 1920, height: 1080, fps: 29, bitrateMbps: 20, codec: .h265, hardwareDecoding: true).validate())
        XCTAssertThrowsError(try StreamOptions(preset: .custom, width: 1920, height: 1080, fps: 60, bitrateMbps: 1, codec: .h265, hardwareDecoding: true).validate())
        XCTAssertThrowsError(try StreamOptions(preset: .custom, width: 1920, height: 1080, fps: 60, bitrateMbps: 20, codec: .h265, hardwareDecoding: true, sharpeningPercent: 101).validate())

        // Normalize clamps out-of-range
        XCTAssertEqual(StreamOptions.normalize(nil), high2k)
        let clamped = StreamOptions.normalize(StreamOptions(preset: .custom, width: 100, height: 9999, fps: 500, bitrateMbps: 1, codec: .auto, hardwareDecoding: false, sharpeningPercent: 200))
        XCTAssertEqual(clamped.width, 640)
        XCTAssertEqual(clamped.height, 4320)
        XCTAssertEqual(clamped.fps, 240)
        XCTAssertEqual(clamped.bitrateMbps, 2)
        XCTAssertEqual(clamped.sharpeningPercent, 100)
    }

    func testSettingsStorePersistenceAndLegacyMigration() throws {
        let settingsURL = tempDir.appendingPathComponent("prefs/settings.json")
        let store = SettingsStore(url: settingsURL)

        let initial = try store.load()
        XCTAssertEqual(initial.devices.count, 0)
        XCTAssertFalse(initial.useDarkTheme)
        XCTAssertFalse(initial.autoMatchResolution)
        XCTAssertTrue(initial.autoSyncClipboard)

        // Legacy RustDesk-only JSON loads cleanly with RustDesk entry dropped
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacyJson = #"{"device":{"name":"旧电脑","id":"123456789"},"autoMatchResolution":true,"useDarkTheme":true}"#
        try Data(legacyJson.utf8).write(to: settingsURL)
        let migrated = try store.load()
        XCTAssertEqual(migrated.devices.count, 0)
        XCTAssertTrue(migrated.useDarkTheme)
        XCTAssertFalse(migrated.autoMatchResolution)

        // Save extended v2 settings and reload
        let d1 = try DeviceProfile.create(name: "Mac Studio", hostAddress: "192.168.1.50", stream: .fromPreset(.ultra120))
        let d2 = try DeviceProfile.create(name: "工位主机", hostAddress: "10.126.126.3")
        let customStream = try StreamOptions.create(preset: .custom, width: 3840, height: 2160, fps: 120, bitrateMbps: 80, codec: .av1, hardwareDecoding: false)
        let toSave = AppSettings(
            devices: [d1, d2],
            sunshinePath: "/usr/local/bin/sunshine",
            downloadMirrorPrefix: "https://gh-proxy.example/",
            useDarkTheme: false,
            hostModeEnabled: true,
            defaultStream: customStream,
            localDeviceName: "My MacBook Pro",
            autoMatchResolution: true,
            autoSyncClipboard: false
        )
        try store.save(toSave)
        let loaded = try SettingsStore(url: settingsURL).load()
        XCTAssertEqual(loaded.devices, [d1, d2])
        XCTAssertEqual(loaded.sunshinePath, "/usr/local/bin/sunshine")
        XCTAssertFalse(loaded.useDarkTheme)
        XCTAssertTrue(loaded.hostModeEnabled)
        XCTAssertEqual(loaded.defaultStream, customStream)
        XCTAssertFalse(loaded.autoSyncClipboard)
        XCTAssertTrue(loaded.autoMatchResolution)

        // Legacy 7-field DefaultStream JSON gets safe defaults
        let legacyStreamJson = #"{"defaultStream":{"preset":"Custom","width":2560,"height":1440,"fps":60,"bitrateMbps":40,"codec":"H265","hardwareDecoding":true}}"#
        try Data(legacyStreamJson.utf8).write(to: settingsURL)
        let legacyStream = try XCTUnwrap(try store.load().defaultStream)
        XCTAssertTrue(legacyStream.fullColorRange)
        XCTAssertFalse(legacyStream.enable10Bit)
        XCTAssertFalse(legacyStream.enableYuv444)
        XCTAssertEqual(legacyStream.sharpeningPercent, 30)

        // Malformed JSON throws
        try Data("{".utf8).write(to: settingsURL)
        XCTAssertThrowsError(try store.load())
    }

    func testSecretProtectorAesGcmRoundTripAndIsolation() throws {
        let keyDir = tempDir.appendingPathComponent("secrets", isDirectory: true)
        let secret = "rd-session-token-测试-123456!"

        let userProtected = try SecretProtector.protectCurrentUser(secret, keyDirectoryOverride: keyDir)
        XCTAssertTrue(userProtected.hasPrefix("aesgcm-u:"))
        XCTAssertEqual(try SecretProtector.unprotect(userProtected, keyDirectoryOverride: keyDir), secret)

        let machineProtected = try SecretProtector.protectLocalMachine(secret, keyDirectoryOverride: keyDir)
        XCTAssertTrue(machineProtected.hasPrefix("aesgcm-m:"))
        XCTAssertEqual(try SecretProtector.unprotect(machineProtected, keyDirectoryOverride: keyDir), secret)

        // Different scope prefix cannot decrypt cross-scope ciphertext
        let swapped = "aesgcm-m:" + String(userProtected.dropFirst("aesgcm-u:".count))
        XCTAssertThrowsError(try SecretProtector.unprotect(swapped, keyDirectoryOverride: keyDir))

        // Plain & legacy passthrough
        let plainEncoded = "plain:" + Data("hello".utf8).base64EncodedString()
        XCTAssertEqual(try SecretProtector.unprotect(plainEncoded), "hello")
        XCTAssertEqual(try SecretProtector.unprotect("legacy-raw"), "legacy-raw")

        // Windows DPAPI prefix throws unsupported on macOS
        XCTAssertThrowsError(try SecretProtector.unprotect("dpapi-u:AAAA"))
        XCTAssertNil(SecretProtector.tryUnprotect("dpapi-m:AAAA"))

        // Deprecated login Keychain prefixes fail cleanly without touching login Keychain
        XCTAssertThrowsError(try SecretProtector.unprotect("keychain-u:u-old-item"))
        XCTAssertNil(SecretProtector.tryUnprotect("keychain-u:u-old-item"))
        XCTAssertNil(SecretProtector.tryUnprotect("keychain-m:m-old-item"))
        XCTAssertNil(SecretProtector.tryUnprotect("kc:legacy-item"))

        // Even with preferKeychain: true, SecretProtector uses local AES-GCM file storage (zero Keychain prompts)
        let forcedAes = try SecretProtector.protect(secret, scope: .currentUser, keyDirectoryOverride: keyDir, preferKeychain: true)
        XCTAssertTrue(forcedAes.hasPrefix("aesgcm-u:"))
        XCTAssertEqual(try SecretProtector.unprotect(forcedAes, keyDirectoryOverride: keyDir), secret)
    }
}
