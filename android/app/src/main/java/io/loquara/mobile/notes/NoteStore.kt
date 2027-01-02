package io.loquara.mobile.notes

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteException
import android.database.sqlite.SQLiteOpenHelper
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** Notes in a private database, newest first. [scope] must not run on the main thread. */
class NoteStore(
    private val context: Context,
    private val scope: CoroutineScope,
    private val name: String? = "notes.db"
) : AutoCloseable {
    private val database = Database(context, name)
    private val current = MutableStateFlow<List<Note>?>(null)

    /** Null until loaded. */
    val notes: StateFlow<List<Note>?> = current.asStateFlow()

    init {
        scope.launch { ensureLoaded() }
    }

    /** Blocks. Returns the saved note with its id. */
    @Synchronized
    fun add(note: Note): Note {
        ensureLoaded()
        val id = database.writableDatabase.insertOrThrow(TABLE, null, note.toValues())
        return note.copy(id = id).also { saved ->
            // One that was cut off may come after others that are newer.
            current.update { notes -> (listOf(saved) + notes.orEmpty()).sortedByDescending { it.createdAt } }
        }
    }

    /** Blocks. */
    @Synchronized
    fun find(id: Long): Note? {
        ensureLoaded()
        return current.value?.find { it.id == id }
    }

    fun setText(id: Long, text: String) = change(
        { notes -> notes.map { if (it.id == id) it.copy(text = text) else it } },
        { update(TABLE, ContentValues().apply { put("text", text) }, "id = ?", arrayOf("$id")) }
    )

    fun correct(id: Long, text: String, language: String) = change(
        { notes -> notes.map { if (it.id == id) it.copy(text = text, language = language) else it } },
        {
            update(
                TABLE,
                ContentValues().apply {
                    put("text", text)
                    put("language", language)
                },
                "id = ?",
                arrayOf("$id")
            )
        }
    )

    fun delete(id: Long) = change(
        { notes -> notes.filterNot { it.id == id } },
        { delete(TABLE, "id = ?", arrayOf("$id")) }
    )

    /** Puts a deleted note back. */
    fun restore(note: Note) = change(
        { notes -> (notes + note).sortedByDescending { it.createdAt } },
        { insertOrThrow(TABLE, null, note.toValues().apply { put("id", note.id) }) }
    )

    fun deleteAll() = change({ emptyList() }) {
        try {
            delete(TABLE, null, null)
        } catch (e: SQLiteException) {
            // A full disk must not keep what the user deleted. This needs no room.
            Log.w("Loquara", "The notes are deleted with their file", e)
            database.close()
            if (name == null || !context.deleteDatabase(name)) throw e
        }
    }

    /** The screen changes at once, the database follows in order. */
    private fun change(inMemory: (List<Note>) -> List<Note>, onDisk: SQLiteDatabase.() -> Unit) {
        current.update { it?.let(inMemory) }
        scope.launch {
            synchronized(this@NoteStore) {
                try {
                    database.writableDatabase.onDisk()
                } catch (e: SQLiteException) {
                    // Such as a full disk.
                    Log.e("Loquara", "A change to the notes is not saved", e)
                    showUndeleted()
                }
            }
        }
    }

    /** The screen must not claim that a note is gone when it is not. What was typed stays on it. */
    private fun showUndeleted() {
        val saved = try {
            load()
        } catch (e: SQLiteException) {
            Log.e("Loquara", "The notes cannot be read", e)
            return
        }
        current.update { shown ->
            val ids = shown.orEmpty().mapTo(HashSet()) { it.id }
            (shown.orEmpty() + saved.filterNot { it.id in ids }).sortedByDescending { it.createdAt }
        }
    }

    @Synchronized
    override fun close() = database.close()

    @Synchronized
    private fun ensureLoaded() {
        if (current.value == null) current.value = load()
    }

    private fun load(): List<Note> {
        val loaded = mutableListOf<Note>()
        database.readableDatabase.query(TABLE, null, null, null, null, null, "created_at DESC, id DESC").use { row ->
            while (row.moveToNext()) {
                loaded += Note(
                    id = row.getLong(row.getColumnIndexOrThrow("id")),
                    text = row.getString(row.getColumnIndexOrThrow("text")),
                    createdAt = row.getLong(row.getColumnIndexOrThrow("created_at")),
                    durationMs = row.getLong(row.getColumnIndexOrThrow("duration_ms")),
                    language = row.getString(row.getColumnIndexOrThrow("language")),
                    trace = VoiceTrace(row.getBlob(row.getColumnIndexOrThrow("trace")))
                )
            }
        }
        return loaded
    }

    private fun Note.toValues() = ContentValues().apply {
        put("text", text)
        put("created_at", createdAt)
        put("duration_ms", durationMs)
        put("language", language)
        put("trace", trace.bars)
    }

    private class Database(context: Context, name: String?) : SQLiteOpenHelper(context, name, null, 1) {
        override fun onCreate(db: SQLiteDatabase) = db.execSQL(
            """CREATE TABLE $TABLE (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                text TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                duration_ms INTEGER NOT NULL,
                language TEXT NOT NULL,
                trace BLOB NOT NULL
            )"""
        )

        override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit
    }

    private companion object {
        const val TABLE = "notes"
    }
}
