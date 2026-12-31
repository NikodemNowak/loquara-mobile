package io.loquara.mobile.speech

import io.loquara.mobile.testCatalogue
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class CatalogueTest {
    private val catalogue = testCatalogue

    @Test
    fun `one pack serves several languages`() {
        assertEquals(listOf("pl-cs-sk", "en"), catalogue.missingPacks(listOf("pl", "cs", "en"), emptySet()))
        assertEquals(emptyList<String>(), catalogue.missingPacks(listOf("cs"), setOf("pl-cs-sk")))
        assertTrue(catalogue.isReady("cs", setOf("pl-cs-sk")))
        assertFalse(catalogue.isReady("en", setOf("pl-cs-sk")))
    }

    @Test
    fun `a pack is unused when its last language goes`() {
        val installed = setOf("pl-cs-sk", "en")
        assertEquals(emptyList<String>(), catalogue.unusedPacks(listOf("cs", "en"), installed))
        assertEquals(listOf("pl-cs-sk"), catalogue.unusedPacks(listOf("en"), installed))
    }

    @Test
    fun `the first download includes the shared files`() {
        assertEquals(42_000_000, catalogue.downloadBytes(listOf("pl-cs-sk"), emptySet()))
        assertEquals(32_000_000, catalogue.downloadBytes(listOf("en"), setOf("pl-cs-sk")))
        assertEquals(0, catalogue.downloadBytes(emptyList(), emptySet()))
    }

    @Test
    fun `suggests the languages of the phone`() {
        fun suggested(vararg tags: String) = catalogue.suggested(tags.map(Locale::forLanguageTag))
        assertEquals(listOf("pl", "en"), suggested("pl-PL", "en-GB", "en-US"))
        assertEquals(listOf("zh-Hans"), suggested("zh-CN"))
        assertEquals(listOf("zh-Hant"), suggested("zh-TW"))
        assertEquals(listOf("zh-Hant"), suggested("zh-Hant-CN"))
        assertEquals(listOf("en"), suggested("xx"))
    }

    @Test
    fun `languages have readable names`() {
        val polish = catalogue.language("pl")!!
        assertEquals("Polish", polish.displayName(Locale.ENGLISH))
        assertEquals("Polski", polish.nativeName())
        assertEquals("ZH", catalogue.language("zh-Hant")!!.shortName())
    }
}
