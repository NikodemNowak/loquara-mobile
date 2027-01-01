package io.loquara.mobile.dictation

import io.loquara.mobile.FakeSpeechCore
import io.loquara.mobile.speech.Part
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.StreamUpdate
import io.loquara.mobile.speech.Transcript
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class TakeTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val core = FakeSpeechCore()
    private val reported = mutableListOf<Triple<List<String>, String, SoundAdvice?>>()
    private val opened = mutableListOf<String?>()
    private val recording by lazy { RecordingFolder(folder.root).create(1) }
    private val take by lazy {
        Take(recording, {
            opened += it
            core.openStream(listOf("en"), emptyList())
        }) { _, phrases, tentative, advice -> reported += Triple(phrases, tentative, advice) }
    }

    @Test
    fun `finished phrases add up and the rest is replaced`() {
        core.updates += StreamUpdate(listOf("One."), "tw", SoundAdvice.TooQuiet)
        core.updates += StreamUpdate(listOf("Two."), "three", null)
        repeat(2) { take.hear() }
        assertEquals(
            listOf(
                Triple(listOf("One."), "tw", SoundAdvice.TooQuiet),
                Triple(listOf("One.", "Two."), "three", null)
            ),
            reported
        )
        take.cancel()
    }

    @Test
    fun `takes no more sound than the recognition can`() {
        recording.append(ShortArray(100_000))
        core.updates += List(5) { StreamUpdate(emptyList(), "", null, waiting = 6f - it / 10f) }
        core.updates += StreamUpdate(emptyList(), "", null, waiting = 5f)
        take.hear()
        assertEquals(emptyList<StreamUpdate>(), core.updates)
        assertEquals("one piece, however often it was asked", 1_600, core.heardSamples)
    }

    @Test
    fun `follows the recording until its end`() {
        core.transcript = Transcript("Hello.", "en")
        take.start()
        repeat(50) {
            recording.append(ShortArray(1_000))
            Thread.sleep(1)
        }
        assertEquals(Transcript("Hello.", "en"), take.finish())
        assertEquals(50_000, core.heardSamples)
        assertEquals(0, core.openStreams)
    }

    @Test
    fun `parts are not repeated in the whole text`() {
        recording.append(ShortArray(4_000))
        core.updates += StreamUpdate(listOf("One."), "tw", null, parts = listOf(Part("One.", "en", 1_000)))
        // A stream gives back all that it heard.
        core.transcript = Transcript("One.\n\nTwo.", "en")
        assertEquals("One.\n\nTwo.", take.finish().text)
        assertEquals(listOf(Part("One.", "en", 1_000)), recording.parts)
    }

    @Test
    fun `goes on after the last part when the recognition fails`() {
        recording.append(ShortArray(4_000))
        core.updates += StreamUpdate(listOf("One."), "tw", null, parts = listOf(Part("One.", "en", 1_000)))
        take.hear()
        take.hear()
        core.recognitionFails = true
        assertThrows(IllegalStateException::class.java) { take.finish() }
        core.recognitionFails = false
        core.transcript = Transcript("Two.", "en")
        core.heardSamples = 0
        assertEquals("One.\n\nTwo.", take.finish().text)
        assertEquals(3_000, core.heardSamples)
        assertEquals("en", opened.last())
        assertEquals(0, core.openStreams)
    }
}
