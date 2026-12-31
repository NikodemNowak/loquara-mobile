package io.loquara.mobile.ui.light

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WaveMotionTest {
    private var now = 1_000_000_000L

    private fun WaveMotion.run(seconds: Float, level: Float, isOn: Boolean) = repeat((seconds * 120).toInt()) {
        now += 1_000_000_000L / 120
        advance(now, level, isOn)
    }

    @Test
    fun `opens, follows the voice from the newest to the oldest, and closes`() {
        val motion = WaveMotion()
        motion.run(1f, level = 0f, isOn = true)
        assertEquals(1f, motion.open)
        assertTrue(motion.loudness.all { it == 0.05f })

        motion.run(0.3f, level = 0.7f, isOn = true)
        assertTrue(motion.loudness.first() > 0.7f)
        assertEquals(0.05f, motion.loudness.last())

        motion.run(1f, level = 0.7f, isOn = false)
        assertTrue(motion.isClosed)
        assertEquals(0f, motion.open)
    }

    @Test
    fun `a quiet room is not a voice`() {
        assertEquals(0f, WaveMotion.shown(0.1f))
        assertEquals(1.1f, WaveMotion.shown(1f))
    }
}
