package io.loquara.mobile.dictation

/**
 * The last dictated text, waiting for the keyboard. It is handed out once, and only shortly after
 * it was spoken, so old text never appears in a field opened much later.
 */
class PendingText {
    private var id = 0L
    private var text: String? = null
    private var offeredAt = 0L

    @Synchronized
    fun offer(id: Long, text: String, now: Long) {
        this.id = id
        this.text = text
        offeredAt = now
    }

    /** Passes the text to [insert] and forgets it if that succeeds. */
    @Synchronized
    fun deliver(now: Long, insert: (String) -> Boolean) {
        val waiting = text ?: return
        val expired = now - offeredAt !in 0..MAX_AGE_MS
        if (expired || insert(waiting)) text = null
    }

    /** Forgets the text of a deleted note. */
    @Synchronized
    fun forget(id: Long) {
        if (this.id == id) text = null
    }

    companion object {
        const val MAX_AGE_MS = 2 * 60 * 1000L
    }
}
