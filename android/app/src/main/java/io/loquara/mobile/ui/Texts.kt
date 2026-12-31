package io.loquara.mobile.ui

import android.content.Context
import android.text.format.DateUtils
import android.text.format.Formatter
import io.loquara.mobile.R
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.util.Locale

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
