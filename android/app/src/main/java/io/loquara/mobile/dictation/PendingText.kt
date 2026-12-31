package io.loquara.mobile.dictation

/**
 * Text dictated with the keyboard, on its way into the field. It goes only to the app it was
 * dictated for, once and soon, so it never appears where the user does not expect it.
 */
class PendingText {
    private var id = 0L

    /** What the text is meant for. */
    var target: String? = null
        private set
    private var text: String? = null
    private var offeredAt = 0L

    /** A dictation for the app [target] begins, or one that only makes a note when null. */
    @Synchronized
    fun expect(target: String?) {
        this.target = target
        text = null
    }

    @Synchronized
    fun offer(id: Long, text: String, now: Long) {
        if (target == null) return
        this.id = id
        this.text = text
        offeredAt = now
    }

    /** Passes the text meant for [target] to [insert] and forgets it if that succeeds. */
    @Synchronized
    fun deliver(target: String?, now: Long, insert: (String) -> Boolean) {
        val waiting = text ?: return
        if (now - offeredAt !in 0..MAX_AGE_MS) {
            clear()
        } else if (target == this.target && insert(waiting)) {
            clear()
        }
    }

    /** Forgets the text of a deleted note. */
    @Synchronized
    fun forget(id: Long) {
        if (this.id == id) clear()
    }

    @Synchronized
    fun clear() {
        text = null
        target = null
    }

    companion object {
        const val MAX_AGE_MS = 2 * 60 * 1000L
    }
}
