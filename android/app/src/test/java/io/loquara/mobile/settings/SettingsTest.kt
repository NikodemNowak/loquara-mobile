package io.loquara.mobile.settings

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
class SettingsTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val settings = Settings(languages = listOf("pl", "en"))

    @Test
    fun `detects among several languages unless one is chosen`() {
        assertTrue(settings.detectsLanguage)
        assertEquals(listOf("pl", "en"), settings.activeLanguages)
        assertEquals(listOf("en"), settings.copy(language = "en").activeLanguages)
        assertFalse(settings.withoutLanguage("en").detectsLanguage)
    }

    @Test
    fun `switches through all languages and back to detection`() {
        val choices = generateSequence(settings) { it.withNextLanguage() }.take(4).map { it.language }.toList()
        assertEquals(listOf(null, "pl", "en", null), choices)
        assertNull(Settings(languages = listOf("pl")).withNextLanguage().language)
    }

    @Test
    fun `removing the chosen language returns to detection`() {
        assertNull(settings.copy(language = "en").withoutLanguage("en").language)
        assertEquals("pl", settings.copy(language = "pl").withoutLanguage("en").language)
    }

    @Test
    fun `vocabulary has no duplicates or stray spaces`() {
        val terms = settings.withTerm("  Jan   Kowalski ").withTerm("jan kowalski").withTerm(" ").withTerm("Łódź")
        assertEquals(listOf("Jan Kowalski", "Łódź"), terms.vocabulary)
        assertEquals(listOf("Łódź"), terms.withoutTerm("Jan Kowalski").vocabulary)
    }

    @Test
    fun `settings survive a restart`() {
        val file = folder.root.resolve("settings.json")
        val changed = Settings(
            listOf("pl", "en"),
            "en",
            listOf("Łódź"),
            copyNotes = false,
            onboarded = true,
            microphone = MicrophoneChoice.Headset,
            style = TextStyle.Message,
            theme = ThemeChoice.Light,
            autoStartKeyboard = true
        )
        SettingsStore(file).update { changed }
        assertEquals(changed, SettingsStore(file).settings.value)
    }

    @Test
    fun `an older file keeps what it has`() {
        val old = Settings.fromJson("""{"languages": ["pl"], "copyNotes": false}""")
        assertEquals(
            Settings(listOf("pl"), copyNotes = false, theme = ThemeChoice.System, autoStartKeyboard = false),
            old
        )
    }

    @Test
    fun `a damaged file means default settings`() {
        val file = folder.root.resolve("settings.json").apply { writeText("{") }
        assertEquals(Settings(), SettingsStore(file).settings.value)
    }
}
