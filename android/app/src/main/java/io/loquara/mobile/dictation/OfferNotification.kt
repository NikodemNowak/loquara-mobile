package io.loquara.mobile.dictation

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import androidx.core.app.NotificationCompat
import io.loquara.mobile.MainActivity
import io.loquara.mobile.R
import io.loquara.mobile.app
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.ui.components.offerWords
import io.loquara.mobile.ui.light.GlobeShape
import io.loquara.mobile.ui.light.globeBitmap

/**
 * Shows and updates a foreign-language offer in the same notification that belonged to the
 * dictation, using standard Android notification features only.
 */
object OfferNotification {
    const val ACTION_ADD = "io.loquara.mobile.OFFER_ADD"
    const val ACTION_NOT_NOW = "io.loquara.mobile.OFFER_NOT_NOW"
    const val ACTION_RETRY = "io.loquara.mobile.OFFER_RETRY"
    const val ACTION_COPY = "io.loquara.mobile.OFFER_COPY"
    const val ACTION_DISMISS = "io.loquara.mobile.OFFER_DISMISS"

    fun build(context: Context, offer: LanguageOffer): Notification {
        val words = offerWords(context, offer)
        val step = offer.step
        val builder = NotificationCompat.Builder(context, ensureChannel(context))
            .setSmallIcon(R.drawable.ic_mark)
            .setLargeIcon(globe(context, step))
            .setContentTitle(words.title)
            .setContentIntent(
                PendingIntent.getActivity(
                    context,
                    0,
                    Intent(context, MainActivity::class.java),
                    PendingIntent.FLAG_IMMUTABLE
                )
            )
            .setOnlyAlertOnce(true)
            .setDeleteIntent(broadcast(context, ACTION_DISMISS, 4))

        fun action(label: Int, action: String, code: Int) {
            builder.addAction(0, context.getString(label), broadcast(context, action, code))
        }

        val text = if (step is OfferStep.Done) step.text else words.body
        builder.setContentText(text).setStyle(NotificationCompat.BigTextStyle().bigText(text))
        when (step) {
            OfferStep.Asking -> {
                action(R.string.foreign_yes, ACTION_ADD, 1)
                action(R.string.foreign_no, ACTION_NOT_NOW, 2)
            }

            is OfferStep.Downloading -> {
                if (step.failure == null) {
                    builder
                        .setOngoing(true)
                        .setProgress(100, step.percent ?: 0, step.percent == null)
                    // Android 16 may keep a download the user asked for in sight.
                    builder.extras.putBoolean("android.requestPromotedOngoing", true)
                } else if (step.failure != DownloadFailure.Network) {
                    action(R.string.common_try_again, ACTION_RETRY, 1)
                }
                action(R.string.common_cancel, ACTION_NOT_NOW, 2)
            }

            OfferStep.Reading -> builder.setOngoing(true).setProgress(0, 0, true)

            OfferStep.Failed -> {
                action(R.string.common_try_again, ACTION_RETRY, 1)
                action(R.string.common_cancel, ACTION_NOT_NOW, 2)
            }

            is OfferStep.Done -> {
                builder.setAutoCancel(true)
                action(R.string.common_copy, ACTION_COPY, 3)
            }
        }
        return builder.build()
    }

    /** A still globe in the colours of the system's notifications, with the progress of a download. */
    private fun globe(context: Context, step: OfferStep): Bitmap {
        val night = context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
        val downloading = step as? OfferStep.Downloading
        return globeBitmap(
            44f,
            context.resources.displayMetrics.density,
            isLight = night != Configuration.UI_MODE_NIGHT_YES,
            GlobeShape(
                progress = downloading?.let { (it.percent ?: 0) / 100f },
                isColourless = downloading?.failure != null
            )
        )
    }

    fun show(context: Context, offer: LanguageOffer) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.notify(DictationService.NOTIFICATION_ID, build(context, offer))
    }

    fun cancel(context: Context) {
        context.getSystemService(NotificationManager::class.java).cancel(DictationService.NOTIFICATION_ID)
    }

    private fun ensureChannel(context: Context): String {
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(
                DictationService.CHANNEL,
                context.getString(R.string.notification_channel),
                NotificationManager.IMPORTANCE_LOW
            )
        )
        return DictationService.CHANNEL
    }

    private fun broadcast(context: Context, action: String, code: Int): PendingIntent {
        val intent = Intent(context, OfferNotificationReceiver::class.java).setAction(action)
        return PendingIntent.getBroadcast(
            context,
            code,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }
}

/** Handles button taps and swipe-dismiss on the dictation notification's language offer. */
class OfferNotificationReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val dictation = context.app.dictation
        when (intent.action) {
            OfferNotification.ACTION_ADD -> dictation.acceptOffer()
            OfferNotification.ACTION_NOT_NOW -> dictation.declineOffer()
            OfferNotification.ACTION_RETRY -> dictation.retryOffer()
            OfferNotification.ACTION_COPY -> dictation.copyOffer()
            OfferNotification.ACTION_DISMISS -> dictation.endOffer()
        }
    }
}
