package io.loquara.mobile

import io.loquara.mobile.core.DictationHelpers
import io.loquara.mobile.core.HistoryEntry
import io.loquara.mobile.core.UtterancePacket
import io.loquara.mobile.core.UtteranceQueue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class UtteranceQueueTest {

    @Test
    fun consumeReturnsTextExactlyOncePerUtterance() {
        val queue = UtteranceQueue()
        val packet = queue.enqueue(101L, "  Cześć świecie  ")
        assertNotNull(packet)
        assertEquals("Cześć świecie", packet?.text)

        assertEquals("Cześć świecie", queue.consume())
        assertNull("Second consume must return null to prevent duplicate paste", queue.consume())
        assertNull("Third consume must remain null", queue.consume())
    }

    @Test
    fun enqueueingNewUtteranceAllowsSingleConsumeOfNewText() {
        val queue = UtteranceQueue()
        queue.enqueue(1L, "Pierwsze zdanie")
        assertEquals("Pierwsze zdanie", queue.consume())
        assertNull(queue.consume())

        queue.enqueue(2L, "Drugie zdanie")
        assertEquals("Drugie zdanie", queue.consume())
        assertNull(queue.consume())
    }

    @Test
    fun blankUtteranceIsIgnored() {
        val queue = UtteranceQueue()
        assertNull(queue.enqueue(1L, "   \n\t  "))
        assertNull(queue.consume())
    }

    @Test
    fun clearRemovesPendingUtterance() {
        val queue = UtteranceQueue()
        queue.enqueue(42L, "Do wyczyszczenia")
        queue.clear()
        assertNull(queue.consume())
        assertNull(queue.peek())
    }

    @Test
    fun removeDropsOnlyTheMatchingUtterance() {
        val queue = UtteranceQueue()
        queue.enqueue(5L, "Usunięte z historii")
        queue.remove(4L)
        assertNotNull(queue.peek())
        queue.remove(5L)
        assertNull(queue.peek())
        assertNull(queue.consume())
    }

    @Test
    fun peekAndMarkConsumedPreservesUtteranceUntilCommitted() {
        val queue = UtteranceQueue()
        queue.enqueue(77L, "Tekst do wklejenia")

        // Repeated peeks do not consume the utterance (e.g. when InputConnection is null)
        val p1 = queue.peek()
        val p2 = queue.peek()
        assertNotNull(p1)
        assertEquals(77L, p1?.id)
        assertEquals("Tekst do wklejenia", p1?.text)
        assertFalse(p1?.consumed ?: true)
        assertEquals(p1, p2)

        // Marking a wrong ID must fail and leave the packet unconsumed
        assertFalse(queue.markConsumed(999L))
        assertFalse(queue.peek()?.consumed ?: true)

        // Marking the right ID succeeds once
        assertTrue(queue.markConsumed(77L))
        assertTrue(queue.peek()?.consumed ?: false)
        assertFalse(queue.markConsumed(77L))
        assertNull(queue.consume())
    }

    @Test
    fun oldOrConsumedUtterancesAreNotInsertable() {
        val packet = UtterancePacket(id = 1L, text = "Tekst", createdAtMs = 1_000L)
        assertTrue(packet.isInsertable(nowMs = 1_000L))
        assertTrue(packet.isInsertable(nowMs = 1_000L + UtterancePacket.MAX_INSERT_AGE_MS))
        assertFalse(packet.isInsertable(nowMs = 1_001L + UtterancePacket.MAX_INSERT_AGE_MS))
        assertFalse("A clock moved backwards must not insert", packet.isInsertable(nowMs = 0L))
        assertFalse(packet.copy(consumed = true).isInsertable(nowMs = 1_000L))
    }

    @Test
    fun filterHistoryMatchesCaseInsensitively() {
        val items = listOf(
            HistoryEntry(1L, 1000L, 2000L, 30L, "Spotkanie o 10:00 w Warszawie"),
            HistoryEntry(2L, 2000L, 1500L, 25L, "Kupić mleko i chleb"),
            HistoryEntry(3L, 3000L, 3200L, 50L, "Projekt Loquara Mobile"),
        )

        assertEquals(items, DictationHelpers.filterHistory(items, ""))
        assertEquals(items, DictationHelpers.filterHistory(items, "   "))

        val filtered = DictationHelpers.filterHistory(items, "warszaw")
        assertEquals(1, filtered.size)
        assertEquals(1L, filtered.first().id)

        assertTrue(DictationHelpers.filterHistory(items, "nieistniejący").isEmpty())
    }

    @Test
    fun normalizeAndMergeVocabularyTermsDeduplicatesCaseInsensitively() {
        assertEquals("TinyASR Core", DictationHelpers.normalizeVocabTerm("  TinyASR   Core  "))

        val initial = listOf("Loquara", "TinyASR")
        val afterBlank = DictationHelpers.mergeVocabTerms(initial, "   ")
        assertEquals(initial, afterBlank)

        val afterDuplicate = DictationHelpers.mergeVocabTerms(initial, "  tinyasr ")
        assertEquals(initial, afterDuplicate)

        val afterNew = DictationHelpers.mergeVocabTerms(initial, "  Żółć   Gęślą ")
        assertEquals(listOf("Loquara", "TinyASR", "Żółć Gęślą"), afterNew)
    }

    @Test
    fun formatRealtimeMultiplierAndDuration() {
        assertEquals("65× RT", DictationHelpers.formatRealtimeMultiplier(durationMs = 2600L, decodeMs = 40L))
        assertEquals("1× RT", DictationHelpers.formatRealtimeMultiplier(durationMs = 100L, decodeMs = 500L))
        assertNull(DictationHelpers.formatRealtimeMultiplier(durationMs = 0L, decodeMs = 40L))
        assertNull(DictationHelpers.formatRealtimeMultiplier(durationMs = 2000L, decodeMs = 0L))

        assertEquals("2.4 s", DictationHelpers.formatDurationSeconds(2400L))
    }
}
