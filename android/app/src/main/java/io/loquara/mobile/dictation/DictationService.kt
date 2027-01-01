package io.loquara.mobile.dictation

import android.Manifest
import android.app.Notification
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
import androidx.annotation.StringRes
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

    /** Thrown away, but the user may still want it back. */
    private var discarded: Recorder? = null
    private val onNobodyRestored = Runnable {
        forgetDiscarded()
        leaveIfIdle()
    }
    private var lastStart = 0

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
        lastStart = startId
        when (intent?.action) {
            ACTION_START -> start()
            ACTION_FINISH -> finish(TAIL_MS)
            ACTION_DISCARD -> discard()
            ACTION_RESTORE -> restore()
            ACTION_FORGET -> forgetDiscarded()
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
            onEnd = { ended, end -> main.post { onRecorderEnd(ended, end) } }
        ).also { it.start() }
        audio.requestAudioFocus(focus)
        keepDiscardedMeanwhile()
        thread(name = "loquara-prepare") { dictation.prepare() }
    }

    private fun onMicrophoneUnavailable(cause: Exception) {
        Log.e(TAG, "The microphone is not available", cause)
        dictation.fail(DictationError.MicrophoneFailed)
        offerAgain()
    }

    private fun onRecorderEnd(ended: Recorder, end: Recorder.End) {
        // The user may have finished it before this got here, or even begun the next one.
        if (ended !== recorder) return
        when (end) {
            Recorder.End.LimitReached -> finish()

            Recorder.End.SourceFailed -> {
                // After the tap on "Done", what was recorded until then is still good.
                if (discardRecording() != null) dictation.fail(DictationError.MicrophoneFailed)
                offerAgain()
            }
        }
    }

    /** @param tailMs how long to go on listening */
    private fun finish(tailMs: Long = 0) {
        val live = liveText
        val stopped = release() ?: return
        main.removeCallbacks(onNobodyRestored)
        dictation.onTranscribing()
        transcribe(stopped, live, tailMs)
    }

    private fun transcribe(stopped: Recorder, live: LiveText? = null, tailMs: Long = 0) {
        thread(name = "loquara-transcribe") {
            Thread.sleep(tailMs)
            val samples = stopped.stop()
            // Not earlier, or music would come back into the last word.
            audio.abandonAudioFocusRequest(focus)
            // Stopping may take a moment, which the text need not wait for.
            thread(name = "loquara-close") { live?.close() }
            dictation.transcribe(samples)
            main.post {
                // By now the keyboard has inserted the text, if it could.
                dictation.onFieldTried()
                offerAgain()
            }
        }
    }

    private fun discard() {
        val recordedMs = SystemClock.elapsedRealtime() - dictation.state.value.startedAt
        val stopped = discardRecording() ?: return
        val canRestore = Discarding.canRestore(recordedMs)
        dictation.onDiscarded(canRestore)
        if (canRestore) discarded = stopped
        offerAgain()
    }

    /** The next dictation may be a slip, so it does not end the time to restore until it is worth something itself. */
    private fun keepDiscardedMeanwhile() {
        if (discarded == null) return
        main.removeCallbacks(onNobodyRestored)
        main.postDelayed(onNobodyRestored, Discarding.WORTH_RESTORING_MS)
    }

    /** Gives the user all of the time to restore what they threw away, if there is something. */
    private fun offerAgain() {
        if (dictation.state.value.phase != Phase.Idle) return
        if (discarded == null) return leaveIfIdle()
        dictation.onOffered()
        main.removeCallbacks(onNobodyRestored)
        // The service stays for as long, so that Android does not end the app meanwhile.
        main.postDelayed(onNobodyRestored, Discarding.timeToRestore(this))
        show(discardedNotification())
    }

    private fun restore() {
        if (dictation.state.value.phase != Phase.Idle) return
        val wanted = discarded ?: return
        stopWaiting()
        dictation.onRestored()
        show(notification(R.string.record_transcribing).build())
        transcribe(wanted)
    }

    private fun forgetDiscarded() {
        if (discarded == null) return
        stopWaiting()
        dictation.onGone()
    }

    private fun stopWaiting() {
        discarded = null
        main.removeCallbacks(onNobodyRestored)
    }

    /** Turns off the microphone. Null when nothing is recorded. */
    private fun discardRecording(): Recorder? {
        val live = liveText
        val stopped = release() ?: return null
        audio.abandonAudioFocusRequest(focus)
        thread(name = "loquara-discard") {
            stopped.halt()
            live?.close()
        }
        return stopped
    }

    private fun release(): Recorder? {
        val stopped = recorder ?: return null
        recorder = null
        liveText = null
        return stopped
    }

    /** Does nothing when the user has already started the next dictation, or may want the last one back. */
    private fun leaveIfIdle() {
        if (dictation.state.value.phase != Phase.Idle || discarded != null) return
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        // A start that is already on its way keeps the service.
        stopSelf(lastStart)
    }

    private fun onFocusChange(change: Int) {
        // A phone call or another recorder ends the dictation; a notification sound does not.
        if (change == AudioManager.AUDIOFOCUS_LOSS || change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) finish()
    }

    private fun enterForeground(): Boolean {
        val type =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0
        return try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, recordingNotification(), type)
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

    private fun show(notification: Notification) =
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification)

    private fun recordingNotification() = notification(R.string.notification_listening)
        .setContentText(getString(R.string.notification_body))
        .addAction(0, getString(R.string.record_discard), action(ACTION_DISCARD))
        .addAction(0, getString(R.string.record_finish), action(ACTION_FINISH))
        .setUsesChronometer(true)
        .build()

    private fun discardedNotification() = notification(R.string.record_discarded)
        .addAction(0, getString(R.string.record_restore), action(ACTION_RESTORE))
        .build()

    private fun notification(@StringRes title: Int) = NotificationCompat.Builder(this, createChannel())
        .setSmallIcon(R.drawable.ic_mark)
        .setContentTitle(getString(title))
        .setContentIntent(
            PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        )
        .setOngoing(true)
        .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)

    private fun action(name: String) =
        PendingIntent.getService(this, 0, intent(this, name), PendingIntent.FLAG_IMMUTABLE)

    private fun createChannel(): String {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, getString(R.string.notification_channel), NotificationManager.IMPORTANCE_LOW)
        )
        return CHANNEL
    }

    override fun onDestroy() {
        if (discardRecording() != null) dictation.onDiscarded()
        forgetDiscarded()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "Loquara"
        private const val CHANNEL = "dictation"
        private const val NOTIFICATION_ID = 1

        /** People tap "Done" while they still say the last word. */
        private const val TAIL_MS = 250L

        private const val ACTION_START = "io.loquara.mobile.START"
        private const val ACTION_FINISH = "io.loquara.mobile.FINISH"
        private const val ACTION_DISCARD = "io.loquara.mobile.DISCARD"
        private const val ACTION_RESTORE = "io.loquara.mobile.RESTORE"
        private const val ACTION_FORGET = "io.loquara.mobile.FORGET"

        private fun intent(context: Context, action: String) =
            Intent(context, DictationService::class.java).setAction(action)

        fun hasPermission(context: Context) =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED

        /** Whether [start] can work. When not, the app's screen has to explain or ask first. */
        fun canStart(context: Context) = hasPermission(context) && context.app.packs.usableLanguages().isNotEmpty()

        /** @param target the field that should receive the text, see [PendingText] */
        fun start(context: Context, target: Any? = null) {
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

        fun finish(context: Context) = send(context, ACTION_FINISH) { it.phase == Phase.Recording }

        fun discard(context: Context) = send(context, ACTION_DISCARD) { it.phase == Phase.Recording }

        /**
         * Goes on as if the user had finished the dictation instead of throwing it away.
         * @param target the field that should receive the text, or null for the one it was dictated for
         */
        fun restore(context: Context, target: Any? = null) {
            if (target != null) context.app.dictation.redirectDiscarded(target)
            send(context, ACTION_RESTORE) { it.canRestore }
        }

        /** What was thrown away cannot be restored any more. */
        fun forgetDiscarded(context: Context) = send(context, ACTION_FORGET) { it.canRestore }

        private fun send(context: Context, action: String, isPossible: (DictationState) -> Boolean) {
            // Only a running service can be reached from the background.
            if (isPossible(context.app.dictation.state.value)) context.startService(intent(context, action))
        }
    }
}
