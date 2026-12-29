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
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import io.loquara.mobile.MainActivity
import io.loquara.mobile.R
import io.loquara.mobile.core.DictationStore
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
        private const val CHANNEL_ID = "loquara_dictation"
        private const val NOTIF_ID = 1001
        private const val SAMPLE_RATE = 16_000

        fun hasMicPermission(context: Context): Boolean =
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.RECORD_AUDIO,
            ) == PackageManager.PERMISSION_GRANTED

        fun toggle(context: Context) {
            val intent = Intent(context, DictationService::class.java).apply { action = ACTION_TOGGLE }
            if (DictationStore.state.value.isRecording) {
                context.startService(intent)
            } else {
                ContextCompat.startForegroundService(context, intent)
            }
        }
    }

    @Volatile
    private var recording = false
    private var recordThread: Thread? = null
    private val chunks = ArrayList<ShortArray>()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        DictationStore.init(this)
        ensureChannel()
        when (intent?.action) {
            ACTION_START -> if (!recording) startCapture()
            ACTION_STOP -> if (recording) stopCaptureAndTranscribe()
            ACTION_TOGGLE -> if (recording) stopCaptureAndTranscribe() else startCapture()
        }
        return START_NOT_STICKY
    }

    @SuppressLint("MissingPermission")
    private fun startCapture() {
        if (!hasMicPermission(this)) {
            DictationStore.setError("Brak uprawnienia do mikrofonu")
            stopSelf()
            return
        }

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
            DictationStore.setError(err.message ?: "Nie można uruchomić usługi mikrofonu")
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
        }.getOrElse {
            DictationStore.setError("Brak uprawnienia do mikrofonu")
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

        synchronized(chunks) { chunks.clear() }
        recording = true
        DictationStore.setRecording(true)

        recordThread = Thread {
            val buf = ShortArray(1024)
            try {
                recorder.startRecording()
                while (recording) {
                    val n = recorder.read(buf, 0, buf.size)
                    if (n > 0) {
                        val copy = buf.copyOf(n)
                        synchronized(chunks) { chunks.add(copy) }
                        var sum = 0.0
                        for (i in 0 until n) {
                            val s = copy[i] / 32768.0
                            sum += s * s
                        }
                        val rms = sqrt(sum / n).toFloat()
                        DictationStore.setLevel((rms * 10f).coerceIn(0f, 1f))
                    }
                }
            } catch (err: Exception) {
                if (recording) {
                    DictationStore.setError(err.message ?: "Błąd odczytu mikrofonu")
                }
            } finally {
                runCatching { recorder.stop() }
                runCatching { recorder.release() }
            }
        }.apply { start() }
    }

    private fun stopCaptureAndTranscribe() {
        recording = false
        DictationStore.setRecording(false)
        DictationStore.setTranscribing(true)

        Thread {
            try {
                recordThread?.join(1500)
                recordThread = null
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
                    runCatching { engine.transcribe(pcm, beam = 0) }
                        .onSuccess { text ->
                            val decodeMs = (System.nanoTime() - t0) / 1_000_000L
                            DictationStore.recordResult(this, text, durationMs, decodeMs)
                        }
                        .onFailure { err ->
                            DictationStore.setError(err.message ?: "Błąd transkrypcji")
                        }
                }
            } finally {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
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
        recording = false
        super.onDestroy()
    }
}
