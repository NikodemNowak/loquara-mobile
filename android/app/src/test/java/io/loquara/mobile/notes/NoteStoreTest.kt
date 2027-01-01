package io.loquara.mobile.notes

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class NoteStoreTest {
    private val stores = mutableListOf<NoteStore>()

    private fun open() =
        NoteStore(ApplicationProvider.getApplicationContext<Context>(), CoroutineScope(UnconfinedTestDispatcher()))
            .also(stores::add)

    @After
    fun close() = stores.forEach(NoteStore::close)

    @Test
    fun `notes survive a restart, newest first`() {
        val store = open()
        val first = store.add(Note(0, "first", 1, 1500, "pl", VoiceTrace(byteArrayOf(0, 100))))
        val second = store.add(Note(0, "second", 2))
        store.setText(first.id, "changed")
        assertEquals(listOf(second, first.copy(text = "changed")), store.notes.value)
        assertEquals(store.notes.value, open().notes.value)
    }

    @Test
    fun `a deleted note can be restored in its place`() {
        val store = open()
        val notes = listOf(1L, 2L, 3L).map { store.add(Note(0, "note $it", it)) }
        store.delete(notes[1].id)
        assertEquals(listOf(notes[2], notes[0]), open().notes.value)
        store.restore(notes[1])
        assertEquals(notes.reversed(), store.notes.value)
        assertEquals(notes.reversed(), open().notes.value)
        store.deleteAll()
        assertEquals(emptyList<Note>(), open().notes.value)
    }

    @Test
    fun `a change that cannot be saved does not end the app`() {
        val failures = mutableListOf<Throwable>()
        val scope = CoroutineScope(UnconfinedTestDispatcher() + CoroutineExceptionHandler { _, e -> failures += e })
        val context = ApplicationProvider.getApplicationContext<Context>()
        val store = NoteStore(context, scope).also(stores::add)
        val note = store.add(Note(0, "first", 1))
        // Stands in for a disk without room.
        context.openOrCreateDatabase("notes.db", Context.MODE_PRIVATE, null).use { it.execSQL("DROP TABLE notes") }
        store.setText(note.id, "changed")
        assertEquals(listOf("changed"), store.notes.value?.map { it.text })
        assertEquals(emptyList<Throwable>(), failures)
    }

    @Test
    fun `a full disk keeps no notes that were all deleted, and hides none that are still there`() {
        val store = open()
        val note = store.add(Note(id = 0, text = "a", createdAt = 1))
        store.close()
        val context = ApplicationProvider.getApplicationContext<Context>()
        val file = context.getDatabasePath("notes.db").path
        SQLiteDatabase.openDatabase(file, null, SQLiteDatabase.OPEN_READWRITE).use {
            for (change in listOf("DELETE", "UPDATE")) {
                it.execSQL("CREATE TRIGGER f$change BEFORE $change ON notes BEGIN SELECT RAISE(FAIL, 'full'); END")
            }
        }
        val full = open()
        full.delete(note.id)
        assertEquals("it is still there", listOf(note), full.notes.value)
        full.setText(note.id, "typed")
        assertEquals("what was typed stays", "typed", full.notes.value?.single()?.text)
        full.deleteAll()
        assertEquals(emptyList<Note>(), full.notes.value)
        assertEquals(emptyList<Note>(), open().notes.value)
    }
}
