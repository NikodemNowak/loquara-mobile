package io.loquara.mobile.ui

import io.loquara.mobile.dictation.DictationState
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.notes.Note
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Test

class SpokenTest {
    private val spoken = Spoken()
    private val recording = DictationState(Phase.Recording, startedAt = 5)

    @Test
    fun `words stay until the note replaces them, and go with the next dictation`() {
        spoken.follow(recording.copy(phrases = listOf("One."), tentative = "two"))
        val first = spoken.session
        assertEquals(listOf("One.", "two"), first.phrases)
        spoken.follow(recording.copy(phase = Phase.Transcribing))
        assertEquals(listOf("One.", "two"), first.phrases)

        val finished = DictationState(lastNote = Note(7, "One. Two.", 0))
        spoken.follow(finished)
        assertEquals(listOf("One. Two."), first.phrases)
        assertEquals(7L, first.note)

        // The same news again must not bring them back.
        spoken.clear()
        spoken.follow(finished)
        assertNull(spoken.session.note)

        spoken.follow(recording.copy(startedAt = 9))
        assertNotSame(first, spoken.session)
        assertEquals(emptyList<String>(), spoken.session.phrases)
    }

    @Test
    fun `nothing stays of a discarded dictation`() {
        spoken.follow(recording.copy(tentative = "never mind"))
        spoken.follow(DictationState())
        assertEquals(emptyList<String>(), spoken.session.phrases)
    }
}
