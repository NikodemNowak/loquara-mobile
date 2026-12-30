package io.loquara.mobile.ui

import android.Manifest
import android.content.Context
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.RequestMultiplePermissions
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHost
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.ui.components.LocalMessages
import io.loquara.mobile.ui.components.Messages
import io.loquara.mobile.ui.screens.AddLanguageScreen
import io.loquara.mobile.ui.screens.AnywhereScreen
import io.loquara.mobile.ui.screens.LanguagesScreen
import io.loquara.mobile.ui.screens.NoteScreen
import io.loquara.mobile.ui.screens.NotesScreen
import io.loquara.mobile.ui.screens.OnboardingScreen
import io.loquara.mobile.ui.screens.RecordingScreen
import io.loquara.mobile.ui.screens.SettingsScreen
import io.loquara.mobile.ui.screens.VocabularyScreen

enum class Screen { Notes, Note, Settings, Languages, AddLanguage, Vocabulary, Anywhere }

/** @property noteId the note to show on [Screen.Note] */
data class Destination(val screen: Screen, val noteId: Long = 0)

/** Screens the user went through. The first one is always the list of notes. */
class Navigator(private val stack: SnapshotStateList<Destination>) {
    val current get() = stack.last()
    val canGoBack get() = stack.size > 1

    fun open(screen: Screen, noteId: Long = 0) {
        val destination = Destination(screen, noteId)
        if (current != destination) stack += destination
    }

    fun back() {
        if (canGoBack) stack.removeAt(stack.lastIndex)
    }

    companion object {
        val Saver = listSaver<Navigator, Any>(
            save = { navigator -> navigator.stack.flatMap { listOf(it.screen.name, it.noteId) } },
            restore = { saved ->
                val stack = mutableStateListOf<Destination>()
                saved.chunked(
                    2
                ) { (screen, noteId) -> stack += Destination(Screen.valueOf(screen as String), noteId as Long) }
                Navigator(stack)
            }
        )
    }
}

@Composable
fun LoquaraUi(app: LoquaraApp, shouldDictate: Boolean, onDictateHandled: () -> Unit) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val dictation by app.dictation.state.collectAsStateWithLifecycle()
    val navigator = rememberSaveable(saver = Navigator.Saver) {
        Navigator(mutableStateListOf(Destination(Screen.Notes)))
    }
    val dictate = rememberDictate(app)
    val scope = rememberCoroutineScope()
    val messages = remember { Messages(scope) }

    LaunchedEffect(shouldDictate) {
        if (!shouldDictate) return@LaunchedEffect
        onDictateHandled()
        if (settings.onboarded) dictate()
    }

    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        if (settings.onboarded) {
            CompositionLocalProvider(LocalMessages provides messages) { Screens(app, navigator, dictate) }
        } else {
            OnboardingScreen(app)
        }
        AnimatedVisibility(dictation.phase != Phase.Idle, enter = fadeIn(), exit = fadeOut()) {
            RecordingScreen(app)
        }
        SnackbarHost(messages.host, Modifier.align(Alignment.BottomCenter).safeDrawingPadding())
    }
}

@Composable
private fun Screens(app: LoquaraApp, navigator: Navigator, dictate: () -> Unit) {
    BackHandler(navigator.canGoBack) { navigator.back() }
    AnimatedContent(
        navigator.current,
        transitionSpec = { fadeIn() togetherWith fadeOut() },
        label = "screen"
    ) { destination ->
        when (destination.screen) {
            Screen.Notes -> NotesScreen(app, navigator, dictate)
            Screen.Note -> NoteScreen(app, destination.noteId, navigator)
            Screen.Settings -> SettingsScreen(app, navigator)
            Screen.Languages -> LanguagesScreen(app, navigator)
            Screen.AddLanguage -> AddLanguageScreen(app, navigator)
            Screen.Vocabulary -> VocabularyScreen(app, navigator)
            Screen.Anywhere -> AnywhereScreen(navigator)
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
