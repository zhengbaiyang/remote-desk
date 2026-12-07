import XCTest
@testable import RemoteDeskCore

final class EasyTierNoTunConfigTests: XCTestCase {
    func testTomlGenerationWithStaticIpAndDefaultPortForwards() throws {
        let mesh = AccountMeshConfig(
            peerUrl: "tcp://203.0.113.10:11010",
            fallbackWsUrl: "wss://203.0.113.10:11012",
            networkName: "rd_team_net",
            networkSecret: "superSecret123",
            agentAuthKey: "authKeyHex",
            subnetCidr: "10.126.126.0/24"
        )

        let config = try EasyTierNoTunConfigBuilder.build(
            meshConfig: mesh,
            assignedVirtualIp: "10.126.126.7",
            targetVirtualIp: "10.126.126.2/24",
            hostname: "My iPhone 16!"
        )

        XCTAssertEqual(config.virtualIpv4, "10.126.126.7/24")
        XCTAssertEqual(config.hostname, "My-iPhone-16")
        XCTAssertEqual(config.peerUrls, ["tcp://203.0.113.10:11010", "wss://203.0.113.10:11012"])

        let toml = config.toToml()
        XCTAssertTrue(toml.contains("ipv4 = \"10.126.126.7/24\""))
        XCTAssertTrue(toml.contains("dhcp = false"))
        XCTAssertFalse(toml.contains("dhcp = true"))
        XCTAssertTrue(toml.contains("[network_identity]\nnetwork_name = \"rd_team_net\"\nnetwork_secret = \"superSecret123\""))
        XCTAssertTrue(toml.contains("[[peer]]\nuri = \"tcp://203.0.113.10:11010\""))
        XCTAssertTrue(toml.contains("[[peer]]\nuri = \"wss://203.0.113.10:11012\""))
        XCTAssertTrue(toml.contains("listeners = [\"udp://0.0.0.0:0\"]"))
        XCTAssertTrue(toml.contains("[flags]\nno_tun = true\nenable_encryption = true\nlatency_first = true"))

        // Verify all required TCP + UDP port_forward rules (CIDR stripped from targetVirtualIp)
        let expectedTcpPorts = [47984, 47989, 47999, 48010]
        for port in expectedTcpPorts {
            let block = """
            [[port_forward]]
            bind_addr = "127.0.0.1:\(port)"
            dst_addr = "10.126.126.2:\(port)"
            proto = "tcp"
            """
            XCTAssertTrue(toml.contains(block), "Missing TCP port_forward for \(port)")
        }

        let expectedUdpPorts = [47998, 47999, 48000, 48010]
        for port in expectedUdpPorts {
            let block = """
            [[port_forward]]
            bind_addr = "127.0.0.1:\(port)"
            dst_addr = "10.126.126.2:\(port)"
            proto = "udp"
            """
            XCTAssertTrue(toml.contains(block), "Missing UDP port_forward for \(port)")
        }
    }

    func testDhcpFallbackWhenAssignedVirtualIpMissing() throws {
        let config = try EasyTierNoTunConfigBuilder.build(
            networkName: "rd_net",
            networkSecret: "secret_val",
            peerUrls: ["tcp://1.2.3.4:11010", "tcp://1.2.3.4:11010"],
            assignedVirtualIp: nil,
            targetVirtualIp: nil,
            hostname: "iPad-Pro"
        )

        XCTAssertNil(config.virtualIpv4)
        XCTAssertTrue(config.useDhcpFallback)
        XCTAssertEqual(config.peerUrls, ["tcp://1.2.3.4:11010"])
        XCTAssertTrue(config.portForwards.isEmpty)

        let toml = config.toToml()
        XCTAssertTrue(toml.contains("dhcp = true"))
        XCTAssertFalse(toml.contains("ipv4 ="))
        XCTAssertTrue(toml.contains("no_tun = true"))

        // Empty string assignedVirtualIp also triggers DHCP fallback
        let emptyIpConfig = try EasyTierNoTunConfigBuilder.build(
            networkName: "rd_net",
            networkSecret: "secret_val",
            peerUrls: ["tcp://1.2.3.4:11010"],
            assignedVirtualIp: "   ",
            targetVirtualIp: nil,
            listeners: []
        )
        XCTAssertTrue(emptyIpConfig.toToml().contains("dhcp = true"))
        XCTAssertTrue(emptyIpConfig.toToml().contains("listeners = []"))
        XCTAssertFalse(emptyIpConfig.toToml().contains("ipv4 ="))
    }

    func testCustomSunshineAndAgentPorts() throws {
        let config = try EasyTierNoTunConfigBuilder.build(
            networkName: "rd_custom",
            networkSecret: "sec",
            peerUrls: ["tcp://198.51.100.2:11010"],
            assignedVirtualIp: "10.126.126.9/24",
            targetVirtualIp: "10.126.126.4",
            sunshinePort: 48989,
            agentPort: 48999
        )

        let tcpPorts = config.portForwards.filter { $0.proto == .tcp }.map(\.bindAddr)
        XCTAssertEqual(tcpPorts, [
            "127.0.0.1:47984",
            "127.0.0.1:48989",
            "127.0.0.1:48999",
            "127.0.0.1:48010",
        ])

        let udpPorts = config.portForwards.filter { $0.proto == .udp }.map(\.bindAddr)
        XCTAssertEqual(udpPorts, [
            "127.0.0.1:47998",
            "127.0.0.1:47999",
            "127.0.0.1:48000",
            "127.0.0.1:48010",
        ])
    }

