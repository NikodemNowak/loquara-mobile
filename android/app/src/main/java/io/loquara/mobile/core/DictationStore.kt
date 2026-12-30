package io.loquara.mobile.core

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.roundToInt

data class HistoryEntry(
    val id: Long,
    val timestampMs: Long,
    val durationMs: Long,
    val decodeMs: Long,
    val text: String,
)

/**
 * Idempotent utterance packet — prevents the Superwhisper duplicate-paste bug
 * by guaranteeing every completed transcript is committed into an input field
 * at most once.
 */
data class UtterancePacket(
    val id: Long,
    val text: String,
    val consumed: Boolean = false,
    val createdAtMs: Long = System.currentTimeMillis(),
) {
    /** A transcript may only be auto-inserted shortly after it was dictated, never hours later. */
    fun isInsertable(nowMs: Long = System.currentTimeMillis()): Boolean =
        !consumed && (nowMs - createdAtMs) in 0..MAX_INSERT_AGE_MS

    companion object {
        const val MAX_INSERT_AGE_MS = 2 * 60 * 1000L
    }
}

/**
 * Pure-Kotlin, thread-safe queue enforcing at-most-once consumption per utterance ID.
 */
class UtteranceQueue {
    @Volatile
    private var current: UtterancePacket? = null

    @Synchronized
    fun enqueue(id: Long, text: String): UtterancePacket? {
        val clean = text.trim()
        if (clean.isEmpty()) return null
        val packet = UtterancePacket(id = id, text = clean, consumed = false)
        current = packet
        return packet
    }

    @Synchronized
    fun consume(): String? {
        val pending = current ?: return null
        if (pending.consumed) return null
        current = pending.copy(consumed = true)
        return pending.text
    }

    @Synchronized
    fun peek(): UtterancePacket? = current

    @Synchronized
    fun markConsumed(id: Long): Boolean {
        val pending = current ?: return false
        if (pending.id != id || pending.consumed) return false
        current = pending.copy(consumed = true)
        return true
    }

    /** Drops the utterance when its history entry is deleted, so it cannot be inserted later. */
    @Synchronized
    fun remove(id: Long) {
        if (current?.id == id) current = null
    }

    @Synchronized
    fun clear() {
        current = null
    }
}

/**
 * Pure-Kotlin helpers used by both UI and unit tests.
 */
object DictationHelpers {
    val SUPPORTED_LANGUAGES = listOf("pl", "cs", "sk")

    fun normalizeVocabTerm(raw: String): String =
        raw.trim().replace(Regex("\\s+"), " ")

    fun mergeVocabTerms(existing: List<String>, rawTerm: String): List<String> {
        val normalized = normalizeVocabTerm(rawTerm)
        if (normalized.isEmpty()) return existing
        if (existing.any { it.equals(normalized, ignoreCase = true) }) return existing
        return existing + normalized
    }

    fun filterHistory(items: List<HistoryEntry>, query: String): List<HistoryEntry> {
        val q = query.trim()
        if (q.isEmpty()) return items
        return items.filter { it.text.contains(q, ignoreCase = true) }
    }

    fun formatDurationSeconds(durationMs: Long): String {
        val seconds = durationMs.coerceAtLeast(0L) / 1000.0
        return String.format(Locale.US, "%.1f s", seconds)
    }

    fun formatRealtimeMultiplier(durationMs: Long, decodeMs: Long): String? {
        if (durationMs <= 0L || decodeMs <= 0L) return null
        val ratio = (durationMs.toDouble() / decodeMs.toDouble()).roundToInt().coerceAtLeast(1)
        return "${ratio}× RT"
    }
}

data class DictationUiState(
    val isRecording: Boolean = false,
    val isTranscribing: Boolean = false,
    val modelInstalled: Boolean = false,
    val isDownloadingModel: Boolean = false,
    val downloadProgress: Float = 0f,
    val downloadStatus: String? = null,
    val language: String = "pl",
    val level: Float = 0f,
    val lastText: String = "",
    val lastDecodeMs: Long = 0L,
    val lastDurationMs: Long = 0L,
    val error: String? = null,
    val pendingUtterance: UtterancePacket? = null,
    val history: List<HistoryEntry> = emptyList(),
    val vocabulary: List<String> = emptyList(),
)

