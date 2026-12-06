package com.remotedesk.android

import android.content.pm.ActivityInfo
import android.os.Bundle
import android.view.KeyEvent
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.remotedesk.android.ui.screens.MainScreen
import com.remotedesk.android.ui.theme.AppThemeMode
import com.remotedesk.android.ui.theme.RemoteDeskTheme
import com.remotedesk.android.ui.viewmodel.MobileAppViewModel

class MainActivity : ComponentActivity() {
    private val viewModel: MobileAppViewModel by viewModels()
    private var activeSessionKeyForwarder: ((KeyEvent) -> Boolean)? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)

        setContent {
            val uiState by viewModel.uiState.collectAsState()
            var isSessionActive by remember { mutableStateOf(false) }
            var isPortraitSessionMode by remember { mutableStateOf(!uiState.preferLandscapeSession) }

            val systemDark = isSystemInDarkTheme()
            val isDarkTheme = when (uiState.themeMode) {
                AppThemeMode.LIGHT -> false
                AppThemeMode.DARK -> true
                AppThemeMode.SYSTEM -> systemDark
            }

            LaunchedEffect(uiState.activeSessionLaunch?.id) {
                if (uiState.activeSessionLaunch != null) {
                    isPortraitSessionMode = !uiState.preferLandscapeSession
                    isSessionActive = true
                } else {
                    isSessionActive = false
                }
            }

            LaunchedEffect(isSessionActive, isPortraitSessionMode, isDarkTheme) {
                applyWindowAndOrientation(
                    sessionActive = isSessionActive,
                    portraitSession = isPortraitSessionMode,
                    isDarkTheme = isDarkTheme,
                )
            }

            RemoteDeskTheme(themeMode = uiState.themeMode) {
                MainScreen(
                    uiState = uiState,
                    viewModel = viewModel,
                    isPortraitSessionMode = isPortraitSessionMode,
                    onSessionActiveChanged = { isSessionActive = it },
                    onTogglePortraitSessionMode = {
                        isPortraitSessionMode = !isPortraitSessionMode
                    },
                    onRegisterKeyForwarder = { forwarder ->
                        activeSessionKeyForwarder = forwarder
                    },
                )
            }
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val forwarder = activeSessionKeyForwarder
        if (forwarder != null &&
            event.keyCode != KeyEvent.KEYCODE_BACK &&
            event.keyCode != KeyEvent.KEYCODE_VOLUME_UP &&
            event.keyCode != KeyEvent.KEYCODE_VOLUME_DOWN &&
            event.keyCode != KeyEvent.KEYCODE_POWER
        ) {
            if (forwarder(event)) {
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    private fun applyWindowAndOrientation(
        sessionActive: Boolean,
        portraitSession: Boolean,
        isDarkTheme: Boolean,
    ) {
        requestedOrientation = if (sessionActive) {
            if (portraitSession) {
                ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
            } else {
                ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            }
        } else {
            ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }

        if (sessionActive) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }

        val insetsController = WindowCompat.getInsetsController(window, window.decorView)
        insetsController.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        if (sessionActive) {
            insetsController.hide(WindowInsetsCompat.Type.systemBars())
            insetsController.isAppearanceLightStatusBars = false
            insetsController.isAppearanceLightNavigationBars = false
        } else {
            insetsController.show(WindowInsetsCompat.Type.systemBars())
            insetsController.isAppearanceLightStatusBars = !isDarkTheme
            insetsController.isAppearanceLightNavigationBars = !isDarkTheme
        }
    }
}
