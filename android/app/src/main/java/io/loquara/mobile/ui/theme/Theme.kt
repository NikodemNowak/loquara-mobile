package io.loquara.mobile.ui.theme

import android.app.Activity
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.TextSelectionColors
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowInsetsControllerCompat
import io.loquara.mobile.R
import io.loquara.mobile.settings.ThemeChoice

/**
 * The look of the app and the keyboard. Screens use only these names.
 *
 * Nothing here has a colour of its own: colour appears only in the light of a voice.
 */
@Immutable
class Look(val isDark: Boolean, val background: Color, val text: Color, val key: Color, val quietKey: Color) {
    val secondaryText = text.copy(alpha = 0.65f)
    val line = text.copy(alpha = 0.2f)
    val fill = text.copy(alpha = 0.12f)

    /** A message above the buttons, and what is on it. */
    val card = if (isDark) Color(0xFF1C2124) else Color.White

    /** Dictating while a white action stands beside it. The light keyboard is as grey as the card button. */
    val quietAction get() = if (isDark) cardButton else Color(0xFFC8CECE)
    val cardButton = if (isDark) Color(0xFF343A3D) else Color(0xFFE3E8E8)
    val cardText = if (isDark) Color(0xFF969C9E) else Color(0xFF596062)
    val cardEdge = text.copy(alpha = 0.08f)

    /** For menus and dialogs, which float above the page. */
    val raised = if (isDark) lerp(background, text, 0.1f) else Color.White
}

private val Light = Look(
    isDark = false,
    background = Color(0xFFF7F8F8),
    text = Color(0xFF101415),
    key = Color.White,
    quietKey = Color(0x211A1A1A)
)

private val Dark = Look(
    isDark = true,
    background = Color(0xFF0B0D0E),
    text = Color(0xFFF3F5F5),
    key = Color(0x33FFFFFF),
    quietKey = Color(0x17FFFFFF)
)

/** Behind the keys, so that the keyboard stands apart from the app above it. */
private val LightKeyboard = Light.on(Color(0xFFE4E7E7))
private val DarkKeyboard = Dark.on(Color(0xFF17191B))

private fun Look.on(page: Color) = Look(isDark, page, text, key, quietKey)

private val Onest = FontFamily(
    Font(R.font.onest_book, FontWeight.Normal),
    Font(R.font.onest_medium, FontWeight.Medium),
    Font(R.font.onest_semibold, FontWeight.SemiBold)
)

private fun onest(size: Int, weight: FontWeight, lineHeight: Float) = TextStyle(
    fontFamily = Onest,
    fontWeight = weight,
    fontSize = size.sp,
    lineHeight = lineHeight.em,
    lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None)
)

object Theme {
    val look: Look
        @Composable
        @ReadOnlyComposable
        get() = LocalLook.current

    val title = onest(31, FontWeight.Medium, 1.2f)
    val headline = onest(18, FontWeight.SemiBold, 1.3f)
    val body = onest(18, FontWeight.Normal, 1.35f)
    val note = onest(19, FontWeight.Normal, 1.38f)
    val editor = onest(22, FontWeight.Normal, 1.4f)
    val label = onest(16, FontWeight.Medium, 1.25f)
    val caption = onest(15, FontWeight.Normal, 1.3f)

    /** For the words that appear while somebody speaks. */
    val speech = onest(32, FontWeight.Medium, 1.3f)

    /** The same in the keyboard. */
    val keyboardSpeech = onest(20, FontWeight.Medium, 1.3f)

    val margin = 28.dp

    /** Lines of text do not get longer than this on a tablet. */
    val readableWidth = 640.dp
}

private val LocalLook = staticCompositionLocalOf<Look> { error("No theme") }

/** @param isKeyboard for the keyboard, which has a page of its own */
@Composable
fun LoquaraTheme(
    theme: ThemeChoice = ThemeChoice.System,
    isKeyboard: Boolean = false,
    content: @Composable () -> Unit
) {
    val isDark = when (theme) {
        ThemeChoice.System -> isSystemInDarkTheme()
        ThemeChoice.Light -> false
        ThemeChoice.Dark -> true
    }
    val look = if (isDark) {
        if (isKeyboard) DarkKeyboard else Dark
    } else {
        if (isKeyboard) LightKeyboard else Light
    }
    if (!isKeyboard) {
        val view = LocalView.current
        SideEffect {
            val window = (view.context as? Activity)?.window ?: return@SideEffect
            WindowInsetsControllerCompat(window, view).apply {
                isAppearanceLightStatusBars = !isDark
                isAppearanceLightNavigationBars = !isDark
            }
        }
    }
    MaterialTheme(look.toColorScheme(), typography = typography) {
        CompositionLocalProvider(
            LocalLook provides look,
            LocalContentColor provides look.text,
            LocalTextSelectionColors provides TextSelectionColors(look.text, look.text.copy(alpha = 0.25f)),
            content = content
        )
    }
}

/** For the parts that come from Material: menus, dialogs, ripples. */
private fun Look.toColorScheme() = (if (isDark) darkColorScheme() else lightColorScheme()).copy(
    primary = text,
    onPrimary = background,
    secondary = text,
    onSecondary = background,
    background = background,
    onBackground = text,
    surface = background,
    onSurface = text,
    onSurfaceVariant = secondaryText.compositeOver(background),
    surfaceContainer = raised,
    surfaceContainerHigh = raised,
    surfaceTint = Color.Transparent,
    outline = secondaryText.compositeOver(background),
    outlineVariant = line.compositeOver(background)
)

private val typography = Typography(
    bodyLarge = Theme.body,
    bodyMedium = Theme.body,
    bodySmall = Theme.caption,
    labelLarge = Theme.label,
    headlineSmall = Theme.title
)