object DictationStore {
    private val nextId = AtomicLong(System.currentTimeMillis())
    private val storeLock = Any()
    private val isDownloading = AtomicBoolean(false)
    private val utteranceQueue = UtteranceQueue()
    private val _state = MutableStateFlow(DictationUiState())
    val state: StateFlow<DictationUiState> = _state.asStateFlow()

    @Volatile
    private var appContext: Context? = null

    @Volatile
    var engine: LoquaraCore? = null
        private set

    fun init(context: Context) {
        if (appContext != null) return
        synchronized(storeLock) {
            if (appContext != null) return
            val ctx = context.applicationContext
            appContext = ctx
            // Cheap check only: hashing and loading ~40 MiB must not block the main thread.
            val filesPresent = File(modelDir(ctx), LoquaraCore.WEIGHTS_FILE).isFile &&
                File(modelDir(ctx), LoquaraCore.VAD_FILE).isFile
            val lang = loadLanguage(ctx)
            val history = loadHistory(ctx)
            val vocab = loadVocab(ctx)
            val maxExistingId = history.maxOfOrNull { it.id } ?: 0L
            nextId.set(maxOf(System.currentTimeMillis(), maxExistingId))
            _state.update {
                it.copy(
                    modelInstalled = filesPresent,
                    language = lang,
                    history = history,
                    vocabulary = vocab,
                ).withLatestFrom(history)
            }
            if (filesPresent) {
                Thread {
                    val valid = runCatching {
                        LoquaraCore.isInstalled(LoquaraCore.MODEL_KEY, modelDir(ctx).absolutePath)
                    }.getOrDefault(false)
                    if (valid) {
                        ensureEngineLoaded(ctx)
                    } else if (!isDownloading.get()) {
                        _state.update { it.copy(modelInstalled = false) }
                    }
                }.start()
            }
        }
    }

    private fun DictationUiState.withLatestFrom(history: List<HistoryEntry>): DictationUiState {
        val latest = history.firstOrNull()
        return copy(
            lastText = latest?.text.orEmpty(),
            lastDurationMs = latest?.durationMs ?: 0L,
            lastDecodeMs = latest?.decodeMs ?: 0L,
        )
    }

    fun modelDir(context: Context): File = File(context.filesDir, "models/${LoquaraCore.MODEL_KEY}")

    @Synchronized
    fun ensureEngineLoaded(context: Context): LoquaraCore? {
        engine?.let { return it }
        val dir = modelDir(context)
        val asr = File(dir, LoquaraCore.WEIGHTS_FILE)
        val vad = File(dir, LoquaraCore.VAD_FILE)
        if (!asr.isFile || !vad.isFile) return null
        return runCatching {
            LoquaraCore.load(asr.absolutePath, vad.absolutePath, threads = 0).also { engine = it }
        }.onFailure { err ->
            _state.update { it.copy(error = err.message ?: "Nie udało się załadować modelu") }
        }.getOrNull()
    }

    /**
     * Language and vocabulary are applied here, on the decoding thread. Pushing them from the
     * main thread would wait for a running transcription and freeze the UI.
     */
    fun transcribe(engine: LoquaraCore, pcm: FloatArray): String {
        val snapshot = _state.value
        engine.setLanguage(snapshot.language)
        engine.setContext(snapshot.vocabulary)
        return engine.transcribe(pcm, beam = 0)
    }

