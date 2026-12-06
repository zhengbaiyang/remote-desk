package com.remotedesk.android

import android.app.Application
import com.remotedesk.android.network.AgentPeerClient
import com.remotedesk.android.network.EasyTierFfiBridge
import com.remotedesk.android.network.SyncApiClient
import com.remotedesk.android.security.SecretProtector
import com.remotedesk.android.storage.SettingsStore

class RemoteDeskApp : Application() {
    lateinit var settingsStore: SettingsStore
        private set

    val syncApiClient: SyncApiClient by lazy { SyncApiClient() }
    val agentPeerClient: AgentPeerClient by lazy { AgentPeerClient() }
    val easyTierBridge: EasyTierFfiBridge get() = EasyTierFfiBridge.shared

    override fun onCreate() {
        super.onCreate()
        SecretProtector.configure(this)
        settingsStore = SettingsStore(this)
    }
}
