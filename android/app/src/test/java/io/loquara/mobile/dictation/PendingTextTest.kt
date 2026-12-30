package io.loquara.mobile.dictation

import org.junit.Assert.assertEquals
import org.junit.Test

class PendingTextTest {
    private val pending = PendingText()
    private val inserted = mutableListOf<String>()

    private fun dictate(target: String?, text: String = "hello") {
        pending.expect(target)
        pending.offer(1, text, now = 0)
    }

    private fun deliver(target: String = CHAT, now: Long = 10) = pending.deliver(target, now, inserted::add)

    @Test
    fun `text is inserted exactly once`() {
        dictate(CHAT)
        repeat(3) { deliver() }
        assertEquals(listOf("hello"), inserted)
    }

    @Test
    fun `text waits until it can be inserted`() {
        dictate(CHAT)
        pending.deliver(CHAT, now = 10) { false }
        deliver()
        assertEquals(listOf("hello"), inserted)
    }

    @Test
    fun `text goes only to the app it was dictated for`() {
        dictate(CHAT)
        deliver("com.example.other")
        assertEquals(emptyList<String>(), inserted)
        deliver()
        assertEquals(listOf("hello"), inserted)
    }

    @Test
    fun `text dictated outside the keyboard stays a note`() {
        dictate(target = null)
        deliver()
        assertEquals(emptyList<String>(), inserted)
    }

    @Test
    fun `old, deleted or cleared text is not inserted`() {
        dictate(CHAT)
        deliver(now = PendingText.MAX_AGE_MS + 1)
        dictate(CHAT)
        pending.forget(1)
        deliver()
        dictate(CHAT)
        pending.clear()
        deliver()
        assertEquals(emptyList<String>(), inserted)
    }

    private companion object {
        const val CHAT = "com.example.chat"
    }
}
