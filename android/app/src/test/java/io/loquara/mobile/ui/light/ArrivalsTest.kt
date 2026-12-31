package io.loquara.mobile.ui.light

import io.loquara.mobile.ui.light.Arrivals.Group
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ArrivalsTest {
    @Test
    fun `only words that lengthen the text arrive`() {
        val text = Arrivals().follow(2, null).follow(5, Arrivals.UNBORN)
        assertEquals(listOf(Group(2, null), Group(3, Arrivals.UNBORN)), text.groups)
        assertEquals(text, text.follow(5, Arrivals.UNBORN))
        assertEquals(listOf(Group(1, null)), text.follow(1, Arrivals.UNBORN).groups)
        assertEquals(emptyList<Group>(), text.follow(0, null).groups)
    }

    @Test
    fun `words settle after a while and become one group`() {
        val born = Arrivals().follow(2, null).follow(3, Arrivals.UNBORN).advance(100, longest = 10)
        assertEquals(listOf(Group(2, null), Group(1, 100)), born.groups)
        assertTrue(born.isMoving)
        val later = born.follow(4, 105).advance(110, longest = 10)
        assertEquals(listOf(Group(3, null), Group(1, 105)), later.groups)
        assertFalse(later.advance(115, longest = 10).isMoving)
    }

    @Test
    fun `phrases join with one space, and words end after theirs`() {
        assertEquals("Raz dwa. Trzy", Arrivals.join(listOf("Raz dwa.", "Trzy")))
        assertEquals("Raz dwa", Arrivals.join(listOf("Raz ", "dwa")))
        assertEquals(listOf(4, 9, 13), Arrivals.wordEnds("Raz dwa. Trzy"))
        assertEquals(emptyList<Int>(), Arrivals.wordEnds(""))
    }
}
