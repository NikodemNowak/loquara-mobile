package io.loquara.mobile.ui

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import com.github.takahirom.roborazzi.captureRoboImage
import io.loquara.mobile.FakeSpeechCore
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.notes.Note
import io.loquara.mobile.notes.VoiceTrace
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.speech.SpeechCore
import io.loquara.mobile.ui.theme.LoquaraTheme
import java.time.LocalDateTime
import java.time.ZoneId
import java.util.Locale
import kotlin.math.abs
import kotlin.math.sin
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.ParameterizedRobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

class TestApp : LoquaraApp() {
    val fakeCore = FakeSpeechCore()

    override fun createCore(): SpeechCore = fakeCore
}

/** Walks through the app in several languages. Pictures land in build/outputs/roborazzi. */
@RunWith(ParameterizedRobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(application = TestApp::class, qualifiers = "w412dp-h915dp-420dpi")
class ScreensTest(private val look: String) {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val app get() = ApplicationProvider.getApplicationContext<TestApp>()

    @Before
    fun setUp() {
        RuntimeEnvironment.setQualifiers("+$look")
        Locale.setDefault(compose.activity.resources.configuration.locales[0])
        compose.activityRule.scenario.recreate()
    }

    private fun show() = compose.setContent {
        LoquaraTheme { LoquaraUi(app, shouldDictate = false, onDictateHandled = {}) }
    }

    private fun text(id: Int) = compose.activity.getString(id)

    private fun picture(name: String) {
        compose.waitForIdle()
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/$look/$name.png")
    }

    private fun useApp() {
        app.packs.add(listOf("pl", "en"))
        compose.waitUntil { app.packs.usableLanguages().size == 2 }
        app.settings.update { it.copy(onboarded = true) }
    }

    private fun addNotes() {
        val now = LocalDateTime.now().withHour(12)
        SAMPLES.forEachIndexed { index, (text, seconds) ->
            val time = now.minusHours(index * 7L + 1).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
            val trace = VoiceTrace.of(List(seconds * 16) { abs(sin(it * 0.21f + index)) * abs(sin(it * 0.047f)) })
            app.notes.add(Note(0, text, time, seconds * 1000L, "en", trace))
        }
    }

    @Test
    fun onboarding() {
        show()
        picture("1-welcome")
        compose.onNodeWithText(text(R.string.common_continue)).performClick()
        picture("2-languages")
    }

    @Test
    fun notes() {
        useApp()
        show()
        picture("3-empty")
        addNotes()
        picture("4-notes")
        compose.onNodeWithText(SAMPLES[0].first).performClick()
        picture("5-note")
    }

    @Test
    fun languages() {
        useApp()
        app.fakeCore.downloadFailure = DownloadFailure.Network
        app.packs.add(listOf("zh-Hans"))
        show()
        compose.onNodeWithContentDescription(text(R.string.settings_title)).performClick()
        picture("6-settings")
        compose.onNodeWithText(text(R.string.languages_title)).performClick()
        picture("7-languages")
        compose.onNodeWithText(text(R.string.languages_add)).performClick()
        picture("8-add-language")
    }

    @Test
    fun recording() {
        useApp()
        app.dictation.onRecordingStarted(android.os.SystemClock.elapsedRealtime())
        repeat(60) { app.dictation.onLevel(abs(sin(it * 0.5f)) * 0.8f) }
        // The clock keeps moving, so the screen never becomes idle.
        compose.mainClock.autoAdvance = false
        show()
        compose.mainClock.advanceTimeBy(1_000)
        compose.onRoot().captureRoboImage("build/outputs/roborazzi/$look/9-recording.png")
    }

    companion object {
        private val SAMPLES = listOf(
            "Ask Marta if we can move Thursday's demo to three, the client lands at noon." to 6,
            "Oat milk, lemons, two cans of chickpeas and something nice for Ola's birthday." to 7,
            "Workshop idea: everyone describes their kitchen with eyes closed, the others draw it." to 9,
            "Parking level three, row F, next to the blue pillar." to 4,
            "The second chapter should start at the station. She already knows about the letter." to 8
        )

        @JvmStatic
        @ParameterizedRobolectricTestRunner.Parameters(name = "{0}")
        fun looks() = listOf("en-rUS-notnight", "pl-rPL-night")
    }
}
