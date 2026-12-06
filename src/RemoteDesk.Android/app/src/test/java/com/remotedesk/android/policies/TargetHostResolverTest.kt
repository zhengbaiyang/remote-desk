package com.remotedesk.android.policies

import com.remotedesk.android.models.DeviceProfile
import com.remotedesk.android.models.EasyTierPeerHelpers
import com.remotedesk.android.models.EasyTierPeerInfo
import com.remotedesk.android.models.SyncedDeviceInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TargetHostResolverTest {
    private fun makeSyncedDevice(
        virtualIp: String = "10.126.126.10",
        lanIp: String? = "192.168.1.25",
    ) = SyncedDeviceInfo(
        id = "dev-1",
        deviceKey = "key-1",
        name = "Workstation",
        hostname = "WORKSTATION",
        virtualIpv4 = virtualIp,
        lanIpv4 = lanIp,
    )

    @Test
    fun prefersVirtualIpWhenEasyTierPeerIsReachable() {
        val synced = makeSyncedDevice()
        val peers = listOf(
            EasyTierPeerInfo("android", "10.126.126.2", EasyTierPeerHelpers.CONNECTION_TYPE_SELF, isSelf = true),
            EasyTierPeerInfo("workstation", "10.126.126.10", EasyTierPeerHelpers.CONNECTION_TYPE_P2P, latencyMs = 12.0),
        )
        val candidates = TargetHostResolver.buildCandidates(synced, peers)
        assertEquals(
            listOf(
                TargetHostCandidate("10.126.126.10", isLanFallback = false),
                TargetHostCandidate("192.168.1.25", isLanFallback = true),
            ),
            candidates,
        )
    }

    @Test
    fun prefersLanFallbackWhenEasyTierPeerIsNotReachable() {
        val synced = makeSyncedDevice()
        val candidates = TargetHostResolver.buildCandidates(synced, emptyList())
        assertEquals(
            listOf(
                TargetHostCandidate("192.168.1.25", isLanFallback = true),
                TargetHostCandidate("10.126.126.10", isLanFallback = false),
            ),
            candidates,
        )
    }

    @Test
    fun filtersLoopbackAndApipaAddresses() {
        val synced = makeSyncedDevice(virtualIp = "127.0.0.1", lanIp = "169.254.12.34")
        val candidates = TargetHostResolver.buildCandidates(synced, null)
        assertTrue(candidates.isEmpty())
    }

    @Test
    fun classifiesPeersAndResolvesAliases() {
        val synced = makeSyncedDevice()
        val local = DeviceProfile.create(name = "HomePC", hostAddress = "192.168.1.99")

        val pSynced = EasyTierPeerInfo("ws", "10.126.126.10", EasyTierPeerHelpers.CONNECTION_TYPE_P2P)
        assertEquals(PeerAddState.AlreadySynced, DeviceIdentityHelper.classifyPeer(pSynced, false, listOf(synced), listOf(local)).state)

        val pLocal = EasyTierPeerInfo("home", "192.168.1.99", EasyTierPeerHelpers.CONNECTION_TYPE_P2P)
        assertEquals(PeerAddState.AlreadyLocal, DeviceIdentityHelper.classifyPeer(pLocal, false, listOf(synced), listOf(local)).state)

        val pNew = EasyTierPeerInfo("new-pc", "10.126.126.55", EasyTierPeerHelpers.CONNECTION_TYPE_P2P)
        assertEquals(PeerAddState.CanAdd, DeviceIdentityHelper.classifyPeer(pNew, false, listOf(synced), listOf(local)).state)

        assertTrue(DeviceIdentityHelper.isLocalHostAddress("127.0.0.1", null, null, null, null))
        assertFalse(DeviceIdentityHelper.isLocalHostAddress("10.126.126.55", "10.126.126.2", emptyList(), emptyList(), "phone"))
        assertEquals(
            "My Alias",
            DeviceIdentityHelper.resolveSyncedDeviceDisplayName(synced, mapOf("KEY-1" to "My Alias"), "other-key", null),
        )
    }
}
