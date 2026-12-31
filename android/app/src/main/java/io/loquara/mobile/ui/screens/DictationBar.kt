package io.loquara.mobile.ui.screens

import android.os.SystemClock
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.DictationState
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.notes.Note
import io.loquara.mobile.ui.components.DictateButton
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.LanguageMenu
import io.loquara.mobile.ui.components.SlidersAction
import io.loquara.mobile.ui.components.TextAction
import io.loquara.mobile.ui.duration
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.delay

private val BUTTON = 72.dp
private val BOTTOM = 24.dp

/** Above the system's own bar. */
val BUTTON_CENTRE = BOTTOM + BUTTON / 2

private const val COPIED_MS = 2_600L
private const val CLOCK_STEP_MS = 100L

/** The bottom of the screen: language, search and settings, or what a running dictation needs. */
@Composable
fun DictationBar(
    app: LoquaraApp,
    state: DictationState,
    onDictate: () -> Unit,
    onSearch: () -> Unit,
    onSettings: () -> Unit
) {
    val context = LocalContext.current
    Row(
        Modifier.fillMaxWidth().padding(horizontal = Theme.margin).padding(bottom = BOTTOM),
        verticalAlignment = Alignment.CenterVertically
    ) {
        AnimatedContent(
            state.phase != Phase.Idle,
            Modifier.weight(1f),
            transitionSpec = { fadeIn() togetherWith fadeOut() },
            label = "bar"
        ) { isBusy ->
            if (isBusy) Running(state) else Resting(app, state.lastNote, onSearch, onSettings)
        }
        // Not in the middle: after a note is copied, Android shows its clipboard preview there.
        DictateButton(state.phase, size = BUTTON) {
            if (state.phase == Phase.Recording) DictationService.finish(context) else onDictate()
        }
    }
}

/** @param note the one made last */
@Composable
private fun Resting(app: LoquaraApp, note: Note?, onSearch: () -> Unit, onSettings: () -> Unit) {
    var isCopied by remember(note?.id) {
        mutableStateOf(note != null && app.settings.settings.value.copyNotes && LoquaraApp.fits(note.text))
    }
    LaunchedEffect(note?.id) {
        delay(COPIED_MS)
        isCopied = false
    }
    Row(Modifier.fillMaxWidth().padding(end = 22.dp), verticalAlignment = Alignment.CenterVertically) {
        AnimatedContent(
            isCopied,
            Modifier.weight(1f),
            transitionSpec = { fadeIn() togetherWith fadeOut() },
            label = "copied"
        ) { shown ->
            if (shown) {
                Text(
                    stringResource(R.string.record_copied),
                    Modifier.heightIn(min = 48.dp).wrapContentHeight(),
                    style = Theme.label
                )
            } else {
                Box(Modifier.fillMaxWidth()) { LanguageMenu(app) }
            }
        }
        IconAction(Icons.Rounded.Search, R.string.notes_search, Modifier.padding(end = 6.dp), onSearch)
        SlidersAction(stringResource(R.string.settings_title), onSettings)
    }
}

@Composable
private fun Running(state: DictationState) {
    val context = LocalContext.current
    val isRecording = state.phase == Phase.Recording
    Box(Modifier.fillMaxWidth()) {
        if (isRecording) {
            TextAction(stringResource(R.string.record_discard), Modifier.padding(end = 20.dp)) {
                DictationService.discard(context)
            }
        }
        // In the middle of the screen, and not only of what the button leaves.
        Box(Modifier.align(Alignment.Center).offset(x = BUTTON / 2)) {
            if (isRecording) {
                Clock(state.startedAt)
            } else {
                Text(stringResource(R.string.record_transcribing), style = Theme.label)
            }
        }
    }
}

@Composable
private fun Clock(startedAt: Long) {
    val elapsed by produceState(0L, startedAt) {
        while (true) {
            value = SystemClock.elapsedRealtime() - startedAt
            delay(CLOCK_STEP_MS)
        }
    }
    // Digits of one width, so that the time does not tremble.
    Text(duration(elapsed), style = Theme.label.copy(fontFeatureSettings = "tnum"))
}
