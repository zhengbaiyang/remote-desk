package com.remotedesk.android.models

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class EasyTierPeerHelpersTest {
    @Test
    fun parsesRunningInfoJsonWithRoutesAndNodeInfo() {
        val raw = """
            {
              "running": true,
              "my_node_info": {
                "hostname": "android-client",
                "virtual_ipv4": { "address": { "addr": 176062054 }, "network_length": 24 }
              },
              "peers": [
                {
                  "peer_id": 1001,
                  "conns": [
                    {
                      "tunnel": { "tunnel_type": "tcp" },
                      "stats": { "latency_us": 8500 }
                    }
                  ]
                }
              ],
              "routes": [
                {
                  "peer_id": 1001,
                  "hostname": "gaming-pc",
                  "ipv4_addr": "10.126.126.10/24",
                  "cost": 1
                }
              ]
            }
        """.trimIndent()

        val parsed = EasyTierPeerHelpers.parseRunningInfoJson(raw)
        assertTrue(parsed.running)
        // 176062054 = (10<<24) | (126<<16) | (126<<8) | 102 -> 10.126.126.102
        assertEquals("10.126.126.102", parsed.localVirtualIpv4)
        assertEquals(2, parsed.peers.size)
        assertTrue(parsed.peers[0].isSelf)
        assertEquals("gaming-pc", parsed.peers[1].hostname)
        assertEquals("10.126.126.10", parsed.peers[1].virtualIpv4)
        assertEquals(EasyTierPeerHelpers.CONNECTION_TYPE_P2P, parsed.peers[1].connectionType)
        assertEquals("tcp", parsed.peers[1].protocolName)
        assertEquals(8.5, parsed.peers[1].latencyMs!!, 0.001)
    }

    @Test
    fun sanitizesHostnameCleanly() {
        assertEquals("Pixel-9-Pro", EasyTierPeerHelpers.sanitizeHostname("  Pixel 9 Pro!! "))
        assertEquals("remotedesk-node", EasyTierPeerHelpers.sanitizeHostname("---"))
    }
}
