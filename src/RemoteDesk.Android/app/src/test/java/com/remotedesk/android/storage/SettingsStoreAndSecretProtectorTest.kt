package com.remotedesk.android.storage

import com.remotedesk.android.models.AccountSettings
import com.remotedesk.android.models.DeviceProfile
import com.remotedesk.android.models.StreamOptions
import com.remotedesk.android.models.StreamQualityPreset
import com.remotedesk.android.security.SecretProtector
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class SettingsStoreAndSecretProtectorTest {
    @Rule
    @JvmField
    val tempFolder = TemporaryFolder()

    @Test
    fun saveAndLoadSettingsRoundTrips() {
        val dir = tempFolder.newFolder("cfg")
        val store = SettingsStore(File(dir, "settings.json"))
        val tokenEnc = SecretProtector.protectCurrentUser("secret-session-token", keyDirectoryOverride = dir)
        assertTrue(tokenEnc.startsWith("aesgcm-u:"))
        assertEquals("secret-session-token", SecretProtector.unprotect(tokenEnc, keyDirectoryOverride = dir))

        val settings = AppSettings(
            devices = listOf(
                DeviceProfile.create(
                    name = "Studio PC",
                    hostAddress = "192.168.1.50",
                    stream = StreamOptions.fromPreset(StreamQualityPreset.Ultra120),
                ),
            ),
            useDarkTheme = true,
            account = AccountSettings(
                serverUrl = "https://sync.example.com:11020",
                username = "alice",
                protectedSessionToken = tokenEnc,
            ),
            localDeviceKey = "0123456789abcdef0123456789abcdef",
            localDeviceName = "My Android",
        )

        store.save(settings)
        val loaded = store.load()
        assertEquals(settings, loaded)
    }
}
