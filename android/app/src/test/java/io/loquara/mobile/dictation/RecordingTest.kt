package io.loquara.mobile.dictation

import io.loquara.mobile.speech.Part
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class RecordingTest {
    @get:Rule
    val temporary = TemporaryFolder()

    private val folder by lazy { RecordingFolder(temporary.root) }
    private val files get() = temporary.root.list().orEmpty().toList()

    /** The app starts again. */
    private fun leftover() = RecordingFolder(temporary.root).takeLeftover(0) { true }

    @Test
    fun `gives back the sound, also after a crash`() {
        val recording = folder.create(7)
        recording.append(shortArrayOf(1, -2, Short.MIN_VALUE))
        recording.append(shortArrayOf(4, 5))
        val found = leftover()!!
        assertEquals(7L, found.startedAt)
        assertEquals(5L, found.size)
        val all = ShortArray(9)
        assertEquals(4, found.read(1, all))
        assertArrayEquals(shortArrayOf(-2, Short.MIN_VALUE, 4, 5), all.copyOf(4))
        assertEquals(0, found.read(5, all))
        assertEquals("the journal may know of more than the disk got", 0, found.read(50, all))
    }

    @Test
    fun `remembers finished parts, even with half a line at the end`() {
        val first = Part("Zażółć \"gęślą\"\n\njaźń.", "pl", 3)
        val second = Part("Two.", "en", 5)
        folder.create(7).apply {
            append(ShortArray(9))
            add(first)
        }
        temporary.root.resolve("7.journal").appendText("{\"text\": \"Tw")
        val found = leftover()!!
        assertEquals(listOf(first), found.parts)
        found.add(second)
        assertEquals(listOf(first, second), leftover()!!.parts)
    }

    @Test
    fun `waits after vain tries, but not after progress`() {
        val recording = folder.create(7)
        assertTrue(recording.isWorthTrying(100, listOf("pl")))
        recording.onTry(100)
        assertFalse(recording.isWorthTrying(60_100, listOf("pl")))
        assertTrue(recording.isWorthTrying(60_101, listOf("pl")))
        recording.onTry(100_000)
        assertFalse(recording.isWorthTrying(100_000 + DAY, listOf("pl")))
        assertTrue(recording.isWorthTrying(100_001 + DAY, listOf("pl")))
        assertTrue("the clock was set back", recording.isWorthTrying(99_999, listOf("pl")))
        recording.append(ShortArray(1))
        assertFalse(leftover()!!.isWorthTrying(200_000, listOf("pl")))
        recording.forgetTry()
        recording.add(Part("One.", "en", 1))
        assertTrue(leftover()!!.isWorthTrying(200_000, listOf("pl")))
    }

    @Test
    fun `a discarded one does not come back`() {
        val recording = folder.create(7)
        recording.append(ShortArray(4))
        recording.add(Part("One.", "en", 1))
        recording.setDiscarded(true)
        recording.setDiscarded(false)
        assertEquals(4L, leftover()?.size)
        recording.setDiscarded(true)
        assertNull(leftover())
        assertEquals(emptyList<String>(), files)
    }

    @Test
    fun `only those that nobody works with are left over`() {
        val recording = folder.create(7).apply { append(ShortArray(1)) }
        assertNull(folder.takeLeftover(0) { true })
        folder.clear()
        recording.close()
        assertEquals(7L, folder.takeLeftover(0) { true }?.startedAt)
        assertNull(folder.takeLeftover(0) { true })
        folder.create(8).apply { append(ShortArray(1)) }.close()
        folder.create(8).apply { append(ShortArray(1)) }.close()
        folder.clear()
        assertEquals(listOf("7.pcm"), files)
    }

    @Test
    fun `goes on in memory for a while when the disk is full`() {
        // Nothing can be written below a file.
        val blocked = RecordingFolder(temporary.newFile("full")).create(7)
        val second = ShortArray(Dictation.SAMPLE_RATE) { it.toShort() }
        repeat(120) { assertTrue(blocked.append(second)) }
        assertFalse(blocked.append(second))
        assertEquals(120_000L, blocked.durationMs)
        val piece = ShortArray(10)
        assertEquals(10, blocked.read(119L * Dictation.SAMPLE_RATE + 5, piece))
        assertEquals(5, piece[0].toInt())
    }

    @Test
    fun `knows how many minutes fit`() {
        assertEquals(10, RecordingFolder(temporary.root) { 50_000_000L + 10 * 1_920_000 }.minutesLeft)
        assertEquals(0, RecordingFolder(temporary.root) { 49_000_000L }.minutesLeft)
    }

    private companion object {
        const val DAY = 24 * 60 * 60 * 1000L
    }
}
