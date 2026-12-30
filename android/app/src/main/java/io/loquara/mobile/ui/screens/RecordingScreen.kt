package io.loquara.mobile.ui.screens

import android.os.SystemClock
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.ui.activeLanguageNames
import io.loquara.mobile.ui.components.LiveVoice
import io.loquara.mobile.ui.duration
import kotlinx.coroutines.delay

@Composable
fun RecordingScreen(app: LoquaraApp) {
    val context = LocalContext.current
    val state by app.dictation.state.collectAsStateWithLifecycle()
    val levels by app.dictation.levels.collectAsStateWithLifecycle()
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val recording = state.phase == Phase.Recording
    val elapsed by produceState(0L, state.startedAt, recording) {
        while (recording) {
            value = SystemClock.elapsedRealtime() - state.startedAt
            delay(CLOCK_STEP_MS)
        }
    }

    // Leaving the app keeps recording; going back inside it must not lose what was said.
    BackHandler(recording) { DictationService.finish(context) }

    Column(
        Modifier
            .fillMaxSize()
            // The screen underneath must not react to touches.
            .pointerInput(Unit) {}
            .background(MaterialTheme.colorScheme.background)
            .windowInsetsPadding(WindowInsets.safeDrawing)
            .padding(24.dp)
    ) {
        Text(
            duration(elapsed),
            Modifier.padding(top = 48.dp).clearAndSetSemantics {},
            style = MaterialTheme.typography.displayLarge
        )
        Column(Modifier.semantics { liveRegion = LiveRegionMode.Polite }) {
            Text(
                stringResource(if (recording) R.string.record_listening else R.string.record_transcribing),
                style = MaterialTheme.typography.headlineSmall
            )
        }
        Text(
            settings.activeLanguageNames(app.packs.catalogue),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Spacer(Modifier.weight(1f))
        LiveVoice(levels, recording)
        Spacer(Modifier.weight(1f))
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            TextButton(onClick = { DictationService.discard(context) }, enabled = recording) {
                Text(stringResource(R.string.record_discard))
            }
            Button(onClick = { DictationService.finish(context) }, enabled = recording) {
                Text(stringResource(R.string.record_finish))
            }
        }
    }
}

private const val CLOCK_STEP_MS = 100L
