package io.loquara.mobile.dictation

import android.annotation.SuppressLint
import android.util.Log
import io.loquara.mobile.speech.Part
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.json.JSONException
import org.json.JSONObject

/**
 * The sound of one dictation, in a file from the first moment, so that hours of it take no memory and it
 * outlives the app. Next to it a journal keeps the finished parts of its text. One thread adds sound,
 * another one may read it.
 */
class Recording internal constructor(private val sound: File, private val folder: RecordingFolder) {
    private val journal = File(sound.path.removeSuffix(SOUND) + JOURNAL)
    private val lock = Object()
    private var file: RandomAccessFile? = null

    /** What the disk did not take. */
    private var rest = ShortArray(0)
    private var restSize = 0
    private var isDiskFull = false
    private var saved = sound.length() / SAMPLE_BYTES

    /** Samples so far. */
    val size: Long get() = synchronized(lock) { saved + restSize }
    val durationMs: Long get() = size * 1000 / Dictation.SAMPLE_RATE

    /** When it began. */
    val startedAt = sound.name.takeWhile(Char::isDigit).toLongOrNull() ?: sound.lastModified()
    val endedAt: Long get() = startedAt + durationMs

    /** Parts of the text that are done with, in order. */
    @Volatile
    var parts = emptyList<Part>()
        private set

    /** How often it was tried in vain to finish the text since the last part, and when. */
    private var tries = 0
    private var triedAt = 0L

    /** The languages in which nothing was recognized, and when, or null. */
    private var foreignTo: Set<String>? = null
    private var foreignSince = 0L

    init {
        if (journal.isFile) readJournal()
    }

    private fun readJournal() {
        val text = journal.readText()
        // The phone went out in the middle of the last line. The next one must not continue it.
        if (text.isNotEmpty() && !text.endsWith("\n")) write("\n")
        for (line in text.lines()) {
            val entry = try {
                JSONObject(line)
            } catch (_: JSONException) {
                continue
            }
            if (entry.has("foreign")) {
                foreignTo = entry.getString("foreign").split(',').toSet()
                foreignSince = entry.getLong("at")
            } else if (entry.has("text")) {
                parts = parts + Part(
                    entry.getString("text"),
                    entry.getString("language"),
                    entry.getLong("end"),
                    entry.optBoolean("continues", false)
                )
                tries = 0
            } else {
                tries = entry.getInt("tries")
                triedAt = entry.getLong("at")
            }
        }
    }

    private fun note(entry: JSONObject) = write("$entry\n")

    private fun write(line: String) {
        try {
            journal.appendText(line)
        } catch (e: IOException) {
            Log.w("Loquara", "The journal of a recording is not saved", e)
        }
    }

    /** Returns false when there is no more room, neither on the disk nor in the memory set aside for that. */
    fun append(samples: ShortArray): Boolean = synchronized(lock) {
        if (!isDiskFull && !write(samples)) isDiskFull = true
        if (isDiskFull) {
            if (restSize + samples.size > MAX_REST) return false
            if (restSize + samples.size > rest.size) {
                rest = rest.copyOf((2 * (restSize + samples.size)).coerceIn(Dictation.SAMPLE_RATE, MAX_REST))
            }
            samples.copyInto(rest, restSize)
            restSize += samples.size
        }
        lock.notifyAll()
        true
    }

    private fun write(samples: ShortArray): Boolean = try {
        val bytes = ByteBuffer.allocate(samples.size * SAMPLE_BYTES).order(ByteOrder.LITTLE_ENDIAN)
        bytes.asShortBuffer().put(samples)
        val channel = open().channel
        var at = saved * SAMPLE_BYTES
        while (bytes.hasRemaining()) at += channel.write(bytes, at)
        saved += samples.size
        true
    } catch (e: IOException) {
        Log.w("Loquara", "The disk takes no more sound", e)
        false
    }

    private fun open() = file ?: RandomAccessFile(sound, "rw").also { file = it }

