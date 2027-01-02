package io.loquara.mobile.settings

import android.util.AtomicFile
import android.util.Log
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Small enough to read at start and to write on every change.
 *
 * @param writer runs one write after the other off the caller's thread, which may be the screen's
 */
class SettingsStore(file: File, private val writer: CoroutineScope? = null) {
    private val file = AtomicFile(file)
    private val current = MutableStateFlow(read())
    val settings: StateFlow<Settings> = current.asStateFlow()

    @Synchronized
    fun update(change: (Settings) -> Settings) {
        val next = change(current.value)
        if (next == current.value) return
        current.value = next
        if (writer == null) write() else writer.launch { write() }
    }

    private fun write() {
        val next = current.value
        try {
            val out = file.startWrite()
            try {
                out.write(next.toJson().toByteArray())
                file.finishWrite(out)
            } catch (e: IOException) {
                file.failWrite(out)
                throw e
            }
        } catch (e: IOException) {
            // Still applies until the app restarts.
            Log.e("Loquara", "Settings could not be saved", e)
        }
    }

    private fun read(): Settings =
        runCatching { Settings.fromJson(file.readFully().decodeToString()) }.getOrDefault(Settings())
}
