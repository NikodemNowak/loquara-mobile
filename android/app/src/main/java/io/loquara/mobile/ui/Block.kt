package io.loquara.mobile.ui

/**
 * A long text in pieces that are laid out one by one, so that hours of it cost no more than a few minutes.
 *
 * @property isApart an empty line follows
 */
data class Block(val phrases: List<String>, val isApart: Boolean = false) {
    companion object {
        /** Enough to fill a phone. A block ends with the phrase that gets there, and stays as it is. */
        private const val LENGTH = 1_200

        /** The text of [phrases], which grows at its end. There is always at least one block. */
        fun of(phrases: List<String>): List<Block> {
            val note = phrases.singleOrNull()
            if (note != null && note.length > 2 * LENGTH) return ofNote(note)
            return phrases.inGroups().map { Block(it) }.ifEmpty { listOf(Block(emptyList())) }
        }

        /** A finished note has paragraphs. */
        private fun ofNote(text: String): List<Block> {
            val groups = text.split(PARAGRAPH).inGroups()
            return groups.mapIndexed { index, paragraphs ->
                Block(listOf(paragraphs.joinToString(PARAGRAPH)), isApart = index < groups.lastIndex)
            }
        }

        private fun List<String>.inGroups(): List<List<String>> {
            val groups = mutableListOf<List<String>>()
            var (start, length) = 0 to 0
            forEachIndexed { index, text ->
                length += text.length
                if (length < LENGTH) return@forEachIndexed
                groups += subList(start, index + 1)
                start = index + 1
                length = 0
            }
            if (start < size) groups += subList(start, size)
            return groups
        }

        private const val PARAGRAPH = "\n\n"
    }
}
