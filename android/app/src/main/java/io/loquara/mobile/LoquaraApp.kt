package io.loquara.mobile

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.PersistableBundle
import io.loquara.mobile.dictation.Dictation
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.OfferNotification
import io.loquara.mobile.dictation.OfferStep
import io.loquara.mobile.dictation.OfferSurface
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.dictation.RecordingFolder
import io.loquara.mobile.ime.KeyboardMemory
import io.loquara.mobile.introduction.Introduction
import io.loquara.mobile.introduction.Step
import io.loquara.mobile.introduction.watchConnection
import io.loquara.mobile.notes.NoteStore
import io.loquara.mobile.settings.SettingsStore
import io.loquara.mobile.speech.LanguagePacks
import io.loquara.mobile.speech.LoquaraCore
import io.loquara.mobile.speech.SpeechCore
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** Holds what the screen, the keyboard, the tile and the service share. */
open class LoquaraApp : Application() {
    private val background = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    protected open fun createCore(): SpeechCore = LoquaraCore(File(filesDir, "packs"))

    private val core by lazy(::createCore)
    val settings by lazy {
        // One thread, so that the newest settings are the ones that stay.
        SettingsStore(
            File(filesDir, "settings.json"),
            CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1))
        )
    }

    /** One thread, so changes reach the database in order. */
    val notes by lazy { NoteStore(this, CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1))) }
    val packs by lazy { LanguagePacks(core, settings, background) }
    private val recordings by lazy { RecordingFolder(File(filesDir, "recordings")) }
    val dictation by lazy {
        // The introduction copies the text when it is over.
        Dictation(
            core,
            packs,
            settings,
            notes,
            recordings,
            { if (introduction.step != Step.Trial) copyByItself(it) },
            background,
            isOnMobileData = ::isOnMobileData
        )
    }
    val introduction by lazy {
        Introduction(settings, getSharedPreferences("introduction", MODE_PRIVATE)) { step ->
            when (step) {
                Step.Microphone -> !DictationService.hasPermission(this)
                // Older phones cannot offer it.
                Step.Tile -> Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
                else -> true
            }
        }
    }

    /** The keyboard to go back to from the voice keyboard. */
    val keyboards by lazy { KeyboardMemory(this) }

    override fun onCreate() {
        super.onCreate()
        keyboards.watch()
        // These read from the disk, for which no screen should wait.
        listOf(introduction, dictation)
        // Also continues downloads that were interrupted when the app was closed.
        packs.downloadMissing()
        // The app may have been closed while a removed language could still be taken back.
        packs.cleanUp()
        watchConnection(this) { packs.onConnected() }
        background.launch { packs.state.collect { dictation.onPacksChanged(it) } }
        background.launch { dictation.resume() }
        // An accepted job waits until nobody dictates.
        background.launch {
            dictation.state.map { it.phase }.distinctUntilChanged().collect { dictation.advance() }
        }
        background.launch {
            var showingNotificationOffer = false
            dictation.state
                // While the user dictates, that notification belongs to the dictation.
                .map {
                    it.offer?.takeIf { offer -> offer.surface == OfferSurface.Notification && it.phase == Phase.Idle }
                }
                .distinctUntilChanged()
                .collect { offer ->
                    if (offer != null) {
                        showingNotificationOffer = true
                        OfferNotification.show(this@LoquaraApp, offer)
                    } else if (showingNotificationOffer) {
                        showingNotificationOffer = false
                        if (dictation.state.value.phase == Phase.Idle) OfferNotification.cancel(this@LoquaraApp)
                    }
                }
        }
    }

    /** Finishes what was being dictated when the app was cut off. */
    fun rescue() {
        background.launch { dictation.rescue() }
    }

    fun copy(text: String) {
        if (fits(text)) clipboard.setPrimaryClip(ClipData.newPlainText("Loquara", text))
    }

    /** Nobody asked for this copy, so Android does not show the words on the screen, and keyboards do not keep them. */
    fun copyByItself(text: String) {
        val clip = ClipData.newPlainText("Loquara", text)
        clip.description.extras = PersistableBundle().apply { putBoolean(IS_SENSITIVE, true) }
        clipboard.setPrimaryClip(clip)
    }

    private fun isOnMobileData(): Boolean {
        val connectivity = getSystemService(ConnectivityManager::class.java)
        return connectivity.getNetworkCapabilities(connectivity.activeNetwork)
            ?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
    }

    private val clipboard get() = getSystemService(ClipboardManager::class.java)

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        // The model takes tens of megabytes and loads again in a fraction of a second.
        val state = dictation.state.value
        val isBusy = state.phase != Phase.Idle || state.isRescuing || state.offer?.step == OfferStep.Reading
        if (level >= TRIM_MEMORY_BACKGROUND && !isBusy) {
            background.launch { core.unload() }
        }
    }

    companion object {
        /** ClipDescription.EXTRA_IS_SENSITIVE, which has a name only since Android 13. */
        private const val IS_SENSITIVE = "android.content.extra.IS_SENSITIVE"

        /** Android passes no more than a megabyte from app to app, which is about four hours of speech. */
        private const val MOST_PASSED = 250_000

        /** Whether the [text] can be copied or shared. */
        fun fits(text: String) = text.length <= MOST_PASSED
    }
}

val Context.app: LoquaraApp get() = applicationContext as LoquaraApp
