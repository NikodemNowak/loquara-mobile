package io.loquara.mobile.ui

import android.content.Context
import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.annotation.StringRes
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.settings.Settings
import io.loquara.mobile.speech.Catalogue
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.DownloadFailure
import java.time.LocalDate
import java.time.ZoneId
import java.util.Locale

@get:StringRes
val DictationError.message: Int
    get() = when (this) {
        DictationError.MicrophoneDenied -> R.string.error_microphone_denied
        DictationError.MicrophoneBlocked -> R.string.error_microphone_blocked
        DictationError.MicrophoneFailed -> R.string.error_microphone_failed
        DictationError.NoLanguage -> R.string.error_no_language
        DictationError.LanguageNotReady -> R.string.languages_preparing
        DictationError.NoSpeech -> R.string.error_no_speech
        DictationError.RecognitionFailed -> R.string.error_recognition
    }

fun Download.describe(context: Context): String = when (this) {
    Download.Waiting -> context.getString(R.string.languages_waiting)
    is Download.Running -> context.getString(R.string.languages_downloading, "${(fraction * 100).toInt()}")
    is Download.Failed -> context.getString(
        when (failure) {
            DownloadFailure.Network -> R.string.error_network
            DownloadFailure.Storage -> R.string.error_storage
            DownloadFailure.Cancelled, DownloadFailure.Other -> R.string.error_download
        }
    )
}

/** The names of the languages dictated in now, e.g. "Polish, English". */
fun Settings.activeLanguageNames(catalogue: Catalogue): String =
    activeLanguages.mapNotNull { catalogue.language(it)?.displayName() }.joinToString()

/** For tight places: the language, or "Auto". */
fun Settings.languageLabel(context: Context, catalogue: Catalogue): String = if (detectsLanguage) {
    context.getString(R.string.languages_auto_short)
} else {
    activeLanguages.firstOrNull()?.let { catalogue.language(it)?.shortName() }.orEmpty()
}

fun LocalDate.describe(context: Context, today: LocalDate = LocalDate.now()): String = when (this) {
    today -> context.getString(R.string.notes_today)
    today.minusDays(1) -> context.getString(R.string.notes_yesterday)
    else -> DateUtils.formatDateTime(
        context,
        atTime(12, 0).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli(),
        DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_WEEKDAY
    )
}

fun timeOfDay(context: Context, millis: Long): String =
    DateUtils.formatDateTime(context, millis, DateUtils.FORMAT_SHOW_TIME)

fun duration(millis: Long): String = String.format(Locale.getDefault(), "%d:%02d", millis / 60_000, millis / 1000 % 60)

fun size(context: Context, bytes: Long): String = Formatter.formatShortFileSize(context, bytes)
