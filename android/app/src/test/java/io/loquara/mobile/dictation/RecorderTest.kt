package io.loquara.mobile.dictation

import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class RecorderTest {
    private class FakeSource(private val onRead: (ShortArray) -> Int) : AudioSource {
        @Volatile
        var closed = false

        @Volatile
        override var isSilenced = false

        override fun read(buffer: ShortArray) = onRead(buffer)

        override fun close() {
            closed = true
        }
    }

    private class Log : Recorder.Listener {
        val events = CopyOnWriteArrayList<Any?>()

        @Volatile
        var sounds = 0

        override fun onSound(samples: ShortArray) {
            sounds++
        }

        override fun onPause(isPaused: Boolean, isAwake: Boolean) {
            events += if (isPaused) "paused, awake: $isAwake" else "on"
        }

        override fun onRoom(minutes: Int?) = Unit

        override fun onEnd(end: Recorder.End) {
            events += end
        }
    }

    @get:Rule
    val folder = TemporaryFolder()

    private val recording by lazy { RecordingFolder(folder.root).create(1) }
    private val log = Log()

    private fun record(source: AudioSource, reopen: () -> AudioSource = { error("no microphone") }) =
        Recorder(source, reopen, recording, { 100 }, log).apply { start() }

    private fun loud(source: (Int) -> Int = { 100 }): FakeSource {
        var reads = 0
        return FakeSource { buffer ->
            buffer.fill(Short.MIN_VALUE)
            Thread.sleep(1)
            source(reads++)
        }
    }

    private fun waitUntil(condition: () -> Boolean) {
        val end = System.nanoTime() + 10_000_000_000
        while (!condition()) {
            assertTrue("Timed out: ${log.events}", System.nanoTime() < end)
            Thread.sleep(2)
        }
    }

    @Test
    fun `keeps what was recorded and releases the microphone`() {
        val source = loud()
        val recorder = record(source)
        waitUntil { log.sounds >= 3 }
        recorder.halt()
        val samples = ShortArray(recording.size.toInt())
        assertTrue(samples.size >= 300 && samples.size % 100 == 0)
        recording.read(0, samples)
        assertTrue(samples.all { it == Short.MIN_VALUE })
        assertTrue(source.closed)
        assertEquals(emptyList<Any>(), log.events)
    }

    @Test
    fun `reports a broken microphone`() {
        val source = loud { -6 }
        record(source)
        waitUntil { log.events.isNotEmpty() }
        assertEquals(listOf(Recorder.End.SourceFailed), log.events)
        assertTrue(source.closed)
    }

    @Test
    fun `goes on when the microphone is back`() {
        val first = loud { if (it < 3) 100 else -6 }
        var tries = 0
        val recorder = record(first) { if (++tries < 3) error("busy") else loud() }
        waitUntil { log.sounds >= 6 }
        assertTrue(first.closed)
        assertEquals(listOf("paused, awake: true", "on"), log.events)
        recorder.halt()
        val silence = ShortArray(Dictation.SAMPLE_RATE)
        recording.read(300, silence)
        assertTrue("a second of silence stands for the pause", silence.all { it == 0.toShort() })
    }

    @Test
    fun `records nothing while another app has the microphone`() {
        val source = loud()
        val recorder = record(source)
        waitUntil { log.sounds >= 3 }
        source.isSilenced = true
        waitUntil { log.events.isNotEmpty() }
        val size = recording.size
        Thread.sleep(50)
        assertEquals(size, recording.size)
        source.isSilenced = false
        waitUntil { log.events.size == 2 }
        assertEquals(listOf("paused, awake: false", "on"), log.events)
        recorder.halt()
        assertFalse(recording.size == size)
    }

    @Test
    fun `ends at the limit`() {
        // Six hours, but a second.
        folder.root.mkdirs()
        java.io.RandomAccessFile(folder.root.resolve("5.pcm"), "rw").use {
            it.setLength(2L * Dictation.SAMPLE_RATE * (Recorder.MAX_HOURS * 3600 - 1))
        }
        val long = RecordingFolder(folder.root).takeLeftover(0) { true }!!
        Recorder(loud { 512 }, { error("not needed") }, long, { 100 }, log).start()
        waitUntil { log.events.isNotEmpty() }
        assertEquals(listOf(Recorder.End.LimitReached), log.events)
        assertEquals(Recorder.MAX_HOURS * 3600L, long.durationMs / 1000)
    }

    @Test
    fun `loudness goes from silence to full scale`() {
        assertEquals(0f, Recorder.loudness(ShortArray(10)))
        assertEquals(1f, Recorder.loudness(ShortArray(10) { Short.MIN_VALUE }))
        assertEquals(0f, Recorder.loudness(ShortArray(0)))
    }

    @Test
    fun `levels stay few however long it gets`() {
        val levels = Levels()
        repeat(1_000_000) { levels.add(if (it == 700_000) 1f else 0.25f) }
        val all = levels.toList()
        assertTrue(all.size in Levels.MOST / 2..Levels.MOST)
        assertEquals("the loudest is where it was", 0.7f, all.indexOf(1f).toFloat() / all.size, 0.01f)
        assertEquals(1, all.count { it == 1f })
    }
}
