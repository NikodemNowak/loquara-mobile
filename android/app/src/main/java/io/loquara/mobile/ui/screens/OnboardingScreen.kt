package io.loquara.mobile.ui.screens

import androidx.activity.compose.BackHandler
import androidx.annotation.StringRes
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.toggleableState
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.introduction.Step
import io.loquara.mobile.speech.Download
import io.loquara.mobile.ui.Spoken
import io.loquara.mobile.ui.components.CapsuleButton
import io.loquara.mobile.ui.components.Caption
import io.loquara.mobile.ui.components.Glyphs
import io.loquara.mobile.ui.components.LanguageRow
import io.loquara.mobile.ui.components.SearchField
import io.loquara.mobile.ui.components.TextAction
import io.loquara.mobile.ui.components.bottomFade
import io.loquara.mobile.ui.components.downloadBytesFor
import io.loquara.mobile.ui.components.matches
import io.loquara.mobile.ui.components.pressable
import io.loquara.mobile.ui.components.sorted
import io.loquara.mobile.ui.light.LiveWave
import io.loquara.mobile.ui.light.demoLoudness
import io.loquara.mobile.ui.rememberMicrophoneRequest
import io.loquara.mobile.ui.size
import io.loquara.mobile.ui.theme.Theme

/** Leads through everything that matters. The languages download meanwhile. */
@Composable
fun OnboardingScreen(app: LoquaraApp, step: Step, spoken: Spoken, onDictate: () -> Unit) {
    val context = LocalContext.current
    val next = app.introduction::next
    BackHandler(step != Step.Welcome) {
        leaveTrial(context)
        app.introduction.back()
    }

    Column(
        Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        // The trial shows more of it.
        StepBar(app, isShown = step != Step.Trial)
        AnimatedContent(
            step,
            Modifier.fillMaxSize(),
            transitionSpec = { fadeIn() togetherWith fadeOut() },
            contentAlignment = Alignment.TopCenter,
            label = "step"
        ) { shown ->
            when (shown) {
                Step.Welcome -> Welcome(next)
                Step.Languages -> LanguageStep(app, next)
                Step.Microphone -> MicrophoneStep(next)
                Step.Keyboard -> KeyboardStep(next)
                Step.Tile -> TileStep(next)
                Step.Trial -> TrialStep(app, spoken, onDictate)
            }
        }
    }
}

/** How far the download is. Always as tall, so that nothing below it moves. */
@Composable
private fun StepBar(app: LoquaraApp, isShown: Boolean) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val packs by app.packs.state.collectAsStateWithLifecycle()
    val download = settings.languages.firstNotNullOfOrNull { app.packs.downloadOf(it, packs) }
    Box(
        Modifier
            .widthIn(max = Theme.readableWidth)
            .fillMaxWidth()
            .height(BAR_HEIGHT)
            .padding(horizontal = Theme.margin),
        Alignment.CenterEnd
    ) {
        if (!isShown || download == null) return@Box
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Caption(
                when (download) {
                    Download.Waiting -> stringResource(R.string.languages_waiting)

                    is Download.Running ->
                        stringResource(R.string.languages_downloading, "${(download.fraction * 100).toInt()}")

                    is Download.Failed -> stringResource(download.failure.message)
                }
            )
            if (download is Download.Running) {
                Box(Modifier.width(120.dp).height(1.5.dp).background(Theme.look.line)) {
                    Box(Modifier.fillMaxWidth(download.fraction).height(1.5.dp).background(Theme.look.text))
                }
            }
        }
    }
}

@Composable
private fun Welcome(onNext: () -> Unit) =
    StepPage(R.string.onboarding_title, R.string.onboarding_body, hasMark = true, hasVoice = hasRoomForVoice()) {
        CapsuleButton(stringResource(R.string.common_continue), onClick = onNext)
        Later(false, onNext)
    }

/** Large text needs the whole page, and the voice would cross it. */
@Composable
private fun hasRoomForVoice() = LocalConfiguration.current.fontScale < 1.3f

@Composable
private fun LanguageStep(app: LoquaraApp, onNext: () -> Unit) {
    val context = LocalContext.current
    val locales = LocalConfiguration.current.locales
    val catalogue = app.packs.catalogue
    val packs by app.packs.state.collectAsStateWithLifecycle()
    var query by rememberSaveable { mutableStateOf("") }
    var chosen by rememberSaveable {
        mutableStateOf(
            app.settings.settings.value.languages.ifEmpty {
                catalogue.suggested(List(locales.size()) { locales[it] })
            }
        )
    }
    // Sorted once, so that rows do not jump away under the finger.
    val sorted = remember { catalogue.sorted(first = chosen) }
    val bytes = catalogue.downloadBytesFor(chosen, packs.installed.orEmpty())

    StepPage(
        R.string.onboarding_languages_title,
        R.string.onboarding_languages_body,
        content = {
            item {
                SearchField(
                    stringResource(R.string.languages_search),
                    query,
                    { query = it },
                    Modifier.padding(bottom = 12.dp)
                )
            }
            items(sorted.filter { it.matches(query) }, key = { it.tag }) { language ->
                val isChosen = language.code in chosen
                LanguageRow(
                    language,
                    Modifier
                        .pressable(role = Role.Checkbox) {
                            chosen = if (isChosen) chosen - language.code else chosen + language.code
                        }
                        .semantics { toggleableState = ToggleableState(isChosen) }
                ) {
                    Icon(
                        if (isChosen) Glyphs.Chosen else Glyphs.NotChosen,
                        null,
                        Modifier.size(26.dp),
                        tint = if (isChosen) Theme.look.text else Theme.look.line
                    )
                }
            }
        }
    ) {
        CapsuleButton(
            if (bytes > 0) {
                stringResource(R.string.onboarding_download, size(context, bytes))
            } else {
                stringResource(R.string.common_continue)
            },
            enabled = chosen.isNotEmpty()
        ) {
            // The user may have come back to change the choice.
            (app.settings.settings.value.languages - chosen.toSet()).forEach(app.packs::remove)
            app.packs.add(chosen)
            onNext()
        }
        Later(bytes > 0, onNext)
    }
}

