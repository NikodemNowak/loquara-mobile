package io.loquara.mobile.ui

import android.content.ClipboardManager
import android.os.Looper
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.test.core.app.ApplicationProvider
import com.github.takahirom.roborazzi.captureRoboImage
import io.loquara.mobile.FakeSpeechCore
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.dictation.DictationState
import io.loquara.mobile.dictation.Ending
import io.loquara.mobile.dictation.LanguageOffer
import io.loquara.mobile.dictation.OfferStep
import io.loquara.mobile.dictation.OfferSurface
import io.loquara.mobile.dictation.Recorder
import io.loquara.mobile.dictation.Take
import io.loquara.mobile.ime.Keyboard
import io.loquara.mobile.ime.KeyboardActions
import io.loquara.mobile.notes.Note
import io.loquara.mobile.notes.NoteStore
import io.loquara.mobile.notes.VoiceTrace
import io.loquara.mobile.settings.ThemeChoice
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.speech.PacksState
import io.loquara.mobile.speech.SoundAdvice
import io.loquara.mobile.speech.SpeechCore
import io.loquara.mobile.speech.StreamUpdate
import io.loquara.mobile.speech.Transcript
import io.loquara.mobile.ui.light.demoLoudness
import io.loquara.mobile.ui.screens.NoteScreen
import io.loquara.mobile.ui.theme.LoquaraTheme
import io.loquara.mobile.ui.theme.Theme
import java.time.LocalDateTime
import java.time.ZoneId
import java.util.Locale
import java.util.concurrent.CountDownLatch
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.ParameterizedRobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

class TestApp : LoquaraApp() {
    val fakeCore = FakeSpeechCore()

    override fun createCore(): SpeechCore = fakeCore
}

