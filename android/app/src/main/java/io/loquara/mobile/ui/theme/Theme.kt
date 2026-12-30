package io.loquara.mobile.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color

private val Light = lightColorScheme(
    primary = Color(0xFF1C3FE0),
    onPrimary = Color.White,
    background = Color.White,
    onBackground = Color(0xFF0E1230),
    surface = Color.White,
    onSurface = Color(0xFF0E1230),
    onSurfaceVariant = Color(0xFF5A6078),
    outline = Color(0xFF8C93AB)
)

private val Dark = darkColorScheme(
    primary = Color(0xFF8099FF),
    onPrimary = Color(0xFF0B1030),
    background = Color(0xFF0B0E1E),
    onBackground = Color(0xFFEEF0FA),
    surface = Color(0xFF0B0E1E),
    onSurface = Color(0xFFEEF0FA),
    onSurfaceVariant = Color(0xFFA3A9C2),
    outline = Color(0xFF6B728E)
)

@Composable
fun LoquaraTheme(content: @Composable () -> Unit) {
    val colors = if (isSystemInDarkTheme()) Dark else Light
    MaterialTheme(colors) {
        CompositionLocalProvider(LocalContentColor provides colors.onBackground, content = content)
    }
}
