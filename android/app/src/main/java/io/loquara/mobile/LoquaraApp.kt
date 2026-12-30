package io.loquara.mobile

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import io.loquara.mobile.dictation.Dictation
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.notes.NoteStore
import io.loquara.mobile.settings.SettingsStore
import io.loquara.mobile.speech.LanguagePacks
import io.loquara.mobile.speech.LoquaraCore
import io.loquara.mobile.speech.SpeechCore
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** Holds what the screen, the keyboard, the tile and the service share. */
open class LoquaraApp : Application() {
    private val background = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    protected open fun createCore(): SpeechCore = LoquaraCore(File(filesDir, "packs"))

    private val core by lazy(::createCore)
    val settings by lazy { SettingsStore(File(filesDir, "settings.json")) }

    /** One thread, so changes reach the database in order. */
    val notes by lazy { NoteStore(this, CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1))) }
    val packs by lazy { LanguagePacks(core, settings, background) }
    val dictation by lazy { Dictation(core, packs, settings, notes, ::copy) }

    override fun onCreate() {
        super.onCreate()
        // Also continues downloads that were interrupted when the app was closed.
        packs.downloadMissing()
    }

    fun copy(text: String) =
        getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Loquara", text))

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        // The model takes tens of megabytes and loads again in a fraction of a second.
        if (level >= TRIM_MEMORY_BACKGROUND && dictation.state.value.phase == Phase.Idle) {
            background.launch { core.unload() }
        }
    }
}

val Context.app: LoquaraApp get() = applicationContext as LoquaraApp
