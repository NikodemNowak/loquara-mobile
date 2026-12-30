package io.loquara.mobile.service

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.loquara.mobile.MainActivity
import io.loquara.mobile.R
import io.loquara.mobile.core.DictationStore
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.sqrt

/**
 * Android 14/15/16 compliant microphone foreground service.
 * Captures 16 kHz mono PCM16 directly, pushes live RMS level to DictationStore,
 * and transcribes via TinyASR (with +24 dB capped normalization inside Rust core).
 */
class DictationService : Service() {
    companion object {
        const val ACTION_START = "io.loquara.mobile.START_DICTATION"
        const val ACTION_STOP = "io.loquara.mobile.STOP_DICTATION"
        const val ACTION_TOGGLE = "io.loquara.mobile.TOGGLE_DICTATION"
        const val MIC_BLOCKED = "Android zablokował mikrofon w tle. Dotknij mikrofonu, aby rozpocząć tutaj."
        private const val CHANNEL_ID = "loquara_dictation"
        private const val NOTIF_ID = 1001
        private const val SAMPLE_RATE = 16_000
        private const val MAX_SAMPLES = SAMPLE_RATE * 60 * 10 // 10 minutes
        private const val MAX_CONSECUTIVE_READ_ERRORS = 5

        fun hasMicPermission(context: Context): Boolean =
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.RECORD_AUDIO,
            ) == PackageManager.PERMISSION_GRANTED

        /**
         * Without the permission or the model the service could not enter the foreground, and
         * Android kills an app whose startForegroundService() is not followed by startForeground().
         * Callers send the user to the app instead.
         */
        fun canStart(context: Context): Boolean =
            hasMicPermission(context) && DictationStore.state.value.modelInstalled