    /** Reads what is there from the sample [from] on. Returns how many samples, 0 at the end. */
    fun read(from: Long, into: ShortArray): Int = synchronized(lock) {
        if (from >= saved) {
            val start = (from - saved).toInt()
            val count = minOf(into.size, restSize - start)
            if (count <= 0) return 0
            rest.copyInto(into, 0, start, start + count)
            return count
        }
        val count = minOf(into.size.toLong(), saved - from).toInt()
        val bytes = ByteBuffer.allocate(count * SAMPLE_BYTES).order(ByteOrder.LITTLE_ENDIAN)
        val channel = open().channel
        while (bytes.hasRemaining()) {
            if (channel.read(bytes, from * SAMPLE_BYTES + bytes.position()) < 0) throw IOException("The sound is gone")
        }
        bytes.flip()
        bytes.asShortBuffer().get(into, 0, count)
        count
    }

    /** Blocks until there is sound after the sample [from], or for [millis]. */
    fun await(from: Long, millis: Long) = synchronized(lock) {
        if (saved + restSize <= from) lock.wait(millis)
    }

    /** Blocks until all sound is safe even when the battery is taken out. */
    fun sync() {
        val channel = synchronized(lock) { file?.channel }
        try {
            channel?.force(false)
        } catch (e: IOException) {
            // Closed meanwhile, or the disk fails, which the next sound shows.
            Log.w("Loquara", "The sound is not on the disk yet", e)
        }
    }

    fun add(part: Part) {
        parts = parts + part
        tries = 0
        note(
            JSONObject()
                .put("text", part.text)
                .put("language", part.language)
                .put("end", part.end)
                .put("continues", part.continues)
        )
    }

    /** Nothing is given up. But something that fails again and again is tried only once a day. */
    fun isWorthTrying(now: Long, languages: List<String>): Boolean {
        foreignTo?.let { if (it.containsAll(languages)) return false }
        val patience = if (tries < MAX_TRIES) SHORT_PATIENCE_MS else PATIENCE_MS
        return tries == 0 || now - triedAt !in 0..patience
    }

    /** Nothing was recognized. Another language may help. */
    fun setForeignTo(languages: List<String>, now: Long) {
        val all = foreignTo.orEmpty() + languages
        foreignTo = all
        foreignSince = now
        setTries(0, now)
        note(JSONObject().put("foreign", all.joinToString(",")).put("at", now))
    }

    /** Nobody added its language for so long. */
    fun isForgotten(now: Long) = foreignTo != null && now - foreignSince > FOREIGN_MS

    fun onTry(now: Long) = setTries(tries + 1, now)

    /** The last try was not in vain, only interrupted. */
    fun forgetTry() = setTries((tries - 1).coerceAtLeast(0), triedAt)

    private fun setTries(count: Int, now: Long) {
        tries = count
        triedAt = now
        note(JSONObject().put("tries", count).put("at", now))
    }

    /** A discarded recording does not come back after the app was closed. */
    fun setDiscarded(isDiscarded: Boolean) = mark(DISCARDED, isDiscarded, closeBefore = isDiscarded)

    /** A recording kept only for a language offer must be deleted on the next start, never rescued as a note. */
    fun setOffer(isOffer: Boolean) = mark(OFFER, isOffer, closeBefore = isOffer)

    /** The accepted job of writing this sound down again, which goes on after the app was closed. */
    fun setJob(job: JSONObject) {
        closeFile()
        try {
            File(sound.path + JOB).writeText(job.toString())
            File(sound.path + OFFER).delete()
        } catch (e: IOException) {
            Log.w("Loquara", "A job is not saved", e)
        }
    }

    private fun mark(suffix: String, isOn: Boolean, closeBefore: Boolean) {
        if (closeBefore) closeFile()
        val mark = File(sound.path + suffix)
        try {
            if (isOn) mark.createNewFile() else mark.delete()
        } catch (e: IOException) {
            Log.w("Loquara", "A recording mark is not saved", e)
        }
    }

    fun close() {
        closeFile()
        folder.release(sound)
    }

    private fun closeFile() = synchronized(lock) {
        file?.close()
        file = null
    }

    fun delete() {
        // First of all, in case the app ends right here.
        setDiscarded(true)
        close()
        remove(sound)
    }

