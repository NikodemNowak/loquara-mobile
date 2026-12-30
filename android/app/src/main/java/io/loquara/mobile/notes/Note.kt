package io.loquara.mobile.notes

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * @property language code of the language that was spoken, empty when unknown
 * @property trace loudness over the recording, drawn as the note's voice trace
 */
data class Note(
    val id: Long,
    val text: String,
    val createdAt: Long,
    val durationMs: Long = 0,
    val language: String = "",
    val trace: VoiceTrace = VoiceTrace.EMPTY
)

data class DayOfNotes(val date: LocalDate, val notes: List<Note>)

/** Notes matching [query], newest first, grouped by the day they were made. */
fun List<Note>.byDay(query: String = "", zone: ZoneId = ZoneId.systemDefault()): List<DayOfNotes> {
    val words = query.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
    return filter { note -> words.all { note.text.contains(it, ignoreCase = true) } }
        .sortedByDescending { it.createdAt }
        .groupBy { Instant.ofEpochMilli(it.createdAt).atZone(zone).toLocalDate() }
        .map { (date, notes) -> DayOfNotes(date, notes) }
}

/** All notes as Markdown, oldest first. */
fun List<Note>.toMarkdown(zone: ZoneId = ZoneId.systemDefault()): String =
    sortedBy { it.createdAt }.joinToString("\n\n", postfix = "\n") { note ->
        val time = Instant.ofEpochMilli(note.createdAt).atZone(zone).toLocalDateTime().withNano(0)
        "## ${time.toLocalDate()} ${time.toLocalTime().toString().take(5)}\n\n${note.text}"
    }
