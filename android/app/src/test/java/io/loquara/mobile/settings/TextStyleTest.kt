package io.loquara.mobile.settings

import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class TextStyleTest {
    private val text = "Kup mleko. Zadzwoń do Łucji."

    @Test
    fun `a message has no last full stop`() {
        assertEquals("Kup mleko. Zadzwoń do Łucji", TextStyle.Message.apply(text))
        assertEquals("No nie wiem...", TextStyle.Message.apply("No nie wiem..."))
        assertEquals("Idziesz?", TextStyle.Message.apply("Idziesz?"))
        assertEquals("", TextStyle.Message.apply(""))
    }

    @Test
    fun `a list has every sentence on its own line`() {
        assertEquals("- Kup mleko.\n- Zadzwoń do Łucji.", TextStyle.List.apply(text))
    }

    @Test
    fun `keeps apart from the text before`() {
        assertEquals(text, TextStyle.Plain.insertion(text, null))
        assertEquals(text, TextStyle.Plain.insertion(text, ' '))
        assertEquals(" $text", TextStyle.Plain.insertion(text, '.'))
        assertEquals("\n- Tak.", TextStyle.List.insertion("Tak.", ' '))
        assertEquals("- Tak.", TextStyle.List.insertion("Tak.", '\n'))
    }
}
