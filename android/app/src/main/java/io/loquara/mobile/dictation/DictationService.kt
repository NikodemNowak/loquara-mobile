package io.loquara.mobile.dictation

import android.Manifest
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
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.loquara.mobile.MainActivity
import io.loquara.mobile.R
import io.loquara.mobile.app
import kotlin.concurrent.thread

/** Keeps the microphone running while the user is in another app. All of it runs on the main thread. */
class DictationService : Service() {
    private val dictation by lazy { app.dictation }
    private val main = Handler(Looper.getMainLooper())
    private val audio by lazy { getSystemService(AudioManager::class.java) }
    private var recorder: Recorder? = null
    private var liveText: LiveText? = null

    private val focus by lazy {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANT)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setOnAudioFocusChangeListener(::onFocusChange, main)
            .build()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> start()
            ACTION_FINISH -> finish()
            ACTION_DISCARD -> discard()
        }
        leaveIfIdle()
        return START_NOT_STICKY
    }

    private fun start() {
        // Every startForegroundService() must be answered with startForeground(), even when busy.
        if (!enterForeground() || dictation.state.value.phase != Phase.Idle) return
        val source = try {
            openAudioSource(this, app.settings.settings.value.microphone)
        } catch (e: IllegalStateException) {
            return onMicrophoneUnavailable(e)
        } catch (e: IllegalArgumentException) {
            // The device cannot record 16 kHz mono.
            return onMicrophoneUnavailable(e)
        }
        val live = dictation.onRecordingStarted(SystemClock.elapsedRealtime())
        liveText = live
        recorder = Recorder(
            source,
            onSound = {
                dictation.onSound(it)
                live.hear(it)
            },
            onEnd = { end -> main.post { onRecorderEnd(end) } }
        ).also { it.start() }
        audio.requestAudioFocus(focus)
        thread(name = "loquara-prepare") { dictation.prepare() }
    }

    private fun onMicrophoneUnavailable(cause: Exception) {
        Log.e(TAG, "The microphone is not available", cause)
        dictation.fail(DictationError.MicrophoneFailed)
    }

    private fun onRecorderEnd(end: Recorder.End) = when (end) {
        Recorder.End.LimitReached -> finish()
        Recorder.End.SourceFailed -> {
            discardRecording()
            dictation.fail(DictationError.MicrophoneFailed)
            leaveIfIdle()
        }
    }

    private fun finish() {
        val live = liveText
        val stopped = release() ?: return
        dictation.onTranscribing()
        thread(name = "loquara-transcribe") {
            val samples = stopped.stop()
            // Stopping may take a moment, which the text need not wait for.
            thread(name = "loquara-close") { live?.close() }
            dictation.transcribe(samples)
            main.post(::leaveIfIdle)
        }
    }

    private fun discard() {
        if (!discardRecording()) return
        dictation.onDiscarded()
        leaveIfIdle()
    }

    /** False when nothing is recorded. */
    private fun discardRecording(): Boolean {
        val live = liveText
        val stopped = release() ?: return false
        thread(name = "loquara-discard") {
            stopped.stop()
            live?.close()
        }
        return true
    }

    private fun release(): Recorder? {
        val stopped = recorder ?: return null
        recorder = null
        liveText = null
        audio.abandonAudioFocusRequest(focus)
        return stopped
    }

    /** Does nothing when the user has already started the next dictation. */
    private fun leaveIfIdle() {
        if (dictation.state.value.phase != Phase.Idle) return
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun onFocusChange(change: Int) {
        // A phone call or another recorder ends the dictation; a notification sound does not.
        if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) finish()
    }

    private fun enterForeground(): Boolean {
        val type =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0
        return try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(), type)
            true
        } catch (e: SecurityException) {
            onForegroundDenied(e)
        } catch (e: IllegalStateException) {
            onForegroundDenied(e)
        }
    }

    private fun onForegroundDenied(cause: Exception): Boolean {
        Log.w(TAG, "Android did not allow the microphone in the background", cause)
        dictation.fail(DictationError.MicrophoneBlocked)
        return false
    }

    private fun notification() = NotificationCompat.Builder(this, createChannel())
        .setSmallIcon(R.drawable.ic_mark)
        .setContentTitle(getString(R.string.notification_listening))
        .setContentText(getString(R.string.notification_body))
        .setContentIntent(
            PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        )
        .addAction(0, getString(R.string.record_discard), action(ACTION_DISCARD))
        .addAction(0, getString(R.string.record_finish), action(ACTION_FINISH))
        .setUsesChronometer(true)
        .setOngoing(true)
        .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        .build()

    private fun action(name: String) =
        PendingIntent.getService(this, 0, intent(this, name), PendingIntent.FLAG_IMMUTABLE)

    private fun createChannel(): String {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, getString(R.string.notification_channel), NotificationManager.IMPORTANCE_LOW)
        )
        return CHANNEL
    }

    override fun onDestroy() {
        discard()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "Loquara"
        private const val CHANNEL = "dictation"
        private const val NOTIFICATION_ID = 1
        private const val ACTION_START = "io.loquara.mobile.START"
        private const val ACTION_FINISH = "io.loquara.mobile.FINISH"
        private const val ACTION_DISCARD = "io.loquara.mobile.DISCARD"

        private fun intent(context: Context, action: String) =
            Intent(context, DictationService::class.java).setAction(action)

        fun hasPermission(context: Context) =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED

        /** Whether [start] can work. When not, the app's screen has to explain or ask first. */
        fun canStart(context: Context) = hasPermission(context) && context.app.packs.usableLanguages().isNotEmpty()

        /** @param target the app that should receive the text, see [PendingText] */
        fun start(context: Context, target: String? = null) {
            val dictation = context.app.dictation
            if (dictation.state.value.phase != Phase.Idle) return
            dictation.dismissError()
            dictation.pending.expect(target)
            try {
                ContextCompat.startForegroundService(context, intent(context, ACTION_START))
            } catch (e: IllegalStateException) {
                Log.w(TAG, "Android did not allow the service in the background", e)
                dictation.fail(DictationError.MicrophoneBlocked)
            }
        }

        fun finish(context: Context) = send(context, ACTION_FINISH)

        fun discard(context: Context) = send(context, ACTION_DISCARD)

        private fun send(context: Context, action: String) {
            // Only a running service can be reached from the background.
            if (context.app.dictation.state.value.phase == Phase.Recording) {
                context.startService(intent(context, action))
            }
        }
    }
}
