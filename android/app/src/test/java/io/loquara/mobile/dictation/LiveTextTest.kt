package io.loquara.mobile.dictation

import io.loquara.mobile.FakeSpeechCore
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.StreamUpdate
import io.loquara.mobile.speech.Transcript
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class LiveTextTest {
    private val core = FakeSpeechCore()
    private val reported = mutableListOf<Triple<List<String>, String, SoundAdvice?>>()
    private val live = LiveText({ core.openStream(listOf("en"), emptyList()) }) { _, phrases, tentative, advice ->
        reported += Triple(phrases, tentative, advice)
    }

    @Test
    fun `finished phrases add up and the rest is replaced`() {
        core.updates += StreamUpdate(listOf("One."), "tw", SoundAdvice.TooQuiet)
        core.updates += StreamUpdate(listOf("Two."), "three", null)
        repeat(2) { live.hear(ShortArray(4)) }
        assertEquals(
            listOf(
                Triple(listOf("One."), "tw", SoundAdvice.TooQuiet),
                Triple(listOf("One.", "Two."), "three", null)
            ),
            reported
        )
        live.close()
        assertEquals(0, core.openStreams)
    }

    @Test
    fun `knows the whole text unless it failed`() {
        core.transcript = Transcript("One. Two.", "en")
        live.hear(ShortArray(4))
        assertEquals(core.transcript, live.finish())
        assertEquals(0, core.openStreams)
        assertNull("only once", live.finish())
        val broken = LiveText({ core.openStream(listOf("en"), emptyList()) }) { _, _, _, _ -> }
        broken.hear(ShortArray(4))
        core.recognitionFails = true
        assertNull(broken.finish())
        assertEquals(0, core.openStreams)
    }

    @Test
    fun `a failure ends only the preview`() {
        core.recognitionFails = true
        repeat(2) { live.hear(ShortArray(4)) }
        assertEquals(0, reported.size)
        assertEquals(0, core.openStreams)
    }
}
