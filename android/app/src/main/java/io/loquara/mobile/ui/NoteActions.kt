package io.loquara.mobile.ui

import android.content.Context
import android.content.Intent
import android.widget.Toast
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.notes.Note

/** What can be done with a note, from the list or from its own screen. */
@Stable
class NoteActions(private val app: LoquaraApp, private val context: Context) {
    /** Can still be restored. */
    var deleted by mutableStateOf<Note?>(null)
        private set

    /** Returns whether it worked. */
    fun copy(note: Note): Boolean {
        val isShort = LoquaraApp.fits(note.text)
        if (isShort) app.copy(note.text) else explain()
        return isShort
    }

    private fun explain() = Toast.makeText(context, R.string.notes_too_long, Toast.LENGTH_LONG).show()

    fun share(note: Note) {
        if (!LoquaraApp.fits(note.text)) return explain()
        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, note.text)
        context.startActivity(Intent.createChooser(send, null))
    }

    fun delete(note: Note) {
        app.dictation.pending.forget(note.id)
        app.notes.delete(note.id)
        deleted = note
    }

    fun restore() {
        deleted?.let(app.notes::restore)
        deleted = null
    }

    fun forgetDeleted() {
        deleted = null
    }
}
