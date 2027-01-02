package io.loquara.mobile.ui.components

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.dp

// Loquara's own signs for actions: one quiet line on a grid of 24, with round ends. They take the colour of the text.
// The pictures in light, for the places of the settings, are in the drawables.

object Glyphs {
    val Back by lazy { glyph("M20 12H4M11 5l-7 7 7 7", isMirrored = true) }
    val Close by lazy { glyph("M6 6l12 12M18 6 6 18") }
    val Add by lazy { glyph("M12 5v14M5 12h14") }
    val Done by lazy { glyph("m5 12.5 4.7 4.7L19.5 7") }

    /** This row opens a page. */
    val Page by lazy { glyph("m9.5 6 6 6-6 6", isMirrored = true) }

    /** This row opens a menu. */
    val Menu by lazy { glyph("m8 9.5 4-4 4 4M8 14.5l4 4 4-4") }
    val Search by lazy { glyph("M4 10.5a6.5 6.5 0 1 0 13 0a6.5 6.5 0 1 0-13 0M15.4 15.4l5.1 5.1") }
    val Copy by lazy {
        glyph(
            "M11.5 8.5h6a3 3 0 0 1 3 3v6a3 3 0 0 1-3 3h-6a3 3 0 0 1-3-3v-6a3 3 0 0 1 3-3z" +
                "M15.5 5.3a2.8 2.8 0 0 0-2.7-1.8H6.5a3 3 0 0 0-3 3v6.3a2.8 2.8 0 0 0 1.8 2.7"
        )
    }
    val Share by lazy { glyph("M12 15.5V4M7.8 8 12 4l4.2 4M4 14.5V18a3 3 0 0 0 3 3h10a3 3 0 0 0 3-3v-3.5") }
    val Delete by lazy {
        glyph(
            "M4 6.5h16M9 6.5V4.8a1.3 1.3 0 0 1 1.3-1.3h3.4A1.3 1.3 0 0 1 15 4.8v1.7" +
                "M6 6.5l.8 11.3a3 3 0 0 0 3 2.7h4.4a3 3 0 0 0 3-2.7L18 6.5"
        )
    }
    val Microphone by lazy {
        glyph(
            "M12 3a3.5 3.5 0 0 1 3.5 3.5V11a3.5 3.5 0 0 1-7 0V6.5A3.5 3.5 0 0 1 12 3zM5 11.5a7 7 0 0 0 14 0M12 18.5V21"
        )
    }
    val Keyboard by lazy {
        glyph(
            "M6 5h12a3.5 3.5 0 0 1 3.5 3.5v7A3.5 3.5 0 0 1 18 19H6a3.5 3.5 0 0 1-3.5-3.5v-7A3.5 3.5 0 0 1 6 5z" +
                "M6.5 9.3h.01M10.2 9.3h.01M13.8 9.3h.01M17.5 9.3h.01M6.5 12.3h.01M10.2 12.3h.01M13.8 12.3h.01" +
                "M17.5 12.3h.01M9 15.5h6"
        )
    }
    val Backspace by lazy {
        glyph("M9 5h9.5a3 3 0 0 1 3 3v8a3 3 0 0 1-3 3H9l-6.5-7zM11.5 9.5l5 5M16.5 9.5l-5 5", isMirrored = true)
    }
    val Return by lazy { glyph("M19.5 6v3.5a3.5 3.5 0 0 1-3.5 3.5H5M9 9l-4 4 4 4", isMirrored = true) }
    val Chosen by lazy { glyph("M3 12a9 9 0 1 0 18 0a9 9 0 1 0-18 0M8 12.3l2.8 2.8L16.2 9.5") }
    val NotChosen by lazy { glyph("M3 12a9 9 0 1 0 18 0a9 9 0 1 0-18 0") }
}

/** @param isMirrored it points somewhere, which is the other way for right-to-left readers */
private fun glyph(path: String, isMirrored: Boolean = false): ImageVector =
    ImageVector.Builder("glyph", 24.dp, 24.dp, 24f, 24f, autoMirror = isMirrored)
        .addPath(
            PathParser().parsePathString(path).toNodes(),
            stroke = SolidColor(Color.Black),
            strokeLineWidth = 1.8f,
            strokeLineCap = StrokeCap.Round,
            strokeLineJoin = StrokeJoin.Round
        )
        .build()
