package io.loquara.mobile.introduction

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import io.loquara.mobile.settings.SettingsStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class IntroductionTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val preferences =
        ApplicationProvider.getApplicationContext<Context>().getSharedPreferences("test", Context.MODE_PRIVATE)
    private val settings by lazy { SettingsStore(folder.root.resolve("settings.json")) }
    private var unneeded = emptySet<Step>()

    /** As after a start of the app. */
    private fun introduction() = Introduction(settings, preferences) { it !in unneeded }

    @Test
    fun `whoever only goes on sees every step once`() {
        val introduction = introduction()
        val seen = generateSequence(introduction.step) {
            introduction.next()
            introduction.step
        }.toList()
        assertEquals(Step.entries, seen)
        assertTrue(settings.settings.value.onboarded)
        assertNull(introduction().step)
    }

    @Test
    fun `closing the app keeps the place`() {
        introduction().next()
        introduction().next()
        assertEquals(Step.Microphone, introduction().step)
        introduction().back()
        assertEquals(Step.Languages, introduction().step)
    }

    @Test
    fun `steps with nothing to ask are left out in both directions`() {
        unneeded = setOf(Step.Microphone, Step.Tile)
        val introduction = introduction()
        repeat(3) { introduction.next() }
        assertEquals(Step.Trial, introduction.step)
        introduction.back()
        assertEquals(Step.Keyboard, introduction.step)
        introduction.back()
        assertEquals(Step.Languages, introduction.step)
        repeat(3) { introduction.back() }
        assertEquals(Step.Welcome, introduction.step)
    }

    @Test
    fun `an update does not show it again, but the settings can`() {
        settings.update { it.copy(onboarded = true) }
        val introduction = introduction()
        assertNull(introduction.step)
        introduction.next()
        assertNull(introduction.step)
        introduction.restart()
        assertEquals(Step.Welcome, introduction().step)
        introduction.finish()
        assertNull(introduction().step)
        assertFalse(preferences.contains("step"))
    }
}