    fun downloadModel(context: Context, force: Boolean = false) {
        if (!isDownloading.compareAndSet(false, true)) return
        val ctx = context.applicationContext
        _state.update {
            it.copy(
                isDownloadingModel = true,
                downloadProgress = 0f,
                downloadStatus = if (force) "Weryfikacja modelu…" else "Pobieranie TinyASR (~32 MiB)…",
                error = null,
            )
        }
        Thread {
            val dir = modelDir(ctx)
            try {
                runCatching {
                    var lastPercent = -1
                    LoquaraCore.download(LoquaraCore.MODEL_KEY, dir.absolutePath) { downloaded, total ->
                        val percent = if (total > 0L) (downloaded * 100 / total).toInt().coerceIn(0, 100) else 0
                        if (percent != lastPercent) {
                            lastPercent = percent
                            _state.update {
                                it.copy(
                                    downloadProgress = percent / 100f,
                                    downloadStatus = "Pobieranie TinyASR… $percent%",
                                )
                            }
                        }
                    }
                    _state.update { it.copy(downloadProgress = 1f, downloadStatus = "Ładowanie silnika…") }
                    if (force) {
                        synchronized(this) {
                            engine?.close()
                            engine = null
                        }
                    }
                    ensureEngineLoaded(ctx)
                        ?: error("Pliki modelu nie są gotowe po pobraniu")
                }.onSuccess {
                    _state.update {
                        it.copy(
                            isDownloadingModel = false,
                            downloadProgress = 1f,
                            downloadStatus = null,
                            modelInstalled = true,
                            error = null,
                        )
                    }
                }.onFailure { err ->
                    _state.update {
                        it.copy(
                            isDownloadingModel = false,
                            downloadProgress = 0f,
                            downloadStatus = null,
                            error = err.message ?: "Błąd pobierania modelu",
                        )
                    }
                }
            } finally {
                isDownloading.set(false)
            }
        }.start()
    }

    fun setLanguage(context: Context, code: String) {
        val normalized = code.lowercase(Locale.ROOT)
        if (normalized !in DictationHelpers.SUPPORTED_LANGUAGES) return
        synchronized(storeLock) {
            saveLanguage(context, normalized)
            _state.update { it.copy(language = normalized) }
        }
    }

    fun setRecording(recording: Boolean) {
        _state.update {
            it.copy(
                isRecording = recording,
                level = if (recording) it.level else 0f,
                error = null,
            )
        }
    }

    fun setTranscribing(transcribing: Boolean) {
        _state.update { it.copy(isTranscribing = transcribing, level = 0f) }
    }

    fun setLevel(rms: Float) {
        _state.update { it.copy(level = rms.coerceIn(0f, 1f)) }
    }

    fun setError(message: String) {
        _state.update { it.copy(isRecording = false, isTranscribing = false, level = 0f, error = message) }
    }

    fun clearError() {
        _state.update { it.copy(error = null) }
    }

    fun recordResult(context: Context, text: String, durationMs: Long, decodeMs: Long) {
        val clean = text.trim()
        if (clean.isEmpty()) {
            setError("Nie wykryto mowy. Spróbuj ponownie.")
            return
        }
        synchronized(storeLock) {
            val id = nextId.incrementAndGet()
            val entry = HistoryEntry(id, System.currentTimeMillis(), durationMs, decodeMs, clean)
            copyToClipboard(context, clean)
            val packet = utteranceQueue.enqueue(id, clean)
            val updatedHistory = (listOf(entry) + _state.value.history).take(200)
            saveHistory(context, updatedHistory)
            _state.update {
                it.copy(
                    isRecording = false,
                    isTranscribing = false,
                    level = 0f,
                    lastText = clean,
                    lastDurationMs = durationMs,
                    lastDecodeMs = decodeMs,
                    pendingUtterance = packet,
                    history = updatedHistory,
                    error = null,
                )
            }
        }
    }

    fun peekPendingUtterance(): UtterancePacket? = utteranceQueue.peek()

    fun markPendingUtteranceConsumed(id: Long): Boolean {
        val marked = utteranceQueue.markConsumed(id)
        if (marked) {
            val snapshot = utteranceQueue.peek()
            _state.update { it.copy(pendingUtterance = snapshot) }
        }
        return marked
    }

    /** Returns text exactly once per utterance ID, preventing duplicate pastes. */
    fun consumePendingUtterance(): String? {
        val text = utteranceQueue.consume() ?: return null
        val snapshot = utteranceQueue.peek()
        _state.update { it.copy(pendingUtterance = snapshot) }
        return text
    }

