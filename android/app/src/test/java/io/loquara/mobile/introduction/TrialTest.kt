package io.loquara.mobile.introduction

import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.dictation.DictationState
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.notes.Note
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.DownloadFailure
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TrialTest {
    private fun trial(
        state: DictationState = DictationState(),
        isReady: Boolean = true,
        hasLanguage: Boolean = true,
        earlierNote: Long? = null
    ) = Trial.of(state, isReady, hasLanguage, earlierNote)

    private fun note(id: Long) = Note(id, "text", 0, 1_000, "en")

    @Test
    fun `waits for the model`() {
        assertEquals(Trial.NoLanguage, trial(isReady = false, hasLanguage = false))
        assertEquals(Trial.Waiting, trial(isReady = false))
        assertEquals(Trial.Ready, trial())
    }

    @Test
    fun `follows the dictation`() {
        assertEquals(Trial.Speaking, trial(DictationState(Phase.Recording)))
        assertEquals(Trial.Writing, trial(DictationState(Phase.Transcribing)))
        assertEquals(Trial.Done, trial(DictationState(lastNote = note(2)), earlierNote = 1))
    }

    @Test
    fun `a note from before does not count`() {
        assertEquals(Trial.Ready, trial(DictationState(lastNote = note(1)), earlierNote = 1))
    }

    @Test
    fun `only a refused microphone needs the settings of the phone`() {
        for (error in DictationError.entries) {
            val expected = if (error == DictationError.MicrophoneDenied) Trial.Refused else Trial.Ready
            assertEquals(expected, trial(DictationState(error = error)))
        }
    }

    @Test
    fun `tells how long a download takes from its speed`() {
        var estimate = WaitEstimate().follow(Download.Running(10, 100), 0)
        assertNull(estimate.seconds)
        // Too early to tell.
        estimate = estimate.follow(Download.Running(20, 100), 1_000)
        assertNull(estimate.seconds)
        estimate = estimate.follow(Download.Running(30, 100), 10_000)
        assertEquals(35.0, estimate.seconds!!, 0.01)
        assertNull(estimate.minutes)
        estimate = estimate.follow(Download.Running(40, 100), 60_000)
        assertEquals(120.0, estimate.seconds!!, 0.01)
        assertEquals(2, estimate.minutes)
    }

    @Test
    fun `measures anew after a failure and for the next file`() {
        val estimate = WaitEstimate()
            .follow(Download.Running(20, 100), 0)
            .follow(Download.Running(50, 100), 5_000)
        assertNull(estimate.follow(Download.Failed(DownloadFailure.Network), 6_000).seconds)
        assertNull(estimate.follow(Download.Running(60, 200), 6_000).seconds)
        assertNull(estimate.follow(Download.Running(10, 100), 6_000).seconds)
    }
}
