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
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import androidx.annotation.StringRes
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.loquara.mobile.MainActivity
import io.loquara.mobile.R
import io.loquara.mobile.app
import java.util.concurrent.Executors
import kotlin.concurrent.thread

/** Keeps the microphone running while the user is in another app. All of it runs on the main thread. */
class DictationService : Service() {
    private val dictation by lazy { app.dictation }
    private val main = Handler(Looper.getMainLooper())
    private val audio by lazy { getSystemService(AudioManager::class.java) }
    private val phone by lazy { getSystemService(PowerManager::class.java) }
    private var recorder: Recorder? = null
    private var take: Take? = null

    /** Thrown away, but the user may still want it back. */
    private var discarded: Recording? = null
    private val onNobodyRestored = Runnable {
        forgetDiscarded()
        leaveIfIdle()
    }
    private var lastStart = 0

    /** For what must not hold up the main thread. What is thrown away is closed before it is deleted. */
    private val inOrder = Executors.newSingleThreadExecutor()

    private val focus by lazy {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANT)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .build()
    }

    /**
     * While the microphone is open, Android keeps the processor awake. These are for the rest: until the
     * microphone is back, and until the text is complete.
     */
    private val waiting by lazy { wakeLock("waiting") }
    private val working by lazy { wakeLock("working") }

    private fun wakeLock(name: String) =
        phone.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "loquara:$name").apply { setReferenceCounted(false) }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStart = startId
        when (intent?.action) {
            ACTION_START -> start(offerSurface(intent))
            ACTION_FINISH -> finish(TAIL_MS)
            ACTION_DISCARD -> discard()
            ACTION_RESTORE -> restore()
            ACTION_FORGET -> forgetDiscarded()
        }
        leaveIfIdle()
        return START_NOT_STICKY
    }

    private fun start(surface: OfferSurface) {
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
        getSystemService(NotificationManager::class.java).cancel(ENDING_ID)
        val take = dictation.onRecordingStarted(SystemClock.elapsedRealtime(), surface)
        this.take = take
        val choice = app.settings.settings.value.microphone
        recorder = Recorder(source, { openAudioSource(this, choice) }, take.recording, dictation::minutesLeft, Ear())
            .also { it.start() }
        take.start()
        audio.requestAudioFocus(focus)
        keepDiscardedMeanwhile()
        thread(name = "loquara-prepare") { dictation.prepare() }
    }

    /** Hears from one recorder, on its threads. */
    private inner class Ear : Recorder.Listener {
        override fun onSound(samples: ShortArray) = dictation.onSound(samples)

        override fun onPause(isPaused: Boolean, isAwake: Boolean) {
            // At once, because without the microphone the processor may fall asleep.
            if (isAwake) waiting.acquire(LONGEST_WORK_MS) else waiting.release()
            dictation.onPause(isPaused)
            main.post(::refresh)
        }

        override fun onRoom(minutes: Int?) {
            if (dictation.state.value.minutesLeft == minutes) return
            dictation.onRoom(minutes)
            main.post(::refresh)
        }

        override fun onEnd(end: Recorder.End) {
            // The rest happens on the main thread, which must not sleep through it.
            working.acquire(LONGEST_WORK_MS)
            main.post { onRecorderEnd(this, end) }
        }
    }

    private fun onMicrophoneUnavailable(cause: Exception) {
        Log.e(TAG, "The microphone is not available", cause)
        dictation.fail(DictationError.MicrophoneFailed)
        offerAgain()
    }

    private fun onRecorderEnd(ear: Ear, end: Recorder.End) {
        // The user may have finished it before this got here, or even begun the next one.
        if (recorder?.listener !== ear) return leaveIfIdle()
        when (end) {
            Recorder.End.LimitReached -> finish(ending = Ending.LimitReached)

            Recorder.End.DiskFull -> finish(ending = Ending.DiskFull)

            Recorder.End.SourceLost -> finish(ending = Ending.MicrophoneLost)

            Recorder.End.SourceFailed -> {
                throwAway { it.delete() }
                dictation.fail(DictationError.MicrophoneFailed)
                offerAgain()
            }
        }
    }

    /** @param tailMs how long to go on listening */
    private fun finish(tailMs: Long = 0, ending: Ending? = null) {
        val take = take ?: return
        val stopped = release() ?: return
        main.removeCallbacks(onNobodyRestored)
        dictation.onTranscribing()
        show(notification(R.string.record_transcribing).build())
        transcribe(take, ending) {
            Thread.sleep(tailMs)
            stopped.halt()
            // Not earlier, or music would come back into the last word.
            audio.abandonAudioFocusRequest(focus)
        }
    }

    private fun transcribe(take: Take, ending: Ending? = null, prepare: () -> Unit) {
        working.acquire(LONGEST_WORK_MS)
        thread(name = "loquara-transcribe") {
            prepare()
            val check = dictation.transcribe(take, ending)
            main.post {
                // By now the keyboard has inserted the text, if it could.
                dictation.onFieldTried()
                if (ending != null && dictation.state.value.ending == ending) showEnding(ending)
                if (check == null) offerAgain()
            }
            if (check != null) {
                dictation.checkForeign(check)
                main.post { offerAgain() }
            }
        }
    }

    private fun discard() {
        val recordedMs = SystemClock.elapsedRealtime() - dictation.state.value.startedAt
        val canRestore = Discarding.canRestore(recordedMs)
        val recording = throwAway { if (canRestore) it.setDiscarded(true) else it.delete() } ?: return
        dictation.onDiscarded(canRestore)
        if (canRestore) {
            discarded?.let { inOrder.execute(it::delete) }
            discarded = recording
        }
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
        val take = dictation.onRestored(wanted)
        show(notification(R.string.record_transcribing).build())
        // It may not even be closed yet.
        val isBack = inOrder.submit { wanted.setDiscarded(false) }
        transcribe(take) { isBack.get() }
    }

    private fun forgetDiscarded() {
        val unwanted = discarded ?: return
        stopWaiting()
        inOrder.execute(unwanted::delete)
        dictation.onGone()
    }

    private fun stopWaiting() {
        discarded = null
        main.removeCallbacks(onNobodyRestored)
    }

    /** Turns off the microphone. Null when nothing is recorded. */
    private fun throwAway(end: (Recording) -> Unit): Recording? {
        val take = take ?: return null
        val stopped = release() ?: return null
        audio.abandonAudioFocusRequest(focus)
        inOrder.execute {
            stopped.halt()
            take.cancel()
            end(take.recording)
        }
        return take.recording
    }

    private fun release(): Recorder? {
        val stopped = recorder ?: return null
        recorder = null
        take = null
        return stopped
    }

    /** Does nothing when the user has already started the next dictation, or may want the last one back. */
    private fun leaveIfIdle() {
        if (dictation.state.value.phase != Phase.Idle || discarded != null) return
        working.release()
        val offer = dictation.state.value.offer?.takeIf { it.surface == OfferSurface.Notification }
        if (offer != null) OfferNotification.show(this, offer)
        val behaviour = if (offer != null) {
            ServiceCompat.STOP_FOREGROUND_DETACH
        } else {
            ServiceCompat.STOP_FOREGROUND_REMOVE
        }
        ServiceCompat.stopForeground(this, behaviour)
        // A start that is already on its way keeps the service.
        stopSelf(lastStart)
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

    /** Tells what the recording does now. */
    private fun refresh() {
        if (recorder != null) show(recordingNotification())
    }

    /** The screen may have been off for an hour when it happened. */
    private fun showEnding(ending: Ending) {
        val text = getString(ending.message)
        val notification = notification(R.string.notification_ended)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setOngoing(false)
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java).notify(ENDING_ID, notification)
    }

    private fun recordingNotification(): Notification {
        val state = dictation.state.value
        val minutes = state.minutesLeft
        val text = when {
            state.isPaused -> getString(R.string.record_waiting)
            minutes != null -> getString(R.string.record_little_room, minutes.toString())
            else -> getString(R.string.notification_body)
        }
        val elapsed = if (state.phase == Phase.Recording) SystemClock.elapsedRealtime() - state.startedAt else 0
        return notification(if (state.isPaused) R.string.record_paused else R.string.notification_listening)
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .addAction(0, getString(R.string.record_discard), action(ACTION_DISCARD))
            .addAction(0, getString(R.string.record_finish), action(ACTION_FINISH))
            .setWhen(System.currentTimeMillis() - elapsed)
            .setUsesChronometer(true)
            .build()
    }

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
        .setOnlyAlertOnce(true)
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
        // What was recorded stays, and becomes a note when the app is opened again.
        if (throwAway { it.close() } != null) dictation.onInterrupted()
        forgetDiscarded()
        inOrder.shutdown()
        waiting.release()
        working.release()
        super.onDestroy()
    }

    companion object {
        private const val TAG = "Loquara"
        internal const val CHANNEL = "dictation"
        internal const val NOTIFICATION_ID = 1
        private const val ENDING_ID = 2

        /** People tap "Done" while they still say the last word. */
        private const val TAIL_MS = 250L

        /** Never needed in full. It only makes sure that no mistake here empties the battery. */
        private const val LONGEST_WORK_MS = 61 * 60 * 1000L

        private const val ACTION_START = "io.loquara.mobile.START"
        private const val ACTION_FINISH = "io.loquara.mobile.FINISH"
        private const val ACTION_DISCARD = "io.loquara.mobile.DISCARD"
        private const val ACTION_RESTORE = "io.loquara.mobile.RESTORE"
        private const val ACTION_FORGET = "io.loquara.mobile.FORGET"
        private const val EXTRA_SURFACE = "surface"

        private fun intent(context: Context, action: String) =
            Intent(context, DictationService::class.java).setAction(action)

        private fun offerSurface(intent: Intent): OfferSurface =
            OfferSurface.entries.find { it.name == intent.getStringExtra(EXTRA_SURFACE) } ?: OfferSurface.App

        fun hasPermission(context: Context) =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED

        /** Whether [start] can work. When not, the app's screen has to explain or ask first. */
        fun canStart(context: Context) = hasPermission(context) && context.app.packs.usableLanguages().isNotEmpty()

        /** @param target the field that should receive the text, see [PendingText] */
        fun start(context: Context, target: Any? = null, surface: OfferSurface = OfferSurface.App) {
            val dictation = context.app.dictation
            if (dictation.state.value.phase != Phase.Idle) return
            dictation.dismiss()
            dictation.pending.expect(target)
            try {
                ContextCompat.startForegroundService(
                    context,
                    intent(context, ACTION_START).putExtra(EXTRA_SURFACE, surface.name)
                )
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