    fun deleteHistoryItem(context: Context, id: Long) {
        synchronized(storeLock) {
            val updated = _state.value.history.filterNot { it.id == id }
            saveHistory(context, updated)
            utteranceQueue.remove(id)
            _state.update {
                it.copy(history = updated, pendingUtterance = utteranceQueue.peek()).withLatestFrom(updated)
            }
        }
    }

    fun clearHistory(context: Context) {
        synchronized(storeLock) {
            saveHistory(context, emptyList())
            utteranceQueue.clear()
            _state.update { it.copy(history = emptyList(), pendingUtterance = null).withLatestFrom(emptyList()) }
        }
    }

    fun copyToClipboard(context: Context, text: String) {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        cm.setPrimaryClip(ClipData.newPlainText("Loquara", text))
    }

    fun addVocabTerm(context: Context, rawTerm: String) {
        synchronized(storeLock) {
            val next = DictationHelpers.mergeVocabTerms(_state.value.vocabulary, rawTerm)
            if (next === _state.value.vocabulary) return
            saveVocab(context, next)
            _state.update { it.copy(vocabulary = next) }
        }
    }

    fun removeVocabTerm(context: Context, term: String) {
        synchronized(storeLock) {
            val next = _state.value.vocabulary.filterNot { it == term }
            saveVocab(context, next)
            _state.update { it.copy(vocabulary = next) }
        }
    }

    private fun writeFileAtomically(target: File, content: String) {
        val parent = target.parentFile
        if (parent != null && !parent.exists()) parent.mkdirs()
        val tmp = File(parent, "${target.name}.tmp")
        val bytes = content.toByteArray(Charsets.UTF_8)
        FileOutputStream(tmp).use { fos ->
            fos.write(bytes)
            fos.flush()
            fos.fd.sync()
        }
        if (!tmp.renameTo(target)) {
            target.writeBytes(bytes)
            tmp.delete()
        }
    }

    private fun saveHistory(context: Context, items: List<HistoryEntry>) {
        val arr = JSONArray()
        items.forEach {
            arr.put(
                JSONObject()
                    .put("id", it.id)
                    .put("timestampMs", it.timestampMs)
                    .put("durationMs", it.durationMs)
                    .put("decodeMs", it.decodeMs)
                    .put("text", it.text)
            )
        }
        writeFileAtomically(File(context.filesDir, "history.json"), arr.toString())
    }

    private fun loadHistory(context: Context): List<HistoryEntry> =
        runCatching {
            val f = File(context.filesDir, "history.json")
            if (!f.isFile) return emptyList()
            val arr = JSONArray(f.readText())
            (0 until arr.length()).map { i ->
                val o = arr.getJSONObject(i)
                HistoryEntry(
                    id = o.getLong("id"),
                    timestampMs = o.getLong("timestampMs"),
                    durationMs = o.getLong("durationMs"),
                    decodeMs = o.optLong("decodeMs", 0L),
                    text = o.getString("text"),
                )
            }
        }.getOrDefault(emptyList())

    private fun saveVocab(context: Context, terms: List<String>) {
        writeFileAtomically(File(context.filesDir, "vocabulary.json"), JSONArray(terms).toString())
    }

    private fun loadVocab(context: Context): List<String> =
        runCatching {
            val f = File(context.filesDir, "vocabulary.json")
            if (!f.isFile) return emptyList()
            val arr = JSONArray(f.readText())
            (0 until arr.length()).map { arr.getString(it) }
        }.getOrDefault(emptyList())

    private fun saveLanguage(context: Context, code: String) {
        val obj = JSONObject().put("language", code)
        writeFileAtomically(File(context.filesDir, "settings.json"), obj.toString())
    }

    private fun loadLanguage(context: Context): String =
        runCatching {
            val f = File(context.filesDir, "settings.json")
            if (!f.isFile) return "pl"
            val lang = JSONObject(f.readText()).optString("language", "pl")
            if (lang in DictationHelpers.SUPPORTED_LANGUAGES) lang else "pl"
        }.getOrDefault("pl")
}
