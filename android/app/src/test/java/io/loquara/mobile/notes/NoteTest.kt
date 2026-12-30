package io.loquara.mobile.notes

import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Test

class NoteTest {
    private val zone = ZoneId.of("Europe/Warsaw")

    private fun note(id: Long, time: String, text: String) =
        Note(id, text, LocalDateTime.parse(time).atZone(zone).toInstant().toEpochMilli())

    private val notes = listOf(
        note(1, "2026-12-29T23:59", "Kupić mleko i chleb"),
        note(3, "2026-12-30T08:00", "Zadzwonić do Łucji"),
        note(2, "2026-12-30T00:01", "Mleko już jest")
    )

    @Test
    fun `groups by local day, newest first`() {
        assertEquals(
            listOf(LocalDate.of(2026, 12, 30) to listOf(3L, 2L), LocalDate.of(2026, 12, 29) to listOf(1L)),
            notes.byDay(zone = zone).map { day -> day.date to day.notes.map { it.id } }
        )
    }

    @Test
    fun `finds notes with all words in any order`() {
        fun found(query: String) = notes.byDay(query, zone).flatMap { it.notes }.map { it.id }
        assertEquals(listOf(2L, 1L), found("mleko"))
        assertEquals(listOf(1L), found("chleb  MLEKO"))
        assertEquals(listOf(3L), found("łucji"))
        assertEquals(emptyList<Long>(), found("masło"))
    }

    @Test
    fun `exports as Markdown, oldest first`() {
        assertEquals("## 2026-12-29 23:59\n\nKupić mleko i chleb\n", notes.take(1).toMarkdown(zone))
        assertEquals(
            listOf(
                "## 2026-12-29 23:59",
                "## 2026-12-30 00:01",
                "## 2026-12-30 08:00"
            ),
            notes.toMarkdown(zone).lines().filter {
                it.startsWith("#")
            }
        )
    }

    @Test
    fun `trace has a fixed number of bars up to the loudest moment`() {
        val trace = VoiceTrace.of(List(1000) { if (it < 500) 0.1f else 0.2f }).bars
        assertEquals(VoiceTrace.BARS, trace.size)
        assertEquals(50, trace.first().toInt())
        assertEquals(100, trace.last().toInt())
        assertEquals(VoiceTrace.BARS, VoiceTrace.of(listOf(0.5f, 1f)).bars.size)
        assertEquals(VoiceTrace.EMPTY, VoiceTrace.of(emptyList()))
        assertEquals(VoiceTrace.EMPTY, VoiceTrace.of(listOf(0f, 0f)))
    }
}
