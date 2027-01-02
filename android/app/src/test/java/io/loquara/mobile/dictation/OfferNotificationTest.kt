package io.loquara.mobile.dictation

import android.app.Notification
import android.content.Context
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.ui.TestApp
import java.util.Locale
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(application = TestApp::class, qualifiers = "en-rUS")
class OfferNotificationTest {
    private val context: Context = ApplicationProvider.getApplicationContext()

    @After
    fun tearDown() {
        (context as TestApp).notes.close()
    }

    @Test
    fun `asking notification shows language and two actions`() {
        val offer = LanguageOffer("de", "German", 35_000_000L, OfferSurface.Notification, OfferStep.Asking)
        val notification = OfferNotification.build(context, offer)
        assertEquals("Was that German?", notification.extras.getString(Notification.EXTRA_TITLE))
        assertEquals(listOf("Yes, add", "No"), notification.actions.map { it.title.toString() })
        assertNotNull(notification.deleteIntent)
    }

    @Test
    fun `asking notification omits size when pack is already installed`() {
        val offer = LanguageOffer("cs", "Czech", 0L, OfferSurface.Notification, OfferStep.Asking)
        val notification = OfferNotification.build(context, offer)
        assertEquals(listOf("Yes, add", "No"), notification.actions.map { it.title.toString() })
    }

    @Test
    fun `downloading and failed notifications report progress and retry`() {
        val running = LanguageOffer(
            "de",
            "German",
            35_000_000L,
            OfferSurface.Notification,
            OfferStep.Downloading(percent = 42)
        )
        val progress = OfferNotification.build(context, running)
        assertEquals("Downloading German", progress.extras.getString(Notification.EXTRA_TITLE))
        assertEquals(42, progress.extras.getInt(Notification.EXTRA_PROGRESS))
        assertEquals(100, progress.extras.getInt(Notification.EXTRA_PROGRESS_MAX))
        assertEquals(listOf("Cancel"), progress.actions.map { it.title.toString() })

        val failed = LanguageOffer(
            "de",
            "German",
            35_000_000L,
            OfferSurface.Notification,
            OfferStep.Downloading(percent = null, failure = DownloadFailure.Network)
        )
        val retry = OfferNotification.build(context, failed)
        assertEquals("offline it goes on by itself", listOf("Cancel"), retry.actions.map { it.title.toString() })

        val full = failed.copy(step = OfferStep.Downloading(percent = null, failure = DownloadFailure.Storage))
        val again = OfferNotification.build(context, full)
        assertEquals(listOf("Try again", "Cancel"), again.actions.map { it.title.toString() })
    }

    @Test
    fun `reading and done notifications use standard actions`() {
        val reading = LanguageOffer("de", "German", 35_000_000L, OfferSurface.Notification, OfferStep.Reading)
        val readingNotification = OfferNotification.build(context, reading)
        assertEquals("Reading it again", readingNotification.extras.getString(Notification.EXTRA_TITLE))
        assertTrue(readingNotification.extras.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE))

        val done = LanguageOffer(
            "de",
            "German",
            35_000_000L,
            OfferSurface.Notification,
            OfferStep.Done("Guten Tag.", noteId = 1)
        )
        val doneNotification = OfferNotification.build(context, done)
        assertEquals("Saved as a new note", doneNotification.extras.getString(Notification.EXTRA_TITLE))
        assertEquals("Guten Tag.", doneNotification.extras.getString(Notification.EXTRA_TEXT))
        assertEquals(listOf("Copy"), doneNotification.actions.map { it.title.toString() })
    }

    @Test
    fun `polish notification uses lowercase language name`() {
        val config = context.resources.configuration
        config.setLocale(Locale.forLanguageTag("pl-PL"))
        val polish = context.createConfigurationContext(config)
        val offer = LanguageOffer("de", "niemiecki", 35_000_000L, OfferSurface.Notification, OfferStep.Asking)
        val notification = OfferNotification.build(polish, offer)
        assertEquals("Czy to był niemiecki?", notification.extras.getString(Notification.EXTRA_TITLE))
        assertEquals(listOf("Tak, dodaj", "Nie"), notification.actions.map { it.title.toString() })
    }

    @Test
    fun `receiver handles dismiss cleanly`() {
        val receiver = OfferNotificationReceiver()
        receiver.onReceive(context, Intent(OfferNotification.ACTION_DISMISS))
    }
}
