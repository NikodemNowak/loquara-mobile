package io.loquara.mobile.speech

import io.loquara.mobile.FakeSpeechCore
import io.loquara.mobile.settings.SettingsStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class LanguagePacksTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val core = FakeSpeechCore()
    private val settings by lazy { SettingsStore(folder.root.resolve("settings.json")) }
    private val packs by lazy { LanguagePacks(core, settings, CoroutineScope(UnconfinedTestDispatcher())) }

    @Test
    fun `adding languages downloads their packs once`() {
        packs.add(listOf("pl", "cs", "en"))
        assertEquals(listOf("pl-cs-sk", "en"), core.downloaded)
        assertEquals(PacksState(installed = setOf("pl-cs-sk", "en")), packs.state.value)
        assertEquals(listOf("pl", "cs", "en"), packs.usableLanguages())
    }

    @Test
    fun `a failed download can be tried again`() {
        core.downloadFailure = DownloadFailure.Network
        packs.add(listOf("pl"))
        assertEquals(Download.Failed(DownloadFailure.Network), packs.downloadOf("pl"))
        assertEquals(emptyList<String>(), packs.usableLanguages())

        core.downloadFailure = null
        packs.downloadMissing()
        assertNull(packs.downloadOf("pl"))
        assertEquals(listOf("pl"), packs.usableLanguages())
    }

    @Test
    fun `only a lost connection goes on when the internet is back`() {
        core.downloadFailure = DownloadFailure.Network
        packs.add(listOf("pl"))
        core.downloadFailure = null
        packs.onConnected()
        assertEquals(listOf("pl"), packs.usableLanguages())

        core.downloadFailure = DownloadFailure.Storage
        packs.add(listOf("en"))
        core.downloadFailure = null
        packs.onConnected()
        assertEquals(Download.Failed(DownloadFailure.Storage), packs.downloadOf("en"))
    }

    @Test
    fun `removing a language cancels its download`() {
        core.duringDownload = { packs.remove("pl") }
        packs.add(listOf("pl"))
        assertEquals(emptyList<String>(), core.downloaded)
        assertEquals(PacksState(installed = emptySet()), packs.state.value)
    }

    @Test
    fun `removing a language keeps a pack that another one needs`() {
        packs.add(listOf("pl", "cs"))
        packs.remove("pl")
        assertEquals(setOf("pl-cs-sk"), core.installed)
        packs.remove("cs")
        assertEquals(emptySet<String>(), core.installed)
    }

    @Test
    fun `a language removed for now keeps its files and comes back to its place`() {
        packs.add(listOf("pl", "en"))
        settings.update { it.copy(language = "pl") }
        val before = settings.settings.value

        packs.removeForNow("pl")
        assertEquals(listOf("en"), settings.settings.value.languages)
        assertEquals(setOf("pl-cs-sk", "en"), core.installed)
        packs.restore("pl", before)
        assertEquals(before, settings.settings.value)

        packs.removeForNow("pl")
        packs.removeForNow("en")
        assertEquals("the first one cannot be taken back any more", setOf("en"), core.installed)
        packs.forgetRemoved()
        assertEquals(emptySet<String>(), core.installed)
    }

    @Test
    fun `only the chosen language is used when it is ready`() {
        packs.add(listOf("pl", "en"))
        settings.update { it.copy(language = "en") }
        assertEquals(listOf("en"), packs.usableLanguages())
    }
}