        fun toggle(context: Context) {
            if (DictationStore.state.value.isTranscribing) return
            val intent = Intent(context, DictationService::class.java).apply { action = ACTION_TOGGLE }
            if (DictationStore.state.value.isRecording) {
                context.startService(intent)
            } else {
                ContextCompat.startForegroundService(context, intent)
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val generation = AtomicLong(0L)

    @Volatile
    private var recording = false

    @Volatile
    private var transcribing = false

    private var recordThread: Thread? = null
    private val chunks = ArrayList<ShortArray>()
    private var audioManager: AudioManager? = null
    private var focusRequest: AudioFocusRequest? = null

    private val focusChangeListener = AudioManager.OnAudioFocusChangeListener { change ->
        if (recording && (
                // A notification sound (CAN_DUCK) must not cut the user off mid-sentence.
                change == AudioManager.AUDIOFOCUS_LOSS ||
                    change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
                )
        ) {
            mainHandler.post {
                if (recording) stopCaptureAndTranscribe()
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        DictationStore.init(this)
        ensureChannel()
        when (intent?.action) {
            ACTION_START -> if (!recording && !transcribing) startCapture()
            ACTION_STOP -> {
                if (recording) {
                    stopCaptureAndTranscribe()
                } else if (!transcribing) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
            ACTION_TOGGLE -> {
                if (recording) {
                    stopCaptureAndTranscribe()
                } else if (!transcribing) {
                    startCapture()
                }
            }
            else -> {
                if (!recording && !transcribing) {
                    stopSelf()
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun requestAudioFocus() {
        val am = audioManager ?: getSystemService(AudioManager::class.java).also { audioManager = it }
        val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setOnAudioFocusChangeListener(focusChangeListener, mainHandler)
            .build()
        focusRequest = req
        am.requestAudioFocus(req)
    }

    private fun abandonAudioFocus() {
        val req = focusRequest ?: return
        focusRequest = null
        runCatching { audioManager?.abandonAudioFocusRequest(req) }
    }

    @SuppressLint("MissingPermission")
    private fun startCapture() {
        if (!hasMicPermission(this)) {
            DictationStore.setError("Brak uprawnienia do mikrofonu")
            stopSelf()
            return
        }

        val sessionGen = generation.incrementAndGet()

        val stopIntent = PendingIntent.getService(
            this, 0,
            Intent(this, DictationService::class.java).apply { action = ACTION_STOP },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val openIntent = PendingIntent.getActivity(
            this, 1,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_mic)
            .setContentTitle(getString(R.string.notif_listening_title))
            .setContentText(getString(R.string.notif_listening_body))
            .setContentIntent(openIntent)
            .addAction(0, getString(R.string.action_stop), stopIntent)
            .setOngoing(true)
            .build()

        val startedForeground = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                startForeground(NOTIF_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(NOTIF_ID, notification)
            }
        }.onFailure { err ->
            DictationStore.setError(
                if (err is SecurityException) MIC_BLOCKED else err.message ?: "Nie można uruchomić usługi mikrofonu"
            )
            stopSelf()
        }.isSuccess
        if (!startedForeground) return

        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(SAMPLE_RATE / 5 * 2)

        val recorder = runCatching {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBuf * 2,
            )
        }.getOrElse { err ->
            DictationStore.setError(err.message ?: "Nie udało się utworzyć rejestratora audio")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }

        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            DictationStore.setError("Nie udało się zainicjować mikrofonu")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }

        val startedRecording = runCatching {
            recorder.startRecording()
        }.onFailure { err ->
            runCatching { recorder.release() }
            DictationStore.setError(err.message ?: "Nie udało się uruchomić nagrywania")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }.isSuccess
        if (!startedRecording) return

        if (recorder.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            runCatching { recorder.stop() }
            runCatching { recorder.release() }
            DictationStore.setError("Mikrofon nie rozpoczął nagrywania")
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }

        requestAudioFocus()
        synchronized(chunks) { chunks.clear() }
        recording = true
        DictationStore.setRecording(true)

        recordThread = Thread {
            val buf = ShortArray(1024)
            var totalSamples = 0
            var consecutiveErrors = 0
            var readErrorMsg: String? = null
            var hitCap = false
            try {
                while (recording && generation.get() == sessionGen) {
                    val n = recorder.read(buf, 0, buf.size)
                    when {
                        n > 0 -> {
                            consecutiveErrors = 0
                            val remaining = MAX_SAMPLES - totalSamples
                            if (remaining <= 0) {
                                hitCap = true
                                break
                            }
                            val take = minOf(n, remaining)
                            val copy = buf.copyOf(take)
                            synchronized(chunks) { chunks.add(copy) }
                            totalSamples += take
                            var sum = 0.0
                            for (i in 0 until take) {
                                val s = copy[i] / 32768.0
                                sum += s * s
                            }
                            val rms = sqrt(sum / take).toFloat()
                            DictationStore.setLevel((rms * 10f).coerceIn(0f, 1f))
                            if (totalSamples >= MAX_SAMPLES) {
                                hitCap = true
                                break
                            }
                        }
                        n == 0 -> {
                            // No samples yet; avoid busy spinning
                            Thread.sleep(10L)
                        }
                        n == AudioRecord.ERROR_DEAD_OBJECT || n == AudioRecord.ERROR_INVALID_OPERATION -> {
                            readErrorMsg = "Błąd urządzenia audio (kod $n)"
                            break
                        }
                        else -> {
                            consecutiveErrors++
                            if (consecutiveErrors >= MAX_CONSECUTIVE_READ_ERRORS) {
                                readErrorMsg = "Powtarzający się błąd odczytu mikrofonu (kod $n)"
                                break
                            }
                            Thread.sleep(15L)
                        }
                    }
                }
            } catch (err: Exception) {
                if (recording && generation.get() == sessionGen) {
                    readErrorMsg = err.message ?: "Błąd odczytu mikrofonu"
                }
            } finally {
                runCatching { recorder.stop() }
                runCatching { recorder.release() }
            }

            if (readErrorMsg != null && generation.get() == sessionGen) {
                mainHandler.post {
                    if (generation.get() == sessionGen) {
                        recording = false
                        abandonAudioFocus()
                        synchronized(chunks) { chunks.clear() }
                        DictationStore.setError(readErrorMsg)
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    }
                }
            } else if (hitCap && generation.get() == sessionGen) {
                mainHandler.post {
                    if (recording && generation.get() == sessionGen) {
                        stopCaptureAndTranscribe()
                    }
                }
            }
        }.apply { start() }
    }

    private fun stopCaptureAndTranscribe() {
        if (!recording) return
        val sessionGen = generation.get()
        recording = false
        transcribing = true
        abandonAudioFocus()
        DictationStore.setRecording(false)
        DictationStore.setTranscribing(true)

        val threadToJoin = recordThread
        recordThread = null

        Thread {
            try {
                if (threadToJoin != null && threadToJoin !== Thread.currentThread()) {
                    threadToJoin.join(1500)
                }
                val pcm: FloatArray
                synchronized(chunks) {
                    val total = chunks.sumOf { it.size }
                    pcm = FloatArray(total)
                    var pos = 0
                    for (c in chunks) {
                        for (s in c) pcm[pos++] = s / 32768.0f
                    }
                    chunks.clear()
                }
                val durationMs = (pcm.size.toLong() * 1000L) / SAMPLE_RATE
                val engine = DictationStore.ensureEngineLoaded(this)
                if (engine == null) {
                    DictationStore.setError("Model TinyASR nie jest pobrany")
                } else {
                    val t0 = System.nanoTime()
                    runCatching { DictationStore.transcribe(engine, pcm) }
                        .onSuccess { text ->
                            val decodeMs = (System.nanoTime() - t0) / 1_000_000L
                            DictationStore.recordResult(this, text, durationMs, decodeMs)
                        }
                        .onFailure { err ->
                            DictationStore.setError(err.message ?: "Błąd transkrypcji")
                        }
                }
            } finally {
                mainHandler.post {
                    transcribing = false
                    if (generation.get() == sessionGen) {
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    }
                }
            }
        }.start()
    }

    private fun ensureChannel() {
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL_ID) == null) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Loquara Dyktowanie", NotificationManager.IMPORTANCE_LOW)
            )
        }
    }

    override fun onDestroy() {
        val wasRecording = recording
        recording = false
        abandonAudioFocus()
        if (wasRecording) {
            DictationStore.setRecording(false)
        }
        super.onDestroy()
    }
}
