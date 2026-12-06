package com.remotedesk.android.ui.theme

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

val LocalMobilePalette = staticCompositionLocalOf { MobilePalette.Light }

@Composable
fun RemoteDeskTheme(
    themeMode: AppThemeMode,
    content: @Composable () -> Unit,
) {
    val isDark = when (themeMode) {
        AppThemeMode.LIGHT -> false
        AppThemeMode.DARK -> true
        AppThemeMode.SYSTEM -> isSystemInDarkTheme()
    }
    val palette = MobilePalette.forDark(isDark)
    val colorScheme = if (isDark) {
        darkColorScheme(
            primary = palette.primary,
            onPrimary = palette.primaryInk,
            secondary = palette.purple,
            background = palette.windowSurface,
            onBackground = palette.ink,
            surface = palette.card,
            onSurface = palette.ink,
            surfaceVariant = palette.surfaceElevated,
            onSurfaceVariant = palette.muted,
            outline = palette.line,
            error = palette.danger,
            onError = palette.dangerInk,
        )
    } else {
        lightColorScheme(
            primary = palette.primary,
            onPrimary = palette.primaryInk,
            secondary = palette.purple,
            background = palette.windowSurface,
            onBackground = palette.ink,
            surface = palette.card,
            onSurface = palette.ink,
            surfaceVariant = palette.surfaceElevated,
            onSurfaceVariant = palette.muted,
            outline = palette.line,
            error = palette.danger,
            onError = palette.dangerInk,
        )
    }

    CompositionLocalProvider(LocalMobilePalette provides palette) {
        MaterialTheme(
            colorScheme = colorScheme,
            typography = RemoteDeskTypography,
            content = content,
        )
    }
}

enum class RDBadgeTone {
    NEUTRAL,
    READY,
    ACCENT,
    WARNING,
    DANGER,
    PURPLE,
}

