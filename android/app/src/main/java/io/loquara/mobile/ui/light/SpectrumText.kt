package io.loquara.mobile.ui.light

import android.graphics.Bitmap
import android.os.Build
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Constraints
import androidx.core.graphics.createBitmap
import io.loquara.mobile.ui.theme.Look
import io.loquara.mobile.ui.theme.Theme
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Text that arrives word by word: sharp at once, with a short trail of split light below it.
 * Words that are there from the beginning, or that replace others, simply stand there.
 */
@Composable
fun SpectrumText(phrases: List<String>, style: TextStyle, modifier: Modifier = Modifier) {
    val text = remember(phrases) { Arrivals.join(phrases) }
    val ends = remember(text) { Arrivals.wordEnds(text) }
    val isCalm = isCalm()
    var known by remember { mutableStateOf(Arrivals().follow(ends.size, null)) }
    val arrivals = remember(known, ends, isCalm) { known.follow(ends.size, if (isCalm) null else Arrivals.UNBORN) }
    val frame = remember { mutableLongStateOf(0) }

    SideEffect { known = arrivals }
    LaunchedEffect(arrivals.isMoving) {
        while (known.isMoving) {
            withFrameNanos { now ->
                known = known.advance(now, LONGEST)
                frame.longValue = now
            }
        }
    }

    if (text.isEmpty()) return
    val look = Theme.look
    val measurer = rememberTextMeasurer(cacheSize = 1)
    BoxWithConstraints(modifier.semantics { this.text = AnnotatedString(text) }) {
        val layout = remember(text, style, look, constraints.maxWidth, LocalDensity.current) {
            measurer.measure(
                text,
                style.copy(color = look.text),
                constraints = Constraints(maxWidth = constraints.maxWidth)
            )
        }
        val painter = remember(look, style, LocalDensity.current) { SpectrumPainter(look) }
        val scene = remember(painter, layout, arrivals) { painter.arrange(layout, arrivals, ends) }
        Spacer(
            Modifier
                .fillMaxWidth()
                .height(with(LocalDensity.current) { layout.size.height.toDp() })
                .drawBehind { painter.draw(this, scene, frame.longValue) }
        )
    }
}

/** Until every row of a group has settled, in nanoseconds. */
private const val LONGEST = 2_800_000_000L
private const val SWEEP = 0.55f
private const val SETTLING = 1f
private const val BETWEEN_ROWS = 0.16f

/** Later rows of a long text only fade in, all together. */
private const val LIT_ROWS = 8

/**
 * The words of one group that share a row. They arrive together.
 *
 * @property letters a picture of them, with [Insets] around it for the light
 * @property left where the picture begins
 */
internal class Piece(
    val text: String,
    val birth: Long?,
    val row: Int,
    val frame: Rect,
    val letters: Bitmap,
    val left: Float,
    val top: Float
)

/** Room around the letters of a [Piece], in em. */
internal object Insets {
    const val SIDE = 0.7f
    const val TOP = 0.3f
    const val BOTTOM = 1.2f
}

/** @property settled the end of the text that simply stands there */
private class Scene(val layout: TextLayoutResult, settled: Int, val pieces: List<Piece>) {
    private val isWhole = settled >= layout.layoutInput.text.length
    private val area = if (isWhole || settled == 0) null else layout.getPathForRange(0, settled)

    fun drawSettled(scope: DrawScope) {
        if (isWhole) scope.drawText(layout) else if (area != null) scope.clipPath(area) { drawText(layout) }
    }
}

private class SpectrumPainter(look: Look) {
    private val shader = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) SpectrumShader(look) else null
    private val strips by lazy(LazyThreadSafetyMode.NONE) { SpectrumStrips(look) }
    private var pieces = emptyList<Piece>()

    /** Breaks the arriving groups into rows, and keeps the pictures of those that stay where they are. */
    fun arrange(layout: TextLayoutResult, arrivals: Arrivals, ends: List<Int>): Scene {
        val text = layout.layoutInput.text.text
        val settledWords = arrivals.groups.takeWhile { it.birth == null }.sumOf { it.words }
        val settled = if (settledWords == 0) 0 else ends[settledWords - 1]
        var words = 0
        pieces = arrivals.groups.flatMap { group ->
            val start = if (words == 0) 0 else ends[words - 1]
            words += group.words
            val end = ends[words - 1]
            if (start < settled) return@flatMap emptyList()
            val first = layout.getLineForOffset(start)
            (first..layout.getLineForOffset(end - 1)).mapNotNull { line ->
                val from = max(start, layout.getLineStart(line))
                val to = min(end, layout.getLineEnd(line))
                if (text.substring(from, to).isBlank()) null else piece(layout, from, to, group.birth, line - first)
            }
        }
        return Scene(layout, settled, pieces)
    }

    private fun piece(layout: TextLayoutResult, from: Int, to: Int, birth: Long?, row: Int): Piece {
        val text = layout.layoutInput.text.text.substring(from, to).trimEnd()
        val frame = layout.getPathForRange(from, from + text.length).getBounds()
        val old = pieces.find { it.text == text && it.frame == frame }
        val em = with(layout.layoutInput.density) { layout.layoutInput.style.fontSize.toPx() }
        val (left, top) = frame.left - em * Insets.SIDE to frame.top - em * Insets.TOP
        val letters = old?.letters ?: createBitmap(
            ceil(frame.width + 2 * em * Insets.SIDE).toInt(),
            ceil(frame.height + em * (Insets.TOP + Insets.BOTTOM)).toInt()
        ).also { bitmap ->
            val canvas = Canvas(bitmap.asImageBitmap())
            canvas.translate(-left, -top)
            // A letter may reach a little into the space beside it.
            val overhang = em * 0.1f
            canvas.clipRect(frame.left - overhang, frame.top, frame.right + overhang, frame.bottom)
            layout.multiParagraph.paint(canvas, Color.White)
        }
        return Piece(text, birth, row, frame, letters, left, top)
    }

    fun draw(scope: DrawScope, scene: Scene, now: Long) {
        scene.drawSettled(scope)
        if (scene.pieces.isEmpty()) return
        val style = scene.layout.layoutInput.style
        val em = with(scope) { style.fontSize.toPx() }
        scope.drawIntoCanvas {
            val canvas = it.nativeCanvas
            // Not by an iterator, which would be a new object for every frame.
            for (index in scene.pieces.indices) {
                val piece = scene.pieces[index]
                val birth = piece.birth ?: continue
                if (birth == Arrivals.UNBORN) continue
                val age = (now - birth) / 1e9f - BETWEEN_ROWS * min(piece.row, LIT_ROWS)
                if (age <= 0) continue
                val sweep = SWEEP * min(1f, piece.frame.width / (em * 10))
                val end = sweep + SETTLING
                if (piece.row >= LIT_ROWS || age >= end) {
                    strips.drawPlain(canvas, piece, if (piece.row >= LIT_ROWS) min(1f, age / 0.3f) else 1f)
                } else if (
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    canvas.isHardwareAccelerated &&
                    shader != null
                ) {
                    shader.draw(canvas, piece, age, em, sweep / max(1f, piece.frame.width), end)
                } else {
                    strips.draw(canvas, piece, age, em, sweep / max(1f, piece.frame.width))
                }
            }
        }
    }
}
