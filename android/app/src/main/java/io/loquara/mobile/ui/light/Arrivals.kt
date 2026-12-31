package io.loquara.mobile.ui.light

/**
 * Which words of a growing text came when.
 *
 * Recognition may still correct what it wrote. Only words that lengthen the text arrive; corrected ones
 * simply stand there.
 */
internal data class Arrivals(val groups: List<Group> = emptyList()) {
    /** @property birth in nanoseconds, [UNBORN] until the first frame that shows it, null once it has settled */
    data class Group(val words: Int, val birth: Long?)

    val isMoving get() = groups.any { it.birth != null }

    /** The text has [words] words now. New ones come at [birth], or were always there. */
    fun follow(words: Int, birth: Long?): Arrivals {
        val missing = words - groups.sumOf { it.words }
        if (missing > 0) return Arrivals(groups + Group(missing, birth))
        var rest = words
        return Arrivals(
            groups.mapNotNull { group ->
                val kept = minOf(rest, group.words)
                rest -= kept
                if (kept == 0) null else group.copy(words = kept)
            }
        )
    }

    /** The frame at [now] shows all words. Those that came more than [longest] ago have settled. */
    fun advance(now: Long, longest: Long): Arrivals {
        val born = groups.map { if (it.birth == UNBORN) it.copy(birth = now) else it }
        val old = born.takeWhile { it.birth == null || it.birth <= now - longest }
        if (old.isEmpty()) return Arrivals(born)
        return Arrivals(listOf(Group(old.sumOf { it.words }, null)) + born.drop(old.size))
    }

    companion object {
        const val UNBORN = Long.MAX_VALUE

        fun join(phrases: List<String>): String = phrases.fold("") { text, phrase ->
            val isApart = text.isEmpty() || text.last().isWhitespace() || phrase.firstOrNull()?.isWhitespace() != false
            if (isApart) text + phrase else "$text $phrase"
        }

        /** Where every word of [text] ends, with the space after it. */
        fun wordEnds(text: String): List<Int> = text.indices
            .filter { it > 0 && text[it - 1].isWhitespace() && !text[it].isWhitespace() }
            .plus(if (text.isEmpty()) emptyList() else listOf(text.length))
    }
}
