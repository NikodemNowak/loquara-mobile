package io.loquara.mobile.dictation

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import io.loquara.mobile.MainActivity
import io.loquara.mobile.R
import io.loquara.mobile.app
import io.loquara.mobile.ui.size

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
        val channel = ensureChannel(context)
        val heard = context.getString(R.string.offer_heard, offer.languageName)
        val builder = NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_mark)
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

        return when (val step = offer.step) {
            OfferStep.Asking -> {
                val addLabel = if (offer.downloadBytes > 0) {
                    context.getString(R.string.offer_add_size, size(context, offer.downloadBytes))
                } else {
                    context.getString(R.string.offer_add)
                }
                builder
                    .setContentTitle(heard)
                    .setOngoing(false)
                    .setAutoCancel(false)
                    .addAction(0, addLabel, broadcast(context, ACTION_ADD, 1))
                    .addAction(0, context.getString(R.string.offer_not_now), broadcast(context, ACTION_NOT_NOW, 2))
                    .build()
            }

            is OfferStep.Downloading -> {
                val failure = step.failure
                if (failure != null) {
                    val reason = context.getString(failure.message)
                    builder
                        .setContentTitle(heard)
                        .setContentText(reason)
                        .setStyle(NotificationCompat.BigTextStyle().bigText(reason))
                        .setOngoing(false)
                        .setAutoCancel(false)
                        .addAction(0, context.getString(R.string.common_try_again), broadcast(context, ACTION_RETRY, 1))
                        .addAction(
                            0,
                            context.getString(R.string.common_cancel),
                            broadcast(context, ACTION_NOT_NOW, 2)
                        )
                        .build()
                } else {
                    val text = step.percent?.let { context.getString(R.string.languages_downloading, "$it") }
                        ?: context.getString(R.string.languages_waiting)
                    builder
                        .setContentTitle(heard)
                        .setContentText(text)
                        .setOngoing(true)
                        .setProgress(100, step.percent ?: 0, step.percent == null)
                        .addAction(
                            0,
                            context.getString(R.string.common_cancel),
                            broadcast(context, ACTION_NOT_NOW, 2)
                        )
                        .build()
                }
            }

            OfferStep.Reading ->
                builder
                    .setContentTitle(context.getString(R.string.offer_reading))
                    .setOngoing(true)
                    .setProgress(0, 0, true)
                    .build()

            is OfferStep.Done ->
                builder
                    .setContentTitle(context.getString(R.string.offer_done))
                    .setContentText(step.text)
                    .setStyle(NotificationCompat.BigTextStyle().bigText(step.text))
                    .setOngoing(false)
                    .setAutoCancel(true)
                    .addAction(0, context.getString(R.string.common_copy), broadcast(context, ACTION_COPY, 3))
                    .build()
        }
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
