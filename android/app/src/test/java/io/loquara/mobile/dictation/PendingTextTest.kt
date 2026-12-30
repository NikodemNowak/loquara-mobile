package io.loquara.mobile.dictation

import org.junit.Assert.assertEquals
import org.junit.Test

class PendingTextTest {
    private val pending = PendingText()
    private val inserted = mutableListOf<String>()

    @Test
    fun `text is inserted exactly once`() {
        pending.offer(1, "hello", now = 0)
        repeat(3) { pending.deliver(now = 10, inserted::add) }
        assertEquals(listOf("hello"), inserted)
    }

    @Test
    fun `text waits until it can be inserted`() {
        pending.offer(1, "hello", now = 0)
        pending.deliver(now = 10) { false }
        pending.deliver(now = 20, inserted::add)
        assertEquals(listOf("hello"), inserted)
    }

    @Test
    fun `old or deleted text is not inserted`() {
        pending.offer(1, "old", now = 0)
        pending.deliver(now = PendingText.MAX_AGE_MS + 1, inserted::add)
        pending.offer(2, "deleted", now = 0)
        pending.forget(2)
        pending.deliver(now = 10, inserted::add)
        assertEquals(emptyList<String>(), inserted)
    }
}
