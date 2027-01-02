package io.loquara.mobile.ui

import android.Manifest
import android.content.Context
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.RequestMultiplePermissions
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.introduction.Introduction
import io.loquara.mobile.introduction.Step
import io.loquara.mobile.ui.screens.AboutScreen
import io.loquara.mobile.ui.screens.HomeScreen
import io.loquara.mobile.ui.screens.KeyboardScreen
import io.loquara.mobile.ui.screens.LanguagesScreen
import io.loquara.mobile.ui.screens.NoteScreen
import io.loquara.mobile.ui.screens.NotesSettingsScreen
import io.loquara.mobile.ui.screens.OnboardingScreen
import io.loquara.mobile.ui.screens.PrivacyScreen
import io.loquara.mobile.ui.screens.SettingsScreen
import io.loquara.mobile.ui.screens.VocabularyScreen
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map

enum class Screen { Home, Note, Settings, Languages, Vocabulary, Keyboard, Notes, Privacy, About }

/** @property noteId the note to show on [Screen.Note] */
data class Destination(val screen: Screen, val noteId: Long = 0)

/** Screens the user went through. The first one is always the home screen. */
class Navigator(private val stack: SnapshotStateList<Destination>) {
    val current get() = stack.last()
    val canGoBack get() = stack.size > 1
    val depth get() = stack.size

    fun open(screen: Screen, noteId: Long = 0) {
        val destination = Destination(screen, noteId)
        if (current != destination) stack += destination
    }

    fun back() {
        if (canGoBack) stack.removeAt(stack.lastIndex)
    }

    fun home() = stack.removeRange(1, stack.size)

    companion object {
        val Saver = listSaver<Navigator, Any>(
            save = { navigator -> navigator.stack.flatMap { listOf(it.screen.name, it.noteId) } },
            restore = { saved ->
                val stack = mutableStateListOf<Destination>()
                saved.chunked(2) { (screen, noteId) ->
                    stack += Destination(Screen.valueOf(screen as String), noteId as Long)
                }
                Navigator(stack)
            }
        )
    }
}

@Composable
fun LoquaraUi(app: LoquaraApp, shouldDictate: Boolean, onDictateHandled: () -> Unit) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val dictation by app.dictation.state.collectAsStateWithLifecycle()
    val navigator = rememberSaveable(saver = Navigator.Saver) {
        Navigator(mutableStateListOf(Destination(Screen.Home)))
    }
    val dictate = rememberDictate(app)
    val spoken = remember { Spoken() }
    val actions = remember { NoteActions(app, context) }
    val isBusy = dictation.phase != Phase.Idle
    val keptStep by app.introduction.kept.collectAsStateWithLifecycle()
    val step = Introduction.step(keptStep, settings.onboarded)

    LaunchedEffect(shouldDictate) {
        if (!shouldDictate) return@LaunchedEffect
        onDictateHandled()
        if (settings.onboarded) dictate()
    }
    LaunchedEffect(dictation) { spoken.follow(dictation) }
    LifecycleEventEffect(Lifecycle.Event.ON_START) { app.rescue() }
    // Perhaps this was the language of a recording in which nothing was recognized.
    LaunchedEffect(settings.languages) {
        app.packs.state.map { it.installed }.distinctUntilChanged().collect { app.rescue() }
    }
    LaunchedEffect(isBusy) {
        if (!isBusy) return@LaunchedEffect app.rescue()
        navigator.home()
        actions.forgetDeleted()
    }
    // Android may have stopped the download with the app.
    LifecycleEventEffect(Lifecycle.Event.ON_START) { app.packs.downloadMissing() }
    // The next visit starts with the plain list.
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) {
        if (app.dictation.state.value.phase == Phase.Idle) spoken.clear()
    }

    Box(Modifier.fillMaxSize().background(Theme.look.background)) {
        // Dictation can start from anywhere, even before the introduction is over. Its last step shows one itself.
        AnimatedContent(
            step == null || (isBusy && step != Step.Trial),
            transitionSpec = { fadeIn() togetherWith fadeOut() },
            label = "introduction"
        ) { isReady ->
            if (isReady) {
                Screens(app, navigator, actions, spoken, dictate)
            } else {
                // While it fades away, it keeps its last step.
                OnboardingScreen(app, step ?: Step.Trial, spoken, dictate)
            }
        }
    }
}

@Composable
private fun Screens(app: LoquaraApp, navigator: Navigator, actions: NoteActions, spoken: Spoken, dictate: () -> Unit) {
    BackHandler(navigator.canGoBack) { navigator.back() }
    val towards = if (LocalLayoutDirection.current == LayoutDirection.Ltr) 1 else -1
    AnimatedContent(
        navigator.current to navigator.depth,
        // Like the system's own push: a deeper page comes from the side it will leave to.
        transitionSpec = {
            val side = towards * if (targetState.second >= initialState.second) 1 else -1
            slideInHorizontally(tween(PUSH_MS)) { side * it / PUSH_PART } + fadeIn(tween(PUSH_MS)) togetherWith
                fadeOut(tween(PUSH_MS / 2))
        },
        label = "screen"
    ) { (destination) ->
        when (destination.screen) {
            Screen.Home -> HomeScreen(app, navigator, actions, spoken, dictate)
            Screen.Note -> NoteScreen(app, destination.noteId, navigator, actions)
            Screen.Settings -> SettingsScreen(app, navigator)
            Screen.Languages -> LanguagesScreen(app, navigator)
            Screen.Vocabulary -> VocabularyScreen(app, navigator)
            Screen.Keyboard -> KeyboardScreen(app, navigator)
            Screen.Notes -> NotesSettingsScreen(app, navigator, actions)
            Screen.Privacy -> PrivacyScreen(navigator)
            Screen.About -> AboutScreen(app, navigator)
        }
    }
}

/** Starts dictating, asking for the microphone first if needed. */
@Composable
fun rememberDictate(app: LoquaraApp): () -> Unit {
    val context = LocalContext.current
    val permission = rememberMicrophoneRequest { granted ->
        if (granted) start(context, app) else app.dictation.fail(DictationError.MicrophoneDenied)
    }
    return remember(context, permission) {
        { if (DictationService.hasPermission(context)) start(context, app) else permission() }
    }
}

private fun start(context: Context, app: LoquaraApp) {
    when {
        app.packs.usableLanguages().isNotEmpty() -> DictationService.start(context)
        app.settings.settings.value.languages.isEmpty() -> app.dictation.fail(DictationError.NoLanguage)
        else -> app.dictation.fail(DictationError.LanguageNotReady)
    }
}

/** Also asks for notifications, where the user can finish a dictation while in another app. */
@Composable
fun rememberMicrophoneRequest(onResult: (Boolean) -> Unit): () -> Unit {
    val launcher = rememberLauncherForActivityResult(RequestMultiplePermissions()) { results ->
        onResult(results[Manifest.permission.RECORD_AUDIO] == true)
    }
    return remember(launcher) {
        {
            val permissions = mutableListOf(Manifest.permission.RECORD_AUDIO)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                permissions += Manifest.permission.POST_NOTIFICATIONS
            }
            launcher.launch(permissions.toTypedArray())
        }
    }
}

/** How long a page takes to arrive, and from how far: a tenth of the width. */
private const val PUSH_MS = 180
private const val PUSH_PART = 10
