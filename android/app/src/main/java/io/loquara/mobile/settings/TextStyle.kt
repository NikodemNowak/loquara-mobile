package io.loquara.mobile.settings

import android.icu.text.BreakIterator
import androidx.annotation.StringRes
import io.loquara.mobile.R

/** How the keyboard writes down what was said. */
enum class TextStyle(@StringRes val title: Int) {
    Plain(R.string.style_plain),

    /** Like people write to friends: without the last full stop. */
    Message(R.string.style_message),

    /** Every sentence on its own line. */
    List(R.string.style_list);

    fun apply(text: String): String = when (this) {
        Plain -> text

        // Three dots are not a full stop.
        Message -> if (text.lastOrNull() in FULL_STOPS && text.dropLast(1).lastOrNull() != text.last()) {
            text.dropLast(1)
        } else {
            text
        }

        List -> sentences(text).joinToString("\n") { "- $it" }
    }

    /** The styled text with what has to separate it from the character before. */
    fun insertion(text: String, previous: Char?): String {
        val styled = apply(text)
        return when {
            previous == null -> styled
            this == List -> if (previous == '\n') styled else "\n" + styled
            previous.isWhitespace() -> styled
            else -> " $styled"
        }
    }

    private fun sentences(text: String): kotlin.collections.List<String> {
        val breaks = BreakIterator.getSentenceInstance().apply { setText(text) }
        return generateSequence(breaks.first()) { breaks.next().takeIf { it != BreakIterator.DONE } }
            .zipWithNext { from, to -> text.substring(from, to).trim() }
            .filter { it.isNotEmpty() }
            .toList()
    }

    private companion object {
        val FULL_STOPS = setOf('.', '。')
    }
}