    companion object {
        const val SOUND = ".pcm"
        private const val JOURNAL = ".journal"
        private const val DISCARDED = ".discarded"
        private const val OFFER = ".offer"
        private const val JOB = ".job"
        private const val SAMPLE_BYTES = 2
        private const val MAX_TRIES = 2
        private const val SHORT_PATIENCE_MS = 60 * 1000L
        private const val PATIENCE_MS = 24 * 60 * 60 * 1000L
        private const val FOREIGN_MS = 30 * 24 * 60 * 60 * 1000L

        /** Two minutes, 4 MB. */
        private const val MAX_REST = 2 * 60 * Dictation.SAMPLE_RATE

        /** The sound that [file] belongs to. */
        internal fun soundOf(file: File) = File(file.parentFile, file.name.substringBefore('.') + SOUND)

        internal fun isDiscarded(sound: File) = File(sound.path + DISCARDED).exists()

        internal fun isOffer(sound: File) = File(sound.path + OFFER).exists()

        internal fun isJob(sound: File) = File(sound.path + JOB).exists()

        internal fun jobOf(sound: File): JSONObject? = try {
            JSONObject(File(sound.path + JOB).readText())
        } catch (_: IOException) {
            null
        } catch (_: JSONException) {
            null
        }

        internal fun remove(sound: File) {
            File(sound.path.removeSuffix(SOUND) + JOURNAL).delete()
            // Last, because they say that the sound is not wanted.
            if (sound.delete() || !sound.exists()) {
                File(sound.path + DISCARDED).delete()
                File(sound.path + OFFER).delete()
                File(sound.path + JOB).delete()
            }
        }
    }
}

/** Where the recordings are until their text is a note. */
// Android could clear the caches of other apps for more, but nobody should lose them to a long recording.
@SuppressLint("UsableSpace")
class RecordingFolder(
    private val folder: File,
    private val freeBytes: () -> Long = { folder.usableSpace }
) {
    /** Sound files of recordings that somebody works with. */
    private val used = HashSet<File>()

    /** Minutes of sound that still fit, with some room left for everything else on the phone. */
    val minutesLeft: Int get() = ((freeBytes() - RESERVE).coerceAtLeast(0) / BYTES_PER_MINUTE).toInt()

    @Synchronized
    fun create(now: Long): Recording {
        folder.mkdirs()
        var sound = File(folder, "$now${Recording.SOUND}")
        var number = 1
        while (sound.exists() || sound in used) sound = File(folder, "${now}_${number++}${Recording.SOUND}")
        used += sound
        return Recording(sound, this)
    }

    /** Opens the oldest recording that was left behind and that [isWanted]. */
    @Synchronized
    fun takeLeftover(now: Long, isWanted: (Recording) -> Boolean): Recording? {
        for (sound in unused()) {
            if (Recording.isDiscarded(sound) || Recording.isOffer(sound) || !sound.exists()) {
                Recording.remove(sound)
                continue
            }
            // Taken up by takeJob, never a note of its own.
            if (Recording.isJob(sound)) continue
            val recording = Recording(sound, this)
            if (recording.isForgotten(now)) {
                Recording.remove(sound)
                continue
            }
            if (!isWanted(recording)) continue
            used += sound
            return recording
        }
        return null
    }

    /** Opens the recording of a job accepted after [notBefore]. Older ones are deleted. */
    @Synchronized
    fun takeJob(notBefore: Long): Pair<Recording, JSONObject>? {
        for (sound in unused().filter(Recording::isJob)) {
            val job = Recording.jobOf(sound)
            val isOld = job != null && job.optLong("at") < notBefore
            if (job == null || isOld || !sound.exists() || Recording.isDiscarded(sound)) {
                Recording.remove(sound)
                continue
            }
            used += sound
            return Recording(sound, this) to job
        }
        return null
    }

    @Synchronized
    internal fun release(sound: File) {
        used -= sound
    }

    /** Deletes all that nobody works with. */
    @Synchronized
    fun clear() {
        unused().forEach(Recording::remove)
    }

    /** Also those of which only a journal or a mark is left. */
    private fun unused(): List<File> =
        folder.listFiles().orEmpty().map(Recording::soundOf).distinct().filter { it !in used }.sorted()

    private companion object {
        const val RESERVE = 50_000_000L
        const val BYTES_PER_MINUTE = 60L * 2 * Dictation.SAMPLE_RATE
    }
}
