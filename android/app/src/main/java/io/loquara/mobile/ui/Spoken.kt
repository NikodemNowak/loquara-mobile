package io.loquara.mobile.ui

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.loquara.mobile.dictation.DictationState
import io.loquara.mobile.dictation.OfferStep
import io.loquara.mobile.dictation.Phase

/** The words of the last dictation, on top of the notes until the next one begins or the user leaves the app. */
@Stable
class Spoken {
    /** The words of one dictation. The next one gets its own, so that the old words can fade away. */
    @Stable
    class Session(val startedAt: Long = 0) {
        var phrases by mutableStateOf(emptyList<String>())

        /** The note made from them. */
        var note by mutableStateOf<Long?>(null)
    }

    var session by mutableStateOf(Session())
        private set
    private var finished: Long? = null

    fun follow(state: DictationState) {
        val note = state.lastNote
        when {
            state.phase != Phase.Idle -> {
                if (session.startedAt != state.startedAt) session = Session(state.startedAt)
                val words = (state.phrases + state.tentative).filter { it.isNotEmpty() }
                if (words.isNotEmpty()) session.phrases = words
            }

            note != null -> {
                if (note.id != finished) {
                    finished = note.id
                    session.note = note.id
                    // The words are usually there already. Without them, the whole text arrives at once.
                    session.phrases = listOf(note.text)
                }
                val done = state.offer?.step as? OfferStep.Done
                if (done != null && session.note == done.noteId) {
                    session.phrases = listOf(done.text)
                }
            }

            session.phrases.isNotEmpty() -> clear()
        }
    }

    fun clear() {
        session = Session()
    }
}
