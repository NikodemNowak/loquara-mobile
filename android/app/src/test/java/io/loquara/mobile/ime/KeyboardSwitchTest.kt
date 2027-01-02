package io.loquara.mobile.ime

import androidx.test.core.app.ApplicationProvider
import io.loquara.mobile.ui.TestApp
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(application = TestApp::class)
class KeyboardSwitchTest {
    private val typing = OtherKeyboard("system/.Typing", isSystem = true, isForTyping = true)
    private val voice = OtherKeyboard("system/.Voice", isSystem = true, isForTyping = false)
    private val other = OtherKeyboard("other/.Voice", isSystem = false, isForTyping = false)
    private val all = listOf(voice, typing, other)
    private val app = ApplicationProvider.getApplicationContext<TestApp>()

    @After
    fun tearDown() = app.notes.close()

    @Test
    fun `goes back to the remembered keyboard, even a voice one`() {
        assertEquals(KeyboardStep.To(other.id), keyboardSteps(other.id, all).first())
    }

    @Test
    fun `a removed keyboard is not tried`() {
        val steps = keyboardSteps("gone/.Keyboard", all)
        assertEquals(listOf(KeyboardStep.Previous, KeyboardStep.To(typing.id), KeyboardStep.Picker), steps)
    }

    @Test
    fun `with nothing known or to type with the picker is the last resort`() {
        assertEquals(listOf(KeyboardStep.Previous, KeyboardStep.Picker), keyboardSteps(null, listOf(voice, other)))
    }

    @Test
    fun `remembers the last keyboard that was not ours`() {
        val memory = KeyboardMemory(app)
        memory.note(typing.id)
        memory.note(other.id)
        memory.note("${app.packageName}/.ime.LoquaraImeService")
        memory.note(null)
        assertEquals(other.id, KeyboardMemory(app).previous)
    }
}
