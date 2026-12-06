package com.remotedesk.android.ui.theme

import androidx.compose.ui.graphics.Color

enum class AppThemeMode(val rawValue: String, val displayName: String) {
    LIGHT("light", "浅色"),
    DARK("dark", "深色"),
    SYSTEM("system", "跟随系统");

    companion object {
        fun fromRaw(raw: String?): AppThemeMode =
            entries.firstOrNull { it.rawValue == raw } ?: LIGHT
    }
}

data class MobilePalette(
    val isDark: Boolean,
    // Typography & Hairlines
    val ink: Color,
    val muted: Color,
    val line: Color,
    val rim: Color,
    val cardBorder: Color,
    val focus: Color,
    // Surfaces & Elevation
    val windowSurface: Color,
    val rail: Color,
    val card: Color,
    val surfaceElevated: Color,
    val surfaceSubtle: Color,
    // Interactive Controls
    val quiet: Color,
    val hover: Color,
    val pressed: Color,
    val primary: Color,
    val primaryInk: Color,
    val deviceSelected: Color,
    val inputBg: Color,
    val fieldBorder: Color,
    // Accent & Gradients
    val accent: Color,
    val accentSoft: Color,
    val accentBorder: Color,
    val accentGradientTop: Color,
    val accentGradientBottom: Color,
    // Navigation & Segments
    val navActivePill: Color,
    val navActivePillBorder: Color,
    val segmentThumb: Color,
    val segmentThumbBorder: Color,
    // Semantics
    val ready: Color,
    val readySoft: Color,
    val warning: Color,
    val warningSoft: Color,
    val danger: Color,
    val dangerSoft: Color,
    val dangerInk: Color,
    val purple: Color,
    val purpleSoft: Color,
) {
    companion object {
        val Light = MobilePalette(
            isDark = false,
            ink = Color(0xFF1D1D1F),
            muted = Color(0xFF6E6E73),
            line = Color.Black.copy(alpha = 0.08f),
            rim = Color.Black.copy(alpha = 0.11f),
            cardBorder = Color.Black.copy(alpha = 0.08f),
            focus = Color(0xFF007AFF),
            windowSurface = Color(0xFFF5F5F7),
            rail = Color(0xFFEBECEF),
            card = Color(0xFFFFFFFF),
            surfaceElevated = Color(0xFFF8F8FA),
            surfaceSubtle = Color(0xFFEFEFF2),
            quiet = Color(0xFFF2F2F5),
            hover = Color(0xFFE8E8ED),
            pressed = Color(0xFFDDDDE3),
            primary = Color(0xFF007AFF),
            primaryInk = Color.White,
            deviceSelected = Color(0xFF007AFF).copy(alpha = 0.08f),
            inputBg = Color.White,
            fieldBorder = Color.Black.copy(alpha = 0.12f),
            accent = Color(0xFF007AFF),
            accentSoft = Color(0xFF007AFF).copy(alpha = 0.08f),
            accentBorder = Color(0xFF007AFF).copy(alpha = 0.25f),
            accentGradientTop = Color(0xFF1A8CFF),
            accentGradientBottom = Color(0xFF007AFF),
            navActivePill = Color.White,
            navActivePillBorder = Color.Black.copy(alpha = 0.08f),
            segmentThumb = Color.White,
            segmentThumbBorder = Color.Black.copy(alpha = 0.07f),
            ready = Color(0xFF248A3D),
            readySoft = Color(0xFF34C759).copy(alpha = 0.09f),
            warning = Color(0xFFB85D00),
            warningSoft = Color(0xFFFF9F0A).copy(alpha = 0.10f),
            danger = Color(0xFFFF3B30),
            dangerSoft = Color(0xFFFF3B30).copy(alpha = 0.10f),
            dangerInk = Color.White,
            purple = Color(0xFF5856D6),
            purpleSoft = Color(0xFF5856D6).copy(alpha = 0.08f),
        )

        val Dark = MobilePalette(
            isDark = true,
            ink = Color(0xFFF5F5F7),
            muted = Color(0xFF98989D),
            line = Color.White.copy(alpha = 0.08f),
            rim = Color.White.copy(alpha = 0.12f),
            cardBorder = Color.White.copy(alpha = 0.08f),
            focus = Color(0xFF0A84FF),
            windowSurface = Color(0xFF1C1C1E),
            rail = Color(0xFF161618),
            card = Color(0xFF242426),
            surfaceElevated = Color(0xFF2C2C2E),
            surfaceSubtle = Color(0xFF323235),
            quiet = Color(0xFF2C2C2E),
            hover = Color(0xFF353538),
            pressed = Color(0xFF3E3E42),
            primary = Color(0xFF0A84FF),
            primaryInk = Color.White,
            deviceSelected = Color(0xFF0A84FF).copy(alpha = 0.13f),
            inputBg = Color(0xFF1A1A1C),
            fieldBorder = Color.White.copy(alpha = 0.12f),
            accent = Color(0xFF0A84FF),
            accentSoft = Color(0xFF0A84FF).copy(alpha = 0.12f),
            accentBorder = Color(0xFF0A84FF).copy(alpha = 0.33f),
            accentGradientTop = Color(0xFF1F8FFF),
            accentGradientBottom = Color(0xFF0A84FF),
            navActivePill = Color(0xFF2C2C2E),
            navActivePillBorder = Color.White.copy(alpha = 0.10f),
            segmentThumb = Color(0xFF3A3A3D),
            segmentThumbBorder = Color.White.copy(alpha = 0.10f),
            ready = Color(0xFF30D158),
            readySoft = Color(0xFF30D158).copy(alpha = 0.11f),
            warning = Color(0xFFFF9F0A),
            warningSoft = Color(0xFFFF9F0A).copy(alpha = 0.11f),
            danger = Color(0xFFFF453A),
            dangerSoft = Color(0xFFFF453A).copy(alpha = 0.12f),
            dangerInk = Color.White,
            purple = Color(0xFF7D7AFF),
            purpleSoft = Color(0xFF7D7AFF).copy(alpha = 0.11f),
        )

        fun forDark(isDark: Boolean): MobilePalette = if (isDark) Dark else Light
    }
}
