package io.loquara.mobile.ui.screens

import android.content.Context
import android.os.SystemClock
import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationError
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.DictationState
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.introduction.Trial
import io.loquara.mobile.introduction.WaitEstimate
import io.loquara.mobile.speech.Download
import io.loquara.mobile.ui.Spoken
import io.loquara.mobile.ui.components.Announcement
import io.loquara.mobile.ui.components.CapsuleButton
import io.loquara.mobile.ui.components.Caption
import io.loquara.mobile.ui.components.DictateButton
import io.loquara.mobile.ui.components.DownloadStatus
import io.loquara.mobile.ui.components.TextAction
import io.loquara.mobile.ui.components.openAppSettings
import io.loquara.mobile.ui.light.SpectrumText
import io.loquara.mobile.ui.message
import io.loquara.mobile.ui.theme.Theme

/** The last step of the introduction: a real dictation, as soon as the model is there. */
@Composable
fun TrialStep(app: LoquaraApp, spoken: Spoken, onDictate: () -> Unit) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val packs by app.packs.state.collectAsStateWithLifecycle()
    val state by app.dictation.state.collectAsStateWithLifecycle()
    val earlierNote = rememberSaveable { app.dictation.state.value.lastNote?.id ?: NO_NOTE }
    val installed = packs.installed
    val ready = settings.activeLanguages.filter { app.packs.catalogue.isReady(it, installed.orEmpty()) }
    // Until the disk is checked, nobody should see that something is missing.
    val isReady = installed == null || ready.isNotEmpty()
    val stage = Trial.of(state, isReady, settings.languages.isNotEmpty(), earlierNote)
    val download = settings.activeLanguages.firstNotNullOfOrNull { app.packs.downloadOf(it, packs) }
    val list = rememberLazyListState()

    LaunchedEffect(Unit) {
        // Nothing from before belongs to this step.
        app.dictation.dismissError()
        spoken.clear()
        app.packs.downloadMissing()
    }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        val isAllowed = DictationService.hasPermission(context)
        if (isAllowed && app.dictation.state.value.error == DictationError.MicrophoneDenied) {
            app.dictation.dismissError()
        }
    }
    LaunchedEffect(spoken.session.phrases) { if (stage == Trial.Speaking) list.animateScrollToItem(LAST_ITEM) }

    val title = if (stage == Trial.Waiting && download is Download.Failed) {
        R.string.onboarding_wait_stopped_title
    } else {
        stage.title
    }
    val text = stage.text(state)
    Announcement(stringResource(title) + ". " + stringResource(text))
    StepPage(
        title,
        text,
        hasVoice = true,
        isVoiceOn = stage == Trial.Speaking,
        voice = { app.dictation.level.value },
        voiceBottom = VOICE_BOTTOM,
        list = list,
        content = {
            item {
                when (stage) {
                    Trial.Waiting -> Progress(app, download)

                    Trial.NoLanguage, Trial.Refused -> Unit

                    else -> {
                        val isWaitingForMore = installed != null && ready.size < settings.activeLanguages.size
                        if (stage == Trial.Ready && isWaitingForMore) {
                            val names = ready.mapNotNull { app.packs.catalogue.language(it)?.displayName() }
                            Caption(stringResource(R.string.onboarding_try_ready, names.joinToString()))
                        }
                        SpectrumText(spoken.session.phrases, Theme.speech)
                    }
                }
            }
            // Keeps the newest words above the wave.
            item { Spacer(Modifier.height(if (stage == Trial.Speaking) WAVE_HEIGHT + 10.dp else 0.dp)) }
        }
    ) { Buttons(app, stage, state.phase, onDictate) }
}

@Composable
private fun ColumnScope.Buttons(app: LoquaraApp, stage: Trial, phase: Phase, onDictate: () -> Unit) {
    val context = LocalContext.current
    when (stage) {
        Trial.NoLanguage -> CapsuleButton(stringResource(R.string.onboarding_no_language_choose)) {
            app.introduction.chooseLanguages()
        }

        Trial.Waiting -> Unit

        Trial.Refused -> CapsuleButton(stringResource(R.string.common_open_settings)) { openAppSettings(context) }

        Trial.Ready, Trial.Speaking, Trial.Writing -> DictateButton(
            phase,
            Modifier.align(Alignment.CenterHorizontally).padding(bottom = 8.dp)
        ) { if (phase == Phase.Recording) DictationService.finish(context) else onDictate() }

        Trial.Done -> {
            CapsuleButton(stringResource(R.string.record_finish)) {
                // Not earlier, as the preview of the clipboard would cover the buttons.
                if (app.settings.settings.value.copyNotes) app.dictation.state.value.lastNote?.let { app.copy(it.text) }
                app.introduction.finish()
            }
            TextAction(stringResource(R.string.common_try_again), Modifier.fillMaxWidth(), onDictate)
        }
    }
    if (stage != Trial.Done) {
        TextAction(stringResource(R.string.onboarding_later), Modifier.fillMaxWidth()) {
            leaveTrial(context)
            app.introduction.finish()
        }
    }
}

/** What the user was saying is not wanted any more. */
fun leaveTrial(context: Context) = DictationService.discard(context)

@Composable
private fun Progress(app: LoquaraApp, download: Download?) {
    var estimate by remember { mutableStateOf(WaitEstimate()) }
    LaunchedEffect(download) { estimate = estimate.follow(download, SystemClock.elapsedRealtime()) }
    Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp)) {
        DownloadStatus(download, app.packs::downloadMissing)
        if (estimate.seconds != null) {
            val minutes = estimate.minutes
            Caption(
                if (minutes == null) {
                    stringResource(R.string.onboarding_wait_short)
                } else {
                    stringResource(R.string.onboarding_wait_minutes, minutes.toString())
                }
            )
        }
    }
}

@get:StringRes
private val Trial.title: Int
    get() = when (this) {
        Trial.NoLanguage -> R.string.onboarding_no_language_title
        Trial.Waiting -> R.string.onboarding_wait_title
        Trial.Refused -> R.string.onboarding_microphone_title
        Trial.Ready, Trial.Speaking, Trial.Writing -> R.string.onboarding_try_title
        Trial.Done -> R.string.onboarding_try_done_title
    }

@StringRes
private fun Trial.text(state: DictationState): Int = when (this) {
    Trial.NoLanguage -> R.string.onboarding_no_language_body
    Trial.Waiting -> R.string.onboarding_wait_body
    Trial.Refused -> R.string.error_microphone_denied
    Trial.Ready -> state.error?.message ?: R.string.onboarding_try_body
    Trial.Speaking -> state.advice?.message ?: R.string.onboarding_try_body
    Trial.Writing -> R.string.record_transcribing
    Trial.Done -> R.string.onboarding_try_done_body
}

/** Its lowest point stays above the button. */
private val VOICE_BOTTOM = 140.dp

/** The room below the words. */
private const val LAST_ITEM = 2
private const val NO_NOTE = -1L
