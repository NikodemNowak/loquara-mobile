package io.loquara.mobile.dictation

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Text dictated with the keyboard, on its way into the field. It goes only to the field it was
 * dictated for, once and soon, so it never appears where the user does not expect it.
 */
class PendingText {
    private var id = 0L

    /** The field that the text is for, if any. */
    var target: Any? = null
        private set
    private var text: String? = null
    private var offeredAt = 0L
    private val waiting = MutableStateFlow(false)

    /** Whether there is text that did not get into its field yet. */
    val isWaiting: StateFlow<Boolean> = waiting.asStateFlow()

    /** The next text is for [target], a visit of the user to a field, or only makes a note when null. */
    @Synchronized
    fun expect(target: Any?) {
        clear()
        this.target = target
    }

    @Synchronized
    fun offer(id: Long, text: String, now: Long) {
        if (target == null) return
        this.id = id
        this.text = text
        offeredAt = now
        waiting.value = true
    }

    /** Passes the text meant for [target] to [insert] and forgets it if that succeeds. */
    @Synchronized
    fun deliver(target: Any?, now: Long, insert: (String) -> Boolean) {
        val offered = text ?: return
        if (now - offeredAt !in 0..MAX_AGE_MS) {
            clear()
        } else if (target == this.target && insert(offered)) {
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
        waiting.value = false
    }

    companion object {
        const val MAX_AGE_MS = 2 * 60 * 1000L
    }
}
