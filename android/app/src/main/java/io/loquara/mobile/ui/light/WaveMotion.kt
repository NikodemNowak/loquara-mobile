package io.loquara.mobile.ui.light

import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/**
 * Turns loudness that comes in steps into something with weight: quick to rise, slow to fall.
 * Everything here is made once and then only changed, because it runs for every frame.
 */
class WaveMotion {
    /** From 0 (nothing) to 1 (the whole line). */
    var open = 0f
        private set

    /** How far the two swings of the line have come, in radians. */
    var slowPhase = 0f
        private set
    var fastPhase = 0f
        private set

    /** Loudness along the line, from [FIRST] to [LAST] seconds ago. */
    val loudness = FloatArray(KNOTS) { QUIETEST }

    val isClosed get() = opened == 0f

    private var last = 0L
    private var time = 0.0
    private var opened = 0f
    private var value = 0f
    private var smooth = 0f
    private val times = LongArray(HISTORY)
    private val levels = FloatArray(HISTORY)
    private var count = 0

    /** Goes on to the frame at [now], in nanoseconds. [level] is how loud the user speaks, from 0 to 1. */
    fun advance(now: Long, level: Float, isOn: Boolean) {
        // After a rest it goes on where it stopped.
        val passed = if (last == 0L) 0f else ((now - last) / NANOS).coerceIn(0f, 0.1f)
        last = now
        time += passed
        slowPhase = (time * 5.2 % (2 * PI)).toFloat()
        fastPhase = (time * 7.1 % (2 * PI)).toFloat()
        opened = (opened + if (isOn) passed / 0.6f else -passed / 0.7f).coerceIn(0f, 1f)
        val left = 1 - opened
        open = if (opened < 0.5f) 4 * opened * opened * opened else 1 - 4 * left * left * left

        val target = if (isOn) shown(level) else 0f
        value += (target - value) * share(if (target > value) 14f else 4.3f, passed)
        smooth += (value - smooth) * share(24f, passed)
        val place = count++ and (HISTORY - 1)
        times[place] = now
        levels[place] = max(QUIETEST, smooth)
        lookBack(now)
    }

    /** One quiet picture, for those who do not want things to move. */
    fun hold(isOn: Boolean) {
        last = 0
        opened = if (isOn) 1f else 0f
        open = opened
        slowPhase = 2.5f
        fastPhase = 1.1f
        loudness.fill(0.5f)
    }

    private fun lookBack(now: Long) {
        var index = count - 1
        val oldest = max(0, count - HISTORY)
        for (knot in 0 until KNOTS) {
            val wanted = now - ((FIRST + (LAST - FIRST) * knot / (KNOTS - 1)) * NANOS).toLong()
            while (index > oldest && times[index and (HISTORY - 1)] > wanted) index--
            val before = index and (HISTORY - 1)
            loudness[knot] = if (times[before] > wanted) {
                QUIETEST
            } else {
                val after = min(index + 1, count - 1) and (HISTORY - 1)
                val between = (times[after] - times[before]).coerceAtLeast(1)
                val part = ((wanted - times[before]).toFloat() / between).coerceAtMost(1f)
                levels[before] + (levels[after] - levels[before]) * part
            }
        }
    }

    companion object {
        const val KNOTS = 16
        const val FIRST = 0.05f
        const val LAST = 0.65f

        private const val QUIETEST = 0.05f
        private const val NANOS = 1e9f

        /** More than a second, even at 240 frames a second. A power of two. */
        private const val HISTORY = 256

        /** Leaves out the noise of a quiet room. */
        fun shown(level: Float) = min(1.1f, max(0f, level - 0.1f) * 1.6f)

        private fun share(speed: Float, passed: Float) = 1 - exp(-speed * passed)
    }
}
