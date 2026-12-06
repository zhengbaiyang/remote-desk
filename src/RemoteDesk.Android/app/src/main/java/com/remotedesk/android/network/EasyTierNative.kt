package com.remotedesk.android.network

object EasyTierNative {
    init {
        System.loadLibrary("RemoteDesk.StreamCore")
    }

    external fun nativeIsAvailable(): Boolean
    external fun nativeParseConfig(configToml: String): Int
    external fun nativeRunNetworkInstance(configToml: String): Int
    external fun nativeRetainNetworkInstances(instanceNames: Array<String>): Int
    external fun nativeCollectNetworkInfos(maxInstances: Int): Array<String>
    external fun nativeGetLastError(): String
}
