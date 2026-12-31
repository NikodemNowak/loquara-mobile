package io.loquara.mobile.ui

import android.content.Context
import android.text.format.DateUtils
import android.text.format.Formatter
import androidx.annotation.StringRes
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.dictation.Ending
import io.loquara.mobile.settings.MicrophoneChoice
import io.loquara.mobile.settings.TextStyle
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.speech.SoundAdvice
import java.time.Instant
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
        DictationError.NothingRecognized -> R.string.error_nothing_recognized
        DictationError.NotSaved -> R.string.error_not_saved
        DictationError.RecognitionFailed -> R.string.error_recognition
    }

@get:StringRes
val Ending.message: Int
    get() = when (this) {
        Ending.LimitReached -> R.string.ending_limit
        Ending.DiskFull -> R.string.ending_disk_full
        Ending.MicrophoneLost -> R.string.ending_microphone_lost
    }

@get:StringRes
val DownloadFailure.message: Int
    get() = when (this) {
        DownloadFailure.Network -> R.string.error_network
        DownloadFailure.Storage -> R.string.error_storage
        DownloadFailure.Cancelled, DownloadFailure.Other -> R.string.error_download
    }

@get:StringRes
val SoundAdvice.message: Int
    get() = when (this) {
        SoundAdvice.Silent -> R.string.advice_silent
        SoundAdvice.TooQuiet -> R.string.advice_too_quiet
        SoundAdvice.TooNoisy -> R.string.advice_too_noisy
        SoundAdvice.TooLoud -> R.string.advice_too_loud
    }

@get:StringRes
val MicrophoneChoice.title: Int
    get() = when (this) {
        MicrophoneChoice.Automatic -> R.string.microphone_automatic
        MicrophoneChoice.Phone -> R.string.microphone_phone
        MicrophoneChoice.Headset -> R.string.microphone_headset
    }

@get:StringRes
val TextStyle.title: Int
    get() = when (this) {
        TextStyle.Plain -> R.string.style_plain
        TextStyle.Message -> R.string.style_message
        TextStyle.List -> R.string.style_list
    }

/** The time for today, the day for the rest. */
fun whenMade(context: Context, millis: Long, today: LocalDate = LocalDate.now()): String {
    val day = dayOf(millis)
    return when (day) {
        today -> DateUtils.formatDateTime(context, millis, DateUtils.FORMAT_SHOW_TIME)
        today.minusDays(1) -> context.getString(R.string.notes_yesterday)
        else -> DateUtils.formatDateTime(context, millis, DateUtils.FORMAT_SHOW_DATE or yearOf(day, today))
    }
}

fun dayAndTime(context: Context, millis: Long): String = DateUtils.formatDateTime(
    context,
    millis,
    DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME or yearOf(dayOf(millis), LocalDate.now())
)

private fun dayOf(millis: Long) = Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault()).toLocalDate()

/** Only a past year is worth telling. */
private fun yearOf(day: LocalDate, today: LocalDate) =
    if (day.year == today.year) DateUtils.FORMAT_NO_YEAR else DateUtils.FORMAT_SHOW_YEAR

fun duration(millis: Long): String = String.format(Locale.getDefault(), "%d:%02d", millis / 60_000, millis / 1000 % 60)

fun size(context: Context, bytes: Long): String = Formatter.formatShortFileSize(context, bytes)
