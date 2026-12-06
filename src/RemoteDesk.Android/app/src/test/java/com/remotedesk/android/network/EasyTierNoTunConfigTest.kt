package com.remotedesk.android.network

import com.remotedesk.android.models.AccountMeshConfig
import com.remotedesk.android.models.RemoteDeskException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EasyTierNoTunConfigTest {
    private val sampleMesh = AccountMeshConfig(
        peerUrl = "tcp://203.0.113.10:11010",
        fallbackWsUrl = "ws://203.0.113.10:11011",
        networkName = "rd_net_01",
        networkSecret = "rd_secret_01",
        agentAuthKey = "auth_key_01",
        subnetCidr = "10.126.126.0/24",
    )

    @Test
    fun buildWithStaticIpAndTargetGeneratesNoTunTomlAndPortForwards() {
        val config = EasyTierNoTunConfigBuilder.build(
            meshConfig = sampleMesh,
            assignedVirtualIp = "10.126.126.42",
            targetVirtualIp = "10.126.126.10",
            hostname = "Pixel 9 Pro",
        )

        val toml = config.toToml()
        assertTrue(toml.contains("""instance_name = "remotedesk-android""""))
        assertTrue(toml.contains("""hostname = "Pixel-9-Pro""""))
        assertTrue(toml.contains("""ipv4 = "10.126.126.42/24""""))
        assertTrue(toml.contains("dhcp = false"))
        assertTrue(toml.contains("[network_identity]"))
        assertTrue(toml.contains("""network_name = "rd_net_01""""))
        assertTrue(toml.contains("""network_secret = "rd_secret_01""""))
        assertTrue(toml.contains("[[peer]]"))
        assertTrue(toml.contains("""uri = "tcp://203.0.113.10:11010""""))
        assertTrue(toml.contains("""uri = "ws://203.0.113.10:11011""""))
        assertTrue(toml.contains("[flags]"))
        assertTrue(toml.contains("no_tun = true"))
        assertTrue(toml.contains("enable_encryption = true"))

        // Verify all 8 default port_forward rules (4 TCP + 4 UDP)
        assertEquals(8, config.portForwards.size)
        assertTrue(toml.contains("""bind_addr = "127.0.0.1:47984""""))
        assertTrue(toml.contains("""bind_addr = "127.0.0.1:47989""""))
        assertTrue(toml.contains("""bind_addr = "127.0.0.1:47999""""))
        assertTrue(toml.contains("""bind_addr = "127.0.0.1:48010""""))
        assertTrue(toml.contains("""bind_addr = "127.0.0.1:47998""""))
        assertTrue(toml.contains("""bind_addr = "127.0.0.1:48000""""))
        assertTrue(toml.contains("""dst_addr = "10.126.126.10:47984""""))
        assertTrue(toml.contains("""dst_addr = "10.126.126.10:48000""""))
    }

    @Test
    fun buildWithoutAssignedIpEnablesDhcpFallback() {
        val config = EasyTierNoTunConfigBuilder.build(
            meshConfig = sampleMesh,
            assignedVirtualIp = null,
            targetVirtualIp = null,
        )
        val toml = config.toToml()
        assertFalse(toml.contains("ipv4 ="))
        assertTrue(toml.contains("dhcp = true"))
        assertTrue(config.portForwards.isEmpty())
    }

    @Test(expected = RemoteDeskException.ValidationError::class)
    fun rejectsUnsafeTokenCharacters() {
        EasyTierNoTunConfigBuilder.build(
            networkName = "bad;name",
            networkSecret = "secret",
            peerUrls = listOf("tcp://1.2.3.4:11010"),
        )
    }
}