@Composable
fun RDStatusBadge(
    text: String,
    tone: RDBadgeTone = RDBadgeTone.NEUTRAL,
    dotColor: Color? = null,
    modifier: Modifier = Modifier,
) {
    val palette = LocalMobilePalette.current
    val (fg, bg) = when (tone) {
        RDBadgeTone.NEUTRAL -> palette.muted to palette.surfaceSubtle
        RDBadgeTone.READY -> palette.ready to palette.readySoft
        RDBadgeTone.ACCENT -> palette.accent to palette.accentSoft
        RDBadgeTone.WARNING -> palette.warning to palette.warningSoft
        RDBadgeTone.DANGER -> palette.danger to palette.dangerSoft
        RDBadgeTone.PURPLE -> palette.purple to palette.purpleSoft
    }

    Row(
        modifier = modifier
            .clip(CircleShape)
            .background(bg)
            .padding(horizontal = 9.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        if (dotColor != null) {
            Box(
                modifier = Modifier
                    .size(6.dp)
                    .clip(CircleShape)
                    .background(dotColor),
            )
        }
        Text(
            text = text,
            color = fg,
            fontSize = 11.5.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
fun RDCard(
    modifier: Modifier = Modifier,
    padding: Dp = 15.dp,
    cornerRadius: Dp = 16.dp,
    content: @Composable ColumnScope.() -> Unit,
) {
    val palette = LocalMobilePalette.current
    val shape = RoundedCornerShape(cornerRadius)
    Column(
        modifier = modifier
            .shadow(
                elevation = if (palette.isDark) 4.dp else 2.dp,
                shape = shape,
                ambientColor = Color.Black.copy(alpha = if (palette.isDark) 0.25f else 0.06f),
                spotColor = Color.Black.copy(alpha = if (palette.isDark) 0.25f else 0.06f),
            )
            .clip(shape)
            .background(palette.card)
            .border(1.dp, palette.cardBorder, shape)
            .padding(padding),
        content = content,
    )
}

@Composable
fun RDSubtleCard(
    modifier: Modifier = Modifier,
    padding: Dp = 12.dp,
    cornerRadius: Dp = 12.dp,
    content: @Composable ColumnScope.() -> Unit,
) {
    val palette = LocalMobilePalette.current
    val shape = RoundedCornerShape(cornerRadius)
    Column(
        modifier = modifier
            .clip(shape)
            .background(palette.surfaceElevated)
            .border(1.dp, palette.line, shape)
            .padding(padding),
        content = content,
    )
}

@Composable
fun RDPrimaryButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    contentPadding: PaddingValues = PaddingValues(horizontal = 16.dp, vertical = 10.dp),
    content: @Composable RowScope.() -> Unit,
) {
    val palette = LocalMobilePalette.current
    val shape = RoundedCornerShape(11.dp)
    Button(
        onClick = onClick,
        enabled = enabled,
        modifier = modifier,
        shape = shape,
        colors = ButtonDefaults.buttonColors(
            containerColor = palette.accent,
            contentColor = palette.primaryInk,
            disabledContainerColor = palette.accent.copy(alpha = 0.42f),
            disabledContentColor = palette.primaryInk.copy(alpha = 0.72f),
        ),
        contentPadding = contentPadding,
        elevation = ButtonDefaults.buttonElevation(defaultElevation = 2.dp, pressedElevation = 0.dp),
        content = content,
    )
}

@Composable
fun RDQuietButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    isSelected: Boolean = false,
    contentPadding: PaddingValues = PaddingValues(horizontal = 13.dp, vertical = 9.dp),
    content: @Composable RowScope.() -> Unit,
) {
    val palette = LocalMobilePalette.current
    val shape = RoundedCornerShape(10.dp)
    Button(
        onClick = onClick,
        enabled = enabled,
        modifier = modifier,
        shape = shape,
        border = BorderStroke(1.dp, if (isSelected) palette.accentBorder else palette.line),
        colors = ButtonDefaults.buttonColors(
            containerColor = if (isSelected) palette.accentSoft else palette.quiet,
            contentColor = if (isSelected) palette.accent else palette.ink,
            disabledContainerColor = palette.quiet.copy(alpha = 0.48f),
            disabledContentColor = palette.muted,
        ),
        contentPadding = contentPadding,
        elevation = ButtonDefaults.buttonElevation(defaultElevation = 0.dp, pressedElevation = 0.dp),
        content = content,
    )
}

@Composable
fun RDDangerButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    filled: Boolean = false,
    contentPadding: PaddingValues = PaddingValues(horizontal = 13.dp, vertical = 9.dp),
    content: @Composable RowScope.() -> Unit,
) {
    val palette = LocalMobilePalette.current
    val shape = RoundedCornerShape(10.dp)
    Button(
        onClick = onClick,
        enabled = enabled,
        modifier = modifier,
        shape = shape,
        border = if (filled) null else BorderStroke(1.dp, palette.danger.copy(alpha = 0.28f)),
        colors = ButtonDefaults.buttonColors(
            containerColor = if (filled) palette.danger else palette.dangerSoft,
            contentColor = if (filled) palette.dangerInk else palette.danger,
            disabledContainerColor = palette.dangerSoft.copy(alpha = 0.45f),
            disabledContentColor = palette.danger.copy(alpha = 0.45f),
        ),
        contentPadding = contentPadding,
        elevation = ButtonDefaults.buttonElevation(defaultElevation = 0.dp, pressedElevation = 0.dp),
        content = content,
    )
}

enum class RDCapsuleTone {
    NORMAL,
    ACTIVE,
    WARNING,
    DANGER,
}

@Composable
fun RDCapsuleButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    tone: RDCapsuleTone = RDCapsuleTone.NORMAL,
    contentPadding: PaddingValues = PaddingValues(horizontal = 10.dp, vertical = 6.dp),
    content: @Composable RowScope.() -> Unit,
) {
    val (fg, bg, borderColor) = when (tone) {
        RDCapsuleTone.NORMAL -> Triple(
            Color(0xFFF5F5F7),
            Color.White.copy(alpha = 0.11f),
            Color.White.copy(alpha = 0.16f),
        )
        RDCapsuleTone.ACTIVE -> Triple(
            Color.White,
            Color(0xFF0A84FF).copy(alpha = 0.92f),
            Color(0xFF4DA3FF).copy(alpha = 0.55f),
        )
        RDCapsuleTone.WARNING -> Triple(
            Color(0xFFFF9F0A),
            Color(0xFFFF9F0A).copy(alpha = 0.18f),
            Color(0xFFFF9F0A).copy(alpha = 0.35f),
        )
        RDCapsuleTone.DANGER -> Triple(
            Color.White,
            Color(0xFFFF453A).copy(alpha = 0.90f),
            Color(0xFFFF6961).copy(alpha = 0.45f),
        )
    }
    Surface(
        onClick = onClick,
        enabled = enabled,
        modifier = modifier,
        shape = RoundedCornerShape(9.dp),
        color = if (enabled) bg else bg.copy(alpha = 0.45f),
        contentColor = if (enabled) fg else fg.copy(alpha = 0.45f),
        border = BorderStroke(1.dp, borderColor),
    ) {
        Row(
            modifier = Modifier.padding(contentPadding),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
            content = content,
        )
    }
}

@Composable
fun RDTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    singleLine: Boolean = true,
    visualTransformation: VisualTransformation = VisualTransformation.None,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    keyboardActions: KeyboardActions = KeyboardActions.Default,
    trailingIcon: @Composable (() -> Unit)? = null,
) {
    val palette = LocalMobilePalette.current
    OutlinedTextField(
        value = value,
        onValueChange = onValueChange,
        modifier = modifier.fillMaxWidth(),
        placeholder = {
            Text(
                text = placeholder,
                color = palette.muted.copy(alpha = 0.75f),
                fontSize = 14.sp,
            )
        },
        singleLine = singleLine,
        visualTransformation = visualTransformation,
        keyboardOptions = keyboardOptions,
        keyboardActions = keyboardActions,
        trailingIcon = trailingIcon,
        shape = RoundedCornerShape(10.dp),
        colors = OutlinedTextFieldDefaults.colors(
            focusedTextColor = palette.ink,
            unfocusedTextColor = palette.ink,
            focusedContainerColor = palette.inputBg,
            unfocusedContainerColor = palette.inputBg,
            focusedBorderColor = palette.focus,
            unfocusedBorderColor = palette.fieldBorder,
            cursorColor = palette.accent,
        ),
    )
}