    func testValidationRejectsInvalidInputsAndTopLevelKeyOrdering() throws {
        XCTAssertThrowsError(try EasyTierNoTunConfigBuilder.build(
            networkName: "bad;name",
            networkSecret: "sec",
            peerUrls: ["tcp://1.2.3.4:11010"]
        ))
        XCTAssertThrowsError(try EasyTierNoTunConfigBuilder.build(
            networkName: "rd_net",
            networkSecret: "sec",
            peerUrls: ["http://1.2.3.4:11010"]
        ))
        XCTAssertThrowsError(try EasyTierNoTunConfigBuilder.build(
            networkName: "rd_net",
            networkSecret: "sec",
            peerUrls: ["tcp://1.2.3.4:11010"],
            assignedVirtualIp: "127.0.0.1/24"
        ))
        XCTAssertThrowsError(try EasyTierNoTunConfigBuilder.defaultPortForwards(
            targetVirtualIp: "10.126.126.2",
            sunshinePort: 70000,
            agentPort: 47999
        ))

        let config = try EasyTierNoTunConfigBuilder.build(
            networkName: "rd_net",
            networkSecret: "sec",
            peerUrls: ["tcp://1.2.3.4:11010"],
            assignedVirtualIp: "10.126.126.5",
            targetVirtualIp: "10.126.126.2"
        )
        let toml = config.toToml()
        let ipv4Idx = try XCTUnwrap(toml.range(of: "ipv4 =")?.lowerBound)
        let netSectionIdx = try XCTUnwrap(toml.range(of: "[network_identity]")?.lowerBound)
        XCTAssertTrue(ipv4Idx < netSectionIdx, "Top-level ipv4/dhcp must appear before [network_identity] in TOML")
    }

    func testRunningInfoJsonParsing() {
        // 10.126.126.5 == (10 << 24) | (126 << 16) | (126 << 8) | 5 == 176061957
        // 10.126.126.2 == 176061954
        let runningJson = """
        {
          "running": true,
          "my_node_info": {
            "hostname": "iphone-ctrl",
            "virtual_ipv4": { "address": { "addr": 176061957 }, "network_length": 24 }
          },
          "peers": [
            {
              "peer_id": 42,
              "conns": [
                {
                  "tunnel": { "tunnel_type": "udp" },
                  "stats": { "latency_us": 2450 }
                }
              ]
            }
          ],
          "routes": [
            {
              "peer_id": 42,
              "hostname": "win-host",
              "ipv4_addr": { "address": { "addr": 176061954 }, "network_length": 24 },
              "cost": 1
            }
          ]
        }
        """

        let parsed = EasyTierPeerHelpers.parseRunningInfoJson(runningJson)
        XCTAssertTrue(parsed.running)
        XCTAssertNil(parsed.errorMessage)
        XCTAssertEqual(parsed.localVirtualIpv4, "10.126.126.5")
        XCTAssertEqual(parsed.peers.count, 2)
        XCTAssertTrue(parsed.peers[0].isSelf)
        XCTAssertEqual(parsed.peers[0].virtualIpv4, "10.126.126.5")
        XCTAssertFalse(parsed.peers[1].isSelf)
        XCTAssertEqual(parsed.peers[1].hostname, "win-host")
        XCTAssertEqual(parsed.peers[1].virtualIpv4, "10.126.126.2")
        XCTAssertEqual(parsed.peers[1].connectionType, EasyTierPeerHelpers.connectionTypeP2P)
        XCTAssertEqual(parsed.peers[1].protocolName, "udp")
        XCTAssertEqual(parsed.peers[1].latencyMs ?? 0, 2.45, accuracy: 0.01)
    }

    func testEasyTierFfiBridgeRawKeyValuePairUnpacking() {
        XCTAssertEqual(EasyTierFfiBridge.requiredSymbols.count, 6)
        XCTAssertEqual(EasyTierFfiBridge.keyValuePairStride, MemoryLayout<UnsafePointer<CChar>?>.stride * 2)
        XCTAssertEqual(EasyTierFfiBridge.keyValuePairStride, MemoryLayout<EasyTierFfiKeyValuePair>.stride)

        let collectFnTypeCheck: EasyTierFfiBridge.FnCollectNetworkInfos? = nil
        XCTAssertNil(collectFnTypeCheck)

        let rawBuf = UnsafeMutableRawBufferPointer.allocate(
            byteCount: EasyTierFfiBridge.keyValuePairStride * 2,
            alignment: EasyTierFfiBridge.keyValuePairAlignment
        )
        defer { rawBuf.deallocate() }
        rawBuf.initializeMemory(as: UInt8.self, repeating: 0)

        "inst-0".withCString { k0 in
            "{\"running\":true}".withCString { v0 in
                "inst-1".withCString { k1 in
                    rawBuf.storeBytes(of: k0, toByteOffset: 0, as: UnsafePointer<CChar>.self)
                    rawBuf.storeBytes(of: v0, toByteOffset: EasyTierFfiBridge.keyValuePairValueOffset, as: UnsafePointer<CChar>.self)
                    rawBuf.storeBytes(of: k1, toByteOffset: EasyTierFfiBridge.keyValuePairStride, as: UnsafePointer<CChar>.self)

                    let p0 = EasyTierFfiBridge.unpackKeyValuePair(from: UnsafeRawPointer(rawBuf.baseAddress!), atIndex: 0)
                    let p1 = EasyTierFfiBridge.unpackKeyValuePair(from: UnsafeRawPointer(rawBuf.baseAddress!), atIndex: 1)

                    XCTAssertEqual(p0.key.map { String(cString: $0) }, "inst-0")
                    XCTAssertEqual(p0.value.map { String(cString: $0) }, "{\"running\":true}")
                    XCTAssertEqual(p1.key.map { String(cString: $0) }, "inst-1")
                    XCTAssertNil(p1.value)
                }
            }
        }
    }
}
