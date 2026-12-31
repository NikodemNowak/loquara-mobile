package io.loquara.mobile.dictation

import android.util.Log
import kotlin.concurrent.thread
import kotlin.math.sqrt

/** Where samples come from: 16 kHz mono, 16 bit. */
interface AudioSource : AutoCloseable {
    /** Another app has the microphone, for example for a call, and this one gets only silence. */
    val isSilenced: Boolean get() = false

    /** Blocks until some samples are there. Returns their number, or a negative error code. */
    fun read(buffer: ShortArray): Int
}

/**
 * Writes the sound to a [Recording] on its own thread until [halt], the length limit or a full disk. When the
 * microphone goes away, it waits for it and goes on.
 */
class Recorder(
    private val source: AudioSource,
    /** Opens the microphone again. Throws [IllegalStateException] while that is not possible. */
    private val reopen: () -> AudioSource,
    val recording: Recording,
    private val room: () -> Int,
    val listener: Listener
) {
    /** Hears of everything on threads of the recorder. */
    interface Listener {
        /** The next piece of sound. */
        fun onSound(samples: ShortArray)

        /** Nothing is heard until the microphone is back, which may need the processor to stay [isAwake]. */
        fun onPause(isPaused: Boolean, isAwake: Boolean)

        /** There is only room for so many minutes more, or enough of it again when null. */
        fun onRoom(minutes: Int?)

        fun onEnd(end: End)
    }

    /** Why recording ended without [halt]. Only after [SourceFailed] there is nothing to keep. */
    enum class End { LimitReached, DiskFull, SourceFailed, SourceLost }

    @Volatile
    private var running = true
    private val lock = Object()
    private var isPaused = false
    private var isAwake = false

    @Volatile
    private var end: End? = null

    private val thread = Thread(::run, "loquara-recorder")

    fun start() {
        thread.start()
        thread(name = "loquara-keeper", block = ::keep)
    }

    /** Blocks for a moment. Releases the microphone; the sound stays in the [recording]. */
    fun halt() {
        stop()
        thread.join()
    }

    /** In milliseconds. */
    private fun now() = System.nanoTime() / 1_000_000

    private fun stop() = synchronized(lock) {
        running = false
        lock.notifyAll()
    }

    /** Returns false when it is over. */
    private fun pause(millis: Long): Boolean {
        val end = now() + millis
        synchronized(lock) {
            while (running) {
                val left = end - now()
                if (left <= 0) return true
                lock.wait(left)
            }
        }
        return false
    }

    /** Makes the sound safe and looks after the room for it, away from the thread that must not wait. */
    private fun keep() {
        while (pause(KEEP_MS)) {
            recording.sync()
            // A short dictation still fits on a phone that is nearly full.
            if (recording.size < WORTH_WARNING) continue
            val minutes = room()
            listener.onRoom(minutes.takeIf { it <= LITTLE_ROOM_MINUTES })
            if (minutes > 0 || recording.size < SHORT) continue
            end = End.DiskFull
            stop()
        }
    }

    private fun run() {
        try {
            record()
        } catch (e: IllegalStateException) {
            // The microphone cannot even be closed.
            Log.e(TAG, "Recording failed", e)
            end = if (recording.size == 0L) End.SourceFailed else End.SourceLost
        }
        setPaused(false, isAwake = false)
        stop()
        end?.let(listener::onEnd)
    }

    private fun record() {
        var microphone: AudioSource? = source
        while (microphone != null) {
            microphone.use { listen(it) }
            if (!running || end != null) return
            microphone = waitForMicrophone()
        }
    }

    /** Until the microphone fails or the recording is over. */
    private fun listen(microphone: AudioSource) {
        val buffer = ShortArray(CHUNK)
        while (running) {
            val count = try {
                microphone.read(buffer)
            } catch (e: IllegalStateException) {
                Log.w(TAG, "The microphone failed", e)
                return
            }
            if (count < 0) {
                Log.w(TAG, "The microphone failed: $count")
                return
            }
            if (count == 0) {
                Thread.sleep(EMPTY_READ_PAUSE_MS)
                continue
            }
            setPaused(microphone.isSilenced, isAwake = false)
            if (isPaused) continue
            val chunk = buffer.copyOf(count)
            add(chunk)
            listener.onSound(chunk)
            if (recording.size >= MAX_SAMPLES) end = End.LimitReached
            if (end != null) return
        }
    }

    private fun add(samples: ShortArray) {
        if (!recording.append(samples)) end = End.DiskFull
    }

    private fun setPaused(isPaused: Boolean, isAwake: Boolean) {
        if (this.isPaused == isPaused && this.isAwake == isAwake) return
        // What was said before the pause does not run into what comes after it.
        if (isPaused && !this.isPaused && recording.size > 0) add(ShortArray(Dictation.SAMPLE_RATE))
        this.isPaused = isPaused
        this.isAwake = isAwake
        listener.onPause(isPaused, isAwake)
    }

    /** Null when it does not come back. */
    private fun waitForMicrophone(): AudioSource? {
        val isNew = recording.size == 0L
        if (!isNew) setPaused(true, isAwake = true)
        val patience = if (isNew) FIRST_PATIENCE_MS else PATIENCE_MS
        val start = now()
        var delay = FIRST_DELAY_MS
        while (now() - start < patience) {
            if (!pause(delay)) return null
            try {
                return reopen()
            } catch (e: IllegalStateException) {
                Log.i(TAG, "The microphone is not back yet: $e")
            } catch (e: IllegalArgumentException) {
                Log.i(TAG, "The microphone is not back yet: $e")
            }
            delay = (2 * delay).coerceAtMost(LONGEST_DELAY_MS)
        }
        end = if (isNew) End.SourceFailed else End.SourceLost
        return null
    }

    companion object {
        private const val TAG = "Loquara"

        /** About 30 pieces a second, enough for a wave that follows the voice. */
        private const val CHUNK = 512
        const val FULL_SCALE = 32768f
        private const val EMPTY_READ_PAUSE_MS = 10L
        private const val MINUTE = 60L * Dictation.SAMPLE_RATE

        /** Longer than any lecture, and 690 MB. */
        const val MAX_HOURS = 6
        private const val MAX_SAMPLES = MAX_HOURS * 60 * MINUTE

        private const val KEEP_MS = 5_000L
        private const val LITTLE_ROOM_MINUTES = 30
        private const val WORTH_WARNING = MINUTE
        private const val SHORT = 10 * MINUTE

        private const val FIRST_DELAY_MS = 200L
        private const val LONGEST_DELAY_MS = 5_000L
        private const val FIRST_PATIENCE_MS = 1_000L

        /** Longer than most calls. */
        private const val PATIENCE_MS = 60 * 60 * 1000L

        /** From 0 (silence) to 1. The square root lifts quiet speech, closer to how loud it seems. */
        fun loudness(samples: ShortArray): Float = loudness(samples, samples.size)

        fun loudness(samples: ShortArray, count: Int): Float {
            if (count == 0) return 0f
            var energy = 0.0
            for (index in 0 until count) (samples[index] / FULL_SCALE).let { energy += it * it }
            return sqrt(sqrt(energy / count) * 4).toFloat().coerceIn(0f, 1f)
        }
    }
}
