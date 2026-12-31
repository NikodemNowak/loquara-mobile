package io.loquara.mobile.dictation

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class RecorderTest {
    private class FakeSource(private val onRead: (ShortArray) -> Int) : AudioSource {
        var closed = false

        override fun read(buffer: ShortArray) = onRead(buffer)

        override fun close() {
            closed = true
        }
    }

    @Test
    fun `returns what was recorded and releases the microphone`() {
        val enough = CountDownLatch(3)
        val source = FakeSource { buffer ->
            buffer.fill(Short.MIN_VALUE)
            enough.countDown()
            Thread.sleep(1)
            100
        }
        val recorder = Recorder(source, onSound = {}, onEnd = { _, _ -> }).apply { start() }
        assertTrue(enough.await(5, TimeUnit.SECONDS))
        val samples = recorder.stop()
        assertTrue(samples.size >= 200 && samples.size % 100 == 0)
        assertTrue(samples.all { it == -1f })
        assertTrue(source.closed)
    }

    @Test
    fun `reports a broken microphone`() {
        val ended = CountDownLatch(1)
        var end: Recorder.End? = null
        val source = FakeSource { -6 }
        Recorder(source, onSound = {}) { _, reason ->
            end = reason
            ended.countDown()
        }.start()
        assertTrue(ended.await(5, TimeUnit.SECONDS))
        assertEquals(Recorder.End.SourceFailed, end)
        assertTrue(source.closed)
    }

    @Test
    fun `loudness goes from silence to full scale`() {
        assertEquals(0f, Recorder.loudness(ShortArray(10)))
        assertEquals(1f, Recorder.loudness(ShortArray(10) { Short.MIN_VALUE }))
        assertEquals(0f, Recorder.loudness(ShortArray(0)))
    }
}