/** Walks through the app in several languages. Pictures land in build/outputs/roborazzi. */
@RunWith(ParameterizedRobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(application = TestApp::class, qualifiers = "w360dp-h800dp-xxhdpi")
class ScreensTest(private val look: String) {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val app get() = ApplicationProvider.getApplicationContext<TestApp>()
    private val isPolish = look.startsWith("pl")
    private val phrases = if (isPolish) {
        listOf("Przełóż spotkanie na wtorek.", "Zapytaj Martę o próbki", "i weź ładowarkę do Łodzi.")
    } else {
        listOf("Move the meeting to Tuesday.", "Ask Marta about the samples", "and bring the charger to Boston.")
    }

    @Before
    fun setUp() {
        RuntimeEnvironment.setQualifiers("+$look")
        Locale.setDefault(compose.activity.resources.configuration.locales[0])
        compose.activityRule.scenario.recreate()
    }

    @After
    fun tearDown() = app.notes.close()

    private fun show() = compose.setContent {
        val settings by app.settings.settings.collectAsStateWithLifecycle()
        LoquaraTheme(settings.theme) { LoquaraUi(app, shouldDictate = false, onDictateHandled = {}) }
    }.also { compose.waitUntil { app.notes.notes.value != null } }

    private fun text(id: Int, vararg values: Any) = compose.activity.getString(id, *values)

    private fun picture(name: String) = compose.onRoot().captureRoboImage("build/outputs/roborazzi/$look/$name.png")

    /** The light of a voice never rests, so time goes on only here. */
    private fun pass(millis: Long, onFrame: (Long) -> Unit = {}) {
        compose.mainClock.autoAdvance = false
        for (time in 0 until millis step FRAME_MS) {
            onFrame(time)
            SystemClock.setCurrentTimeMillis(SystemClock.uptimeMillis() + FRAME_MS)
            shadowOf(Looper.getMainLooper()).idle()
            compose.mainClock.advanceTimeBy(FRAME_MS)
        }
    }

    private fun tap(id: Int) {
        compose.onNode(hasText(text(id)) and hasClickAction()).performClick()
        pass(1_000)
    }

    private fun scrollTo(what: SemanticsMatcher) {
        compose.mainClock.autoAdvance = true
        compose.onNode(hasScrollToNodeAction()).performScrollToNode(what)
        compose.mainClock.autoAdvance = false
    }

    private fun useApp() {
        app.packs.add(listOf("pl", "en"))
        compose.waitUntil { app.packs.usableLanguages().size == 2 }
        app.settings.update { it.copy(onboarded = true, vocabulary = listOf("Loquara", "Łódź", "Marta Wiśniewska")) }
    }

    private fun addNotes() {
        val samples = if (isPolish) POLISH else ENGLISH
        val now = LocalDateTime.now()
        samples.withIndex().reversed().forEach { (index, text) ->
            val time = now.minusMinutes(if (index == 0) 1 else index * 1_300L)
            val trace = VoiceTrace.of(List(100) { demoLoudness((it * 0.05 * 1e9).toLong()) })
            val millis = time.atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
            app.notes.add(Note(0, text, millis, 6_000, if (isPolish) "pl" else "en", trace))
        }
    }

    /** Somebody speaks for [millis], and their words come one phrase after the other. */
    private fun speak(take: Take, millis: Long, advice: SoundAdvice? = null) = pass(millis) { time ->
        app.dictation.onSound(sound(demoLoudness(time * 1_000_000)))
        val phrase = PHRASE_MS.indexOfFirst { it in time until time + FRAME_MS }
        if (phrase >= 0) app.fakeCore.updates += StreamUpdate(listOf(phrases[phrase]), "", advice)
        if (time == 0L) app.fakeCore.updates += StreamUpdate(emptyList(), "", advice)
        if (app.fakeCore.updates.isNotEmpty()) take.hear()
    }

    /** What the recorder would hear at [level]. */
    private fun sound(level: Float): ShortArray {
        var (quiet, loud) = 0 to Short.MAX_VALUE.toInt()
        while (loud - quiet > 1) {
            val middle = (quiet + loud) / 2
            if (Recorder.loudness(ShortArray(8) { middle.toShort() }) < level) quiet = middle else loud = middle
        }
        return ShortArray(8) { loud.toShort() }
    }

    private fun startRecording() = app.dictation.onRecordingStarted(SystemClock.elapsedRealtime())

    private fun startIntroduction() {
        compose.mainClock.autoAdvance = false
        show()
        pass(3_000)
        picture("01-welcome")
        tap(R.string.common_continue)
        picture("02-choose-languages")
    }

    private fun startDownload() {
        compose.onNodeWithText(text(R.string.onboarding_download, "").trim(), substring = true).performClick()
        pass(3_000)
    }

    private fun allowMicrophone() =
        shadowOf(compose.activity.application).grantPermissions(android.Manifest.permission.RECORD_AUDIO)

    /** The packs change on another thread. */
    private fun waitFor(id: Int, vararg values: Any) {
        val end = System.nanoTime() + 5_000_000_000
        while (compose.onAllNodesWithText(text(id, *values), substring = true).fetchSemanticsNodes().isEmpty()) {
            check(System.nanoTime() < end) { "${text(id, *values)} did not appear" }
            Thread.sleep(20)
            pass(100)
        }
        pass(1_000)
    }

    @Test
    fun onboarding() {
        val arrival = CountDownLatch(1)
        app.fakeCore.duringDownload = arrival::await
        startIntroduction()
        startDownload()
        waitFor(R.string.languages_downloading, "50")
        picture("03-microphone")
        allowMicrophone()
        tap(R.string.common_continue)
        picture("04-turn-on-keyboard")
        tap(R.string.onboarding_later)
        picture("05-tile")
        tap(R.string.common_continue)
        picture("05-trial-1-waiting")
        compose.onNodeWithText(text(R.string.onboarding_wait_title)).assertExists()

        arrival.countDown()
        waitFor(R.string.onboarding_try_title)
        picture("05-trial-2-ready")
        val live = startRecording()
        speak(live, 7_000)
        picture("05-trial-3-speaking")
        app.dictation.onTranscribing()
        app.fakeCore.transcript = Transcript(phrases.joinToString(" "), if (isPolish) "pl" else "en")
        app.dictation.transcribe(live)
        pass(3_000)
        compose.onNodeWithText(text(R.string.onboarding_try_done_title)).assertExists()
        picture("05-trial-4-done")
        tap(R.string.record_finish)
        compose.onNodeWithText(phrases.first(), substring = true).assertExists()
        assertNull(app.introduction.step)
    }

    @Test
    fun onboardingWithTroubles() {
        app.fakeCore.downloadFailure = DownloadFailure.Network
        startIntroduction()
        startDownload()
        waitFor(R.string.error_network)
        picture("05-trouble-1-no-internet")
        // Nobody answers the question about the microphone here, as if it were refused later.
        allowMicrophone()
        tap(R.string.common_continue)
        tap(R.string.onboarding_later)
        tap(R.string.common_continue)
        waitFor(R.string.common_try_again)
        picture("05-trouble-2-trial-without-internet")
        app.fakeCore.downloadFailure = DownloadFailure.Storage
        tap(R.string.common_try_again)
        waitFor(R.string.error_storage)
        picture("05-trouble-3-full")
        app.fakeCore.downloadFailure = null
        tap(R.string.common_try_again)
        waitFor(R.string.onboarding_try_title)

        app.dictation.fail(DictationError.NoSpeech)
        pass(1_000)
        compose.onNodeWithText(text(R.string.error_no_speech)).assertExists()
        picture("05-trouble-4-nothing-heard")
        speak(startRecording(), 1_000, SoundAdvice.Silent)
        compose.onNodeWithText(text(R.string.advice_silent)).assertExists()
        picture("05-trouble-5-silent")
        app.dictation.fail(DictationError.MicrophoneDenied)
        pass(1_000)
        compose.onNodeWithText(text(R.string.common_open_settings)).assertExists()
        picture("05-trouble-6-refused")
        tap(R.string.onboarding_later)
        assertNull(app.introduction.step)
    }

    @Test
    fun onboardingWithoutLanguages() {
        allowMicrophone()
        startIntroduction()
        tap(R.string.onboarding_later)
        // The microphone is allowed already, so nobody asks for it.
        compose.onNodeWithText(text(R.string.anywhere_android_keyboard_body)).assertExists()
        tap(R.string.onboarding_later)
        tap(R.string.common_continue)
        picture("05-trouble-7-no-language")
        assertEquals(emptyList<String>(), app.fakeCore.downloaded)
        tap(R.string.onboarding_no_language_choose)
        compose.onNodeWithText(text(R.string.onboarding_languages_title)).assertExists()
    }

    @Test
    fun onboardingAgain() {
        useApp()
        show()
        pass(500)
        compose.onNodeWithContentDescription(text(R.string.settings_title)).performClick()
        pass(1_000)
        scrollTo(hasText(text(R.string.settings_introduction)))
        tap(R.string.settings_introduction)
        compose.onNodeWithText(text(R.string.onboarding_title)).assertExists()
        tap(R.string.common_continue)
        // Everything is there already, so there is nothing to put off.
        compose.onNodeWithText(text(R.string.onboarding_later)).assertDoesNotExist()
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        pass(1_000)
        compose.onNodeWithText(text(R.string.onboarding_title)).assertExists()
    }

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun onboardingWithLargeText() {
        RuntimeEnvironment.setFontScale(1.8f)
        allowMicrophone()
        val arrival = CountDownLatch(1)
        app.fakeCore.duringDownload = arrival::await
        compose.mainClock.autoAdvance = false
        show()
        pass(2_000)
        picture("large-1")
        tap(R.string.common_continue)
        picture("large-2")
        startDownload()
        picture("large-3")
        tap(R.string.onboarding_later)
        picture("large-4")
        tap(R.string.common_continue)
        picture("large-5")
        arrival.countDown()
        waitFor(R.string.onboarding_try_title)
        speak(startRecording(), 4_500)
        picture("large-6")
    }

    @Test
    fun notes() {
        useApp()
        show()
        pass(1_000)
        picture("06-first-start")
        addNotes()
        pass(1_000)
        picture("07-notes")
        val newest = app.notes.notes.value!!.first().text
        compose.onNodeWithText(newest).performClick()
        pass(1_000)
        picture("08-note")
        tap(R.string.common_delete)
        picture("09-deleted")
        tap(R.string.common_undo)
        compose.onNodeWithText(newest).assertExists()
        compose.onNodeWithContentDescription(text(R.string.notes_search)).performClick()
        pass(500)
        compose.onNodeWithContentDescription(text(R.string.notes_search)).performTextInput(newest.take(5))
        pass(500)
        picture("10-search")
    }

    @Test
    fun openNoteWaitsForTheNotesAfterARestart() {
        useApp()
        addNotes()
        val notes = app.notes.notes.value!!

        @Suppress("UNCHECKED_CAST")
        val store = NoteStore::class.java.getDeclaredField("current").apply { isAccessible = true }
            .get(app.notes) as MutableStateFlow<List<Note>?>
        store.value = null
        val navigator = Navigator(mutableStateListOf(Destination(Screen.Home), Destination(Screen.Note, notes[1].id)))
        compose.setContent {
            LoquaraTheme {
                if (navigator.canGoBack) NoteScreen(app, notes[1].id, navigator, NoteActions(app, compose.activity))
            }
        }
        pass(500)
        store.value = notes
        pass(500)
        compose.onNodeWithText(notes[1].text).assertExists()
        store.value = notes - notes[1]
        pass(500)
        compose.onNodeWithText(notes[1].text).assertExists()
    }

    @Test
    fun dictation() {
        useApp()
        addNotes()
        show()
        pass(1_000)
        val live = startRecording()
        speak(live, 4_220)
        picture("11-words-arrive")
        app.dictation.onDiscarded(canRestore = true)
        pass(1_000)
        picture("11-discarded")
        compose.onNode(hasText(text(R.string.record_restore)) and hasClickAction()).assertExists()
        app.dictation.onGone()
        pass(500)
        compose.onNodeWithText(text(R.string.record_discarded)).assertDoesNotExist()
        val next = startRecording()
        speak(next, 7_000)
        picture("12-speaking")
        speak(next, 1_000, SoundAdvice.TooQuiet)
        picture("13-advice")
        app.dictation.onTranscribing()
        pass(400)
        picture("14-writing-down")
        app.fakeCore.transcript = Transcript(phrases.joinToString(" "), if (isPolish) "pl" else "en")
        next.recording.append(ShortArray(16_000))
        app.dictation.transcribe(next)
        pass(1_200)
        picture("15-new-note")
        app.dictation.fail(DictationError.NoSpeech)
        pass(1_000)
        picture("16-error")
    }

    @Test
    fun wordsOfADeletedNoteLeaveTheScreen() {
        useApp()
        show()
        val live = startRecording()
        speak(live, 2_000)
        app.fakeCore.transcript = Transcript(phrases[0], "en")
        app.dictation.transcribe(live)
        pass(1_200)
        compose.onNodeWithText(phrases[0]).performTouchInput { longClick() }
        pass(500)
        tap(R.string.common_delete)
        compose.onNodeWithText(phrases[0]).assertDoesNotExist()
        tap(R.string.common_undo)
        compose.onNodeWithText(phrases[0]).assertExists()
    }

    @Test
    fun nothingComesBackAfterDeletingEverything() {
        useApp()
        addNotes()
        show()
        pass(1_000)
        val newest = app.notes.notes.value!!.first().text
        compose.onNodeWithText(newest).performClick()
        pass(1_000)
        tap(R.string.common_delete)
        compose.onNodeWithContentDescription(text(R.string.settings_title)).performClick()
        pass(1_000)
        scrollTo(hasText(text(R.string.settings_delete_all)))
        tap(R.string.settings_delete_all)
        tap(R.string.common_delete)
        compose.onNodeWithContentDescription(text(R.string.common_back)).performClick()
        pass(1_000)
        compose.onNodeWithText(text(R.string.notes_empty_title)).assertExists()
        compose.onNodeWithText(text(R.string.common_undo)).assertDoesNotExist()
    }

    @Test
    fun hours() {
        useApp()
        addNotes()
        show()
        pass(1_000)
        // 21,000 words, more than two hours.
        val long = List(3_500) { phrases[it % 3] }
        val take = startRecording()
        speak(take, 500)
        app.fakeCore.updates += StreamUpdate(long.dropLast(1), "", null)
        take.hear()
        pass(1_500)
        picture("26-hours")
        app.dictation.onPause(true)
        pass(1_000)
        picture("27-paused")
        app.dictation.onPause(false)
        app.dictation.onRoom(12)
        pass(1_000)
        picture("28-little-room")
        val paragraphs = long.chunked(9).joinToString("\n\n") { it.joinToString(" ") }
        app.fakeCore.transcript = Transcript(paragraphs, if (isPolish) "pl" else "en")
        app.dictation.onTranscribing()
        app.dictation.transcribe(take, Ending.DiskFull)
        pass(1_500)
        picture("29-hours-done")
        app.dictation.dismiss()
        compose.onNodeWithContentDescription(text(R.string.notes_search)).performClick()
        pass(500)
        compose.onNodeWithContentDescription(text(R.string.notes_search)).performTextInput(phrases[1].take(8))
        pass(500)
        picture("30-hours-found")
        compose.onNodeWithText(long[0], substring = true).performClick()
        pass(1_000)
        picture("31-hours-note")
        tap(R.string.common_copy)
        val clipboard = app.getSystemService(ClipboardManager::class.java)
        assertEquals(paragraphs, clipboard.primaryClip?.getItemAt(0)?.text.toString())
    }

    private fun openSettings() {
        compose.onNodeWithContentDescription(text(R.string.settings_title)).performClick()
        pass(1_000)
    }

    private fun back() {
        compose.onNodeWithContentDescription(text(R.string.common_back)).performClick()
        pass(1_000)
    }

    private fun visit(row: Int, name: String) {
        scrollTo(hasText(text(row)))
        tap(row)
        picture(name)
        back()
    }

    @Test
    fun settings() {
        useApp()
        addNotes()
        show()
        pass(500)
        openSettings()
        picture("17-settings")
        scrollTo(hasText(text(R.string.settings_about)))
        picture("18-settings-end")
        visit(R.string.vocabulary_title, "20-vocabulary")
        visit(R.string.settings_keyboard, "21-keyboard-page")
        visit(R.string.settings_keyboard, "67-auto-start-setting")
        visit(R.string.notes_title, "68-notes-page")
        visit(R.string.settings_privacy, "69-privacy-page")
        visit(R.string.settings_about, "70-about-page")
        scrollTo(hasText(text(R.string.microphone_title)))
        tap(R.string.microphone_title)
        compose.onNodeWithText(text(R.string.microphone_body)).assertExists()
        picture("71-microphone-menu")
    }

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun settingsNarrowLargeText() {
        RuntimeEnvironment.setFontScale(2f)
        useApp()
        show()
        pass(500)
        openSettings()
        picture("72-settings-large")
        scrollTo(hasText(text(R.string.settings_about)))
        picture("73-settings-large-end")
        scrollTo(hasText(text(R.string.languages_title)))
        tap(R.string.languages_title)
        picture("74-languages-large")
    }

    @Test
    fun settingsRightToLeft() {
        RuntimeEnvironment.setQualifiers("+ldrtl")
        useApp()
        show()
        pass(500)
        openSettings()
        picture("75-settings-rtl")
    }

    @Test
    fun languages() {
        useApp()
        app.fakeCore.downloadFailure = DownloadFailure.Network
        app.packs.add(listOf("zh-Hans"))
        show()
        pass(500)
        openSettings()
        tap(R.string.languages_title)
        picture("19-languages")

        search("francais")
        compose.onNodeWithText(languageName("fr")).assertExists()
        compose.onNodeWithText(text(R.string.languages_auto)).assertDoesNotExist()
        picture("76-languages-search")
        search("qqq")
        compose.onNodeWithText(text(R.string.languages_nothing_found)).assertExists()
        picture("77-languages-nothing")
        search("")
    }

    @Test
    fun removingALanguageCanBeTakenBack() {
        useApp()
        app.settings.update { it.copy(language = "pl") }
        show()
        pass(500)
        openSettings()
        tap(R.string.languages_title)
        val remove = text(R.string.languages_remove, languageName("pl"))
        compose.onNodeWithContentDescription(remove).performClick()
        pass(1_000)
        assertEquals(listOf("en"), app.settings.settings.value.languages)
        picture("78-language-removed")

        compose.onNodeWithText(text(R.string.common_undo)).performClick()
        pass(1_000)
        assertEquals(listOf("pl", "en"), app.settings.settings.value.languages)
        assertEquals("pl", app.settings.settings.value.language)

        compose.onNodeWithContentDescription(remove).performClick()
        pass(1_000)
        compose.onNodeWithContentDescription(text(R.string.languages_remove, languageName("en"))).performClick()
        pass(1_000)
        compose.onNodeWithText(text(R.string.error_no_language)).assertExists()
        picture("79-no-language")
        pass(12_000)
        compose.onNodeWithText(text(R.string.common_undo)).assertDoesNotExist()
    }

    private fun languageName(code: String) = app.packs.catalogue.language(code)!!.displayName()

    private fun search(query: String) {
        compose.onNodeWithContentDescription(text(R.string.languages_search)).performTextReplacement(query)
        pass(1_000)
    }

    @Test
    fun keyboard() {
        useApp()
        addNotes()
        showKeyboard()
        pass(500)
        picture("22-keyboard")
        speak(startRecording(), 5_900)
        picture("23-keyboard-speaking")
        app.dictation.onDiscarded(canRestore = true)
        pass(1_000)
        picture("24-keyboard-discarded")
        compose.onNode(hasText(text(R.string.record_restore)) and hasClickAction()).assertExists()
        app.dictation.onGone()
        pass(1_000)
        picture("25-keyboard-again")
        app.dictation.pending.expect("another field")
        app.dictation.pending.offer(1, "Hello.", now = 0)
        pass(500)
        picture("26-keyboard-waiting")
        isPassword = true
        pass(1_000)
        picture("27-keyboard-password")
    }

    @Test
    fun keyboardExplainsTheSameErrorAgain() {
        useApp()
        showKeyboard()
        repeat(2) {
            startRecording()
            pass(500)
            app.dictation.fail(DictationError.NoSpeech)
            pass(1_000)
            compose.onNodeWithText(text(R.string.error_no_speech)).assertExists()
            pass(6_000)
            compose.onNodeWithText(text(R.string.error_no_speech)).assertDoesNotExist()
        }
    }

    private fun setOffer(
        step: OfferStep,
        surface: OfferSurface = OfferSurface.App,
        name: String = if (isPolish) "niemiecki" else "German",
        bytes: Long = 35_000_000L
    ) {
        val stateField = app.dictation.javaClass.getDeclaredField("current").apply { isAccessible = true }

        @Suppress("UNCHECKED_CAST")
        val stateFlow = stateField.get(app.dictation) as MutableStateFlow<DictationState>
        stateFlow.value = stateFlow.value.copy(offer = LanguageOffer("de", name, bytes, surface, step))
        pass(3_000)
    }

    private val longName get() = if (isPolish) "portugalski (Brazylia)" else "Portuguese (Brazil)"

    private val correctedText get() = if (isPolish) "Guten Tag, wie geht es dir?" else "Guten Tag, how are you?"

    private fun done(noteId: Long) =
        OfferStep.Done(correctedText, noteId, previous = app.notes.find(noteId), original = "Guten tak")

    @Test
    fun foreignLanguageOffer() {
        useApp()
        addNotes()
        show()
        pass(500)
        val take = startRecording()
        take.recording.append(ShortArray(4 * 16_000) { 1_000 })
        app.dictation.onTranscribing()
        app.fakeCore.transcript = Transcript(phrases.first(), if (isPolish) "pl" else "en")
        app.fakeCore.foreignLanguage = "de"
        val check = app.dictation.transcribe(take)!!
        app.dictation.checkForeign(check)
        pass(3_000)
        picture("32-offer-asking")

        app.fakeCore.downloadFailure = DownloadFailure.Network
        app.dictation.acceptOffer()
        // Adding the language and failing to download it happen on other threads.
        waitFor(R.string.foreign_offline)
        picture("33-offer-offline")

        setOffer(OfferStep.Downloading(42))
        picture("34-offer-downloading")
        setOffer(OfferStep.Reading)
        picture("35-offer-reading")

        val noteId = app.notes.notes.value!!.first().id
        val step = done(noteId)
        app.notes.correct(noteId, correctedText, "de")
        setOffer(step)
        picture("36-offer-done")

        setOffer(OfferStep.Asking, name = if (isPolish) "czeski" else "Czech", bytes = 0)
        picture("37-offer-no-size")
        setOffer(OfferStep.Asking, name = longName)
        picture("38-offer-long-name")
        setOffer(OfferStep.Failed)
        picture("39-offer-reading-failed")
        setOffer(OfferStep.Downloading(42, DownloadFailure.Storage))
        picture("40-offer-no-room")
    }

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun foreignLanguageOfferNarrowLargeText() {
        RuntimeEnvironment.setFontScale(2f)
        useApp()
        addNotes()
        show()
        pass(500)
        setOffer(OfferStep.Asking, name = longName)
        picture("41-offer-large-narrow")
        setOffer(done(app.notes.notes.value!!.first().id))
        picture("42-offer-large-narrow-done")
    }

    @Test
    fun foreignLanguageOfferRightToLeft() {
        RuntimeEnvironment.setQualifiers("+ldrtl")
        useApp()
        addNotes()
        show()
        pass(500)
        setOffer(OfferStep.Asking)
        picture("43-offer-rtl")
    }

    @Test
    fun noticeCards() {
        useApp()
        addNotes()
        show()
        pass(500)
        app.dictation.fail(DictationError.NoSpeech)
        pass(800)
        picture("44-card-error")
    }

    @Test
    fun languageDownloadingInTheList() {
        useApp()
        addNotes()
        show()
        pass(500)
        app.fakeCore.downloadFailure = null
        app.settings.update { it.withLanguage("de") }
        compose.onNodeWithContentDescription(text(R.string.settings_title)).performClick()
        pass(800)
        tap(R.string.languages_title)
        pass(800)
        val state = app.packs.javaClass.getDeclaredField("current").apply { isAccessible = true }

        @Suppress("UNCHECKED_CAST")
        val packs = state.get(app.packs) as MutableStateFlow<PacksState>
        packs.value = PacksState(emptySet(), mapOf("fr-de" to Download.Running(42, 100)))
        pass(800)
        picture("45-languages-downloading")
    }

    @Test
    fun keyboardForeignLanguageOffer() {
        useApp()
        addNotes()
        showKeyboard()
        setOffer(OfferStep.Asking, OfferSurface.Keyboard)
        picture("50-keyboard-asking")
        compose.onNodeWithText(text(R.string.keyboard_space)).performClick()
        pass(800)
        picture("51-keyboard-collapsed")
        setOffer(OfferStep.Downloading(42), OfferSurface.Keyboard)
        picture("52-keyboard-downloading")
        setOffer(OfferStep.Downloading(42, DownloadFailure.Network), OfferSurface.Keyboard)
        picture("53-keyboard-offline")
        setOffer(OfferStep.Reading, OfferSurface.Keyboard)
        picture("54-keyboard-reading")
        setOffer(done(app.notes.notes.value!!.first().id), OfferSurface.Keyboard)
        picture("55-keyboard-done")
        setOffer(OfferStep.Asking, OfferSurface.Keyboard, name = longName)
        picture("56-keyboard-long")
    }

    @Test
    @Config(qualifiers = "w320dp-h640dp-xhdpi")
    fun keyboardForeignLanguageOfferNarrow() {
        useApp()
        addNotes()
        showKeyboard()
        setOffer(OfferStep.Asking, OfferSurface.Keyboard, name = longName)
        picture("57-keyboard-narrow")
    }

    @Test
    fun themeSettingAppliesImmediately() {
        useApp()
        addNotes()
        show()
        pass(500)
        compose.onNodeWithContentDescription(text(R.string.settings_title)).performClick()
        pass(800)
        scrollTo(hasText(text(R.string.theme_android_title)))
        app.settings.update { it.copy(theme = ThemeChoice.Light) }
        pass(800)
        picture("63-theme-light-settings")
        app.settings.update { it.copy(theme = ThemeChoice.Dark) }
        pass(800)
        picture("64-theme-dark-settings")
        compose.onNodeWithContentDescription(text(R.string.common_back)).performClick()
        pass(800)
        picture("65-theme-dark-notes")
        app.settings.update { it.copy(theme = ThemeChoice.Light) }
        pass(800)
        picture("66-theme-light-notes")
    }

    private var isPassword by mutableStateOf(false)

    private fun showKeyboard() {
        compose.setContent {
            val settings by app.settings.settings.collectAsStateWithLifecycle()
            LoquaraTheme(settings.theme) {
                Box(Modifier.fillMaxSize().background(Theme.look.background)) {
                    Text(
                        text(R.string.anywhere_keyboard_try_field),
                        Modifier.padding(Theme.margin).padding(top = 28.dp),
                        style = Theme.body,
                        color = Theme.look.secondaryText
                    )
                    Box(Modifier.align(Alignment.BottomCenter)) {
                        LoquaraTheme(settings.theme, isKeyboard = true) {
                            Keyboard(app, isPassword, KeyboardActions({}, {}, {}, {}, {}, {}, canReplace = { true }))
                        }
                    }
                }
            }
        }
    }

    companion object {
        private const val FRAME_MS = 32L
        private val PHRASE_MS = listOf(1_800L, 3_700L, 5_300L)
        private val ENGLISH = listOf(
            "Oat milk, lemons and something nice for Olivia’s birthday",
            "Workshop idea: everyone describes their kitchen with their eyes closed",
            "The plumber comes on Thursday after ten",
            "Return the books to the library"
        )
        private val POLISH = listOf(
            "Mleko owsiane, cytryny i coś ładnego dla Oli na urodziny",
            "Pomysł na warsztaty: każdy opisuje swoją kuchnię z zamkniętymi oczami",
            "Hydraulik będzie w czwartek po dziesiątej",
            "Oddać książki do biblioteki"
        )

        @JvmStatic
        @ParameterizedRobolectricTestRunner.Parameters(name = "{0}")
        fun looks() = listOf("en-rUS-notnight", "en-rUS-night", "pl-rPL-notnight", "pl-rPL-night")
    }
}