/** Always takes its room, so the button above stands at one height on every step and does not jump. */
@Composable
private fun Later(isOffered: Boolean, onNext: () -> Unit) = Box(Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
    if (isOffered) TextAction(stringResource(R.string.onboarding_later), Modifier.fillMaxWidth(), onNext)
}

@Composable
private fun MicrophoneStep(onNext: () -> Unit) {
    val context = LocalContext.current
    // Whoever refuses goes on too, and the trial tells how to change it.
    val request = rememberMicrophoneRequest { onNext() }
    StepPage(R.string.onboarding_microphone_title, R.string.onboarding_microphone_body, hasVoice = hasRoomForVoice()) {
        CapsuleButton(stringResource(R.string.common_continue)) {
            if (DictationService.hasPermission(context)) onNext() else request()
        }
        Later(false, onNext)
    }
}

@Composable
private fun KeyboardStep(onNext: () -> Unit) {
    val context = LocalContext.current
    val isOn = rememberKeyboardIsOn()
    StepPage(
        if (isOn) R.string.anywhere_keyboard else R.string.onboarding_keyboard_title,
        if (isOn) R.string.onboarding_android_keyboard_on_body else R.string.anywhere_android_keyboard_body,
        content = {
            if (!isOn) return@StepPage
            item { KeyboardTrial() }
            item {
                CapsuleButton(
                    stringResource(R.string.anywhere_android_keyboard_switch),
                    Modifier.padding(top = 20.dp),
                    isMain = false
                ) { switchKeyboard(context) }
            }
        }
    ) {
        if (isOn) {
            CapsuleButton(stringResource(R.string.common_continue), onClick = onNext)
        } else {
            CapsuleButton(stringResource(R.string.common_open_settings)) { openKeyboardSettings(context) }
        }
        Later(!isOn, onNext)
    }
}

@Composable
private fun TileStep(onNext: () -> Unit) = StepPage(
    R.string.onboarding_android_tile_title,
    R.string.anywhere_android_tile_body,
    content = { item { AddTileButton() } }
) {
    CapsuleButton(stringResource(R.string.common_continue), onClick = onNext)
    Later(false, onNext)
}

/**
 * One step: a thought, what belongs to it, and what to do at the bottom.
 *
 * @param hasVoice shows a voice, from 0 to 1
 * @param voiceBottom from the bottom of the page to the voice
 */
@Composable
fun StepPage(
    @StringRes title: Int,
    @StringRes body: Int,
    hasMark: Boolean = false,
    hasVoice: Boolean = false,
    isVoiceOn: Boolean = true,
    voice: (Long) -> Float = ::demoLoudness,
    voiceBottom: Dp = 90.dp,
    list: LazyListState = rememberLazyListState(),
    content: LazyListScope.() -> Unit = {},
    buttons: @Composable ColumnScope.() -> Unit
) {
    Box(Modifier.widthIn(max = Theme.readableWidth).fillMaxSize(), Alignment.BottomCenter) {
        LazyColumn(
            Modifier.fillMaxSize(),
            list,
            PaddingValues(start = Theme.margin, end = Theme.margin, top = 12.dp, bottom = 180.dp)
        ) {
            item {
                if (hasMark) {
                    Icon(
                        painterResource(R.drawable.ic_mark),
                        null,
                        // The picture has a margin of its own.
                        Modifier.padding(vertical = 32.dp).offset(x = (-8).dp).size(112.dp)
                    )
                }
                Text(
                    stringResource(title),
                    Modifier.padding(bottom = 12.dp).semantics { heading() },
                    style = Theme.title
                )
                Text(
                    stringResource(body),
                    Modifier.padding(bottom = 24.dp),
                    style = Theme.body,
                    color = Theme.look.secondaryText
                )
            }
            content()
        }
        // What went up out of sight fades out too.
        if (list.canScrollBackward) {
            Spacer(Modifier.align(Alignment.TopCenter).fillMaxWidth().height(24.dp).rotate(180f).bottomFade(24.dp))
        }
        if (hasVoice) {
            LiveWave(voice, isVoiceOn, Modifier.padding(bottom = voiceBottom).fillMaxWidth().height(WAVE_HEIGHT))
        }
        Column(
            Modifier
                .fillMaxWidth()
                .bottomFade(30.dp)
                .padding(start = Theme.margin, end = Theme.margin, top = 36.dp, bottom = 12.dp),
            content = buttons
        )
    }
}

private val BAR_HEIGHT = 52.dp
