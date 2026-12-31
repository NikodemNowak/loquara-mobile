package io.loquara.mobile.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class BlockTest {
    private val phrase = "Twenty letters here. ".repeat(5).trim()

    @Test
    fun `a short text is one block`() {
        assertEquals(listOf(Block(emptyList())), Block.of(emptyList()))
        assertEquals(listOf(Block(listOf("One.", "tw"))), Block.of(listOf("One.", "tw")))
        assertEquals(1, Block.of(listOf(phrase.repeat(3) + "\n\n" + phrase)).size)
    }

    @Test
    fun `blocks stay as they are when the text grows`() {
        val phrases = List(2_000) { "$it $phrase" }
        val all = Block.of(phrases)
        assertEquals(phrases, all.flatMap { it.phrases })
        assertTrue(all.size > 100)
        for (size in listOf(1, 13, 500, 1_999)) {
            val blocks = Block.of(phrases.take(size))
            assertEquals(all.take(blocks.size - 1), blocks.dropLast(1))
        }
    }

    @Test
    fun `a long note is divided between paragraphs`() {
        val text = List(200) { "$it $phrase" }.joinToString("\n\n")
        val blocks = Block.of(listOf(text))
        assertEquals(text, blocks.joinToString("\n\n") { it.phrases.single() })
        assertEquals(blocks.size - 1, blocks.count { it.isApart })
    }
}
