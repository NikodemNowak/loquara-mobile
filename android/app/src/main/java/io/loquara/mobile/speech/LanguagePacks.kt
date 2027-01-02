package io.loquara.mobile.speech

import io.loquara.mobile.settings.Settings
import io.loquara.mobile.settings.SettingsStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

sealed interface Download {
    data object Waiting : Download

    data class Running(val done: Long, val total: Long) : Download {
        val fraction get() = if (total > 0) (done.toFloat() / total).coerceIn(0f, 1f) else 0f
    }

    data class Failed(val failure: DownloadFailure) : Download
}

/** @property installed null until the packs on disk are checked */
data class PacksState(
    val installed: Set<String>? = null,
    val downloads: Map<String, Download> = emptyMap()
)

/**
 * Keeps the downloaded packs in line with the languages the user picked: people choose languages
 * and never see packs. [scope] must run blocking work off the main thread.
 */
class LanguagePacks(
    private val core: SpeechCore,
    private val settings: SettingsStore,
    private val scope: CoroutineScope
) {
    val catalogue: Catalogue = core.catalogue()

    private val current = MutableStateFlow(PacksState())
    val state: StateFlow<PacksState> = current.asStateFlow()

    /** One download at a time; the others wait in line. */
    private val line = Mutex()

    /** The languages to recognize now, without those still downloading. */
    fun usableLanguages(): List<String> {
        val installed = current.value.installed ?: refresh()
        return settings.settings.value.activeLanguages.filter { catalogue.isReady(it, installed) }
    }

    /** The download that will bring the language, if there is one. */
    fun downloadOf(code: String, state: PacksState = current.value): Download? = catalogue.packs
        .firstOrNull { it.key in state.downloads && code in it.languages }
        ?.let { state.downloads[it.key] }

    fun add(codes: List<String>) {
        settings.update { codes.fold(it) { settings, code -> settings.withLanguage(code) } }
        downloadMissing()
    }

    /** Removed, but its files stay until [forgetRemoved], so that it can be taken back. */
    @Volatile
    private var held: String? = null

    /** [remove] that [restore] can take back. Whatever was held before is gone for good. */
    fun removeForNow(code: String) {
        held = code
        remove(code)
    }

    /** Takes back [removeForNow]. [before] are the settings as they were then. */
    fun restore(code: String, before: Settings) {
        held = null
        settings.update { it.withRestored(code, before) }
        downloadMissing()
    }

    fun forgetRemoved() {
        held = null
        cleanUp()
    }

    fun remove(code: String) {
        settings.update { it.withoutLanguage(code) }
        val wanted = settings.settings.value.languages
        // Dropping a download from the list also cancels it, see download().
        current.update { state ->
            state.copy(downloads = state.downloads.filterKeys { catalogue.isUsed(it, wanted) })
        }
        cleanUp()
    }

    /** Deletes what no language needs any more. */
    fun cleanUp() {
        scope.launch {
            line.withLock {
                val needed = settings.settings.value.languages + listOfNotNull(held)
                catalogue.unusedPacks(needed, core.installedPacks()).forEach(core::remove)
                refresh()
            }
        }
    }

    /** Also continues failed or interrupted downloads. */
    fun downloadMissing() {
        scope.launch {
            val installed = current.value.installed ?: refresh()
            val missing = catalogue.missingPacks(settings.settings.value.languages, installed)
            missing.filter(::enqueue).forEach { pack -> line.withLock { download(pack) } }
        }
    }

    /** Goes on with what a lost connection stopped. */
    fun onConnected() {
        if (Download.Failed(DownloadFailure.Network) in current.value.downloads.values) downloadMissing()
    }

    /** False when the download is already waiting or running. */
    private fun enqueue(pack: String): Boolean {
        while (true) {
            val state = current.value
            val existing = state.downloads[pack]
            if (existing != null && existing !is Download.Failed) return false
            val next = state.copy(downloads = state.downloads + (pack to Download.Waiting))
            if (current.compareAndSet(state, next)) return true
        }
    }

    private fun download(pack: String) {
        // Removed from the list while waiting in line.
        if (pack !in current.value.downloads) return
        var percent = -1L
        try {
            core.download(pack) { done, total ->
                val now = if (total > 0) done * 100 / total else 0
                if (now != percent) {
                    percent = now
                    report(pack, Download.Running(done, total))
                }
                pack in current.value.downloads
            }
            val installed = core.installedPacks()
            current.update { PacksState(installed, it.downloads - pack) }
        } catch (e: DownloadException) {
            if (e.failure == DownloadFailure.Cancelled) {
                current.update { it.copy(downloads = it.downloads - pack) }
            } else {
                report(pack, Download.Failed(e.failure))
            }
        }
    }

    /** Ignored once the user removed the language. */
    private fun report(pack: String, download: Download) = current.update {
        if (pack in it.downloads) it.copy(downloads = it.downloads + (pack to download)) else it
    }

    private fun refresh(): Set<String> {
        val installed = core.installedPacks()
        current.update { it.copy(installed = installed) }
        return installed
    }
}
