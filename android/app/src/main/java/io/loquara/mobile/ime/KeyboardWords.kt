package io.loquara.mobile.ime

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.LanguageOffer
import io.loquara.mobile.dictation.OfferStep
import io.loquara.mobile.dictation.OfferSurface
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.settings.TextStyle
import io.loquara.mobile.ui.Block
import io.loquara.mobile.ui.components.Announcement
import io.loquara.mobile.ui.components.pressable
import io.loquara.mobile.ui.light.SpectrumText
import io.loquara.mobile.ui.size
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.delay

/** What the top of the keyboard shows. */
private enum class Shown { Chips, Words, Message, Offer }

/** What to dictate in and how, then the words as they come, then a short word about the outcome. */
@Composable
fun KeyboardWords(app: LoquaraApp, isPassword: Boolean, actions: KeyboardActions, modifier: Modifier = Modifier) {
    val state by app.dictation.state.collectAsStateWithLifecycle()
    val offer = state.offer?.takeIf { it.surface == OfferSurface.Keyboard && !isPassword }
    // Every dictation starts without an error, so the same one shows again after the next.
    var isErrorOver by remember(state.error) { mutableStateOf(false) }
    LaunchedEffect(state.error) {
        if (state.error == null) return@LaunchedEffect
        delay(ERROR_MS)
        isErrorOver = true
    }
    val words = newest((state.phrases + state.tentative).filter { it.isNotEmpty() })
    val message = when {
        state.phase == Phase.Transcribing -> stringResource(R.string.record_transcribing).takeIf { words.isEmpty() }
        state.isPaused -> stringResource(R.string.record_waiting)
        state.phase == Phase.Recording -> state.advice?.let { stringResource(it.message) }
            ?: stringResource(R.string.record_listening).takeIf { words.isEmpty() }
        offer != null -> null
        else -> state.error?.takeUnless { isErrorOver }?.let { stringResource(it.message) }
            ?: stringResource(R.string.keyboard_android_password).takeIf { isPassword }
    }
    val shown = when {
        message != null -> Shown.Message
        state.phase != Phase.Idle -> Shown.Words
        offer != null -> Shown.Offer
        else -> Shown.Chips
    }
    AnimatedContent(shown, modifier, transitionSpec = { fadeIn() togetherWith fadeOut() }, label = "words") {
        when (it) {
            Shown.Chips -> Chips(app, actions)
            Shown.Words -> Words(words)
            Shown.Message -> Message(message)
            Shown.Offer -> if (offer != null) OfferStrip(app, offer, actions)
        }
    }
}

@Composable
private fun OfferStrip(app: LoquaraApp, offer: LanguageOffer, actions: KeyboardActions) {
    val context = LocalContext.current
    LaunchedEffect(offer.code, offer.step) {
        if (offer.step is OfferStep.Asking || offer.step is OfferStep.Done) {
            delay(OFFER_MS)
            app.dictation.endOffer()
        }
    }
    val contentModifier = Modifier
        .fillMaxSize()
        .padding(horizontal = 16.dp)
        .semantics { liveRegion = LiveRegionMode.Polite }
    when (val step = offer.step) {
        OfferStep.Asking -> {
            val heard = stringResource(R.string.offer_heard, offer.languageName)
            val addLabel = if (offer.downloadBytes > 0) {
                stringResource(R.string.offer_add_size, size(context, offer.downloadBytes))
            } else {
                stringResource(R.string.offer_add)
            }
            Column(contentModifier, Arrangement.Center) {
                Announcement(heard)
                Text(heard, style = Theme.caption, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(
                    Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(16.dp, Alignment.End),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    StripAction(stringResource(R.string.offer_not_now), app.dictation::declineOffer)
                    StripPrimaryAction(addLabel, app.dictation::acceptOffer)
                }
            }
        }

        is OfferStep.Downloading -> {
            val failure = step.failure
            if (failure != null) {
                val reason = stringResource(failure.message)
                Column(contentModifier, Arrangement.Center) {
                    Announcement(reason)
                    Text(reason, style = Theme.caption, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(16.dp, Alignment.End),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        StripAction(stringResource(R.string.common_cancel), app.dictation::declineOffer)
                        StripPrimaryAction(stringResource(R.string.common_try_again), app.dictation::retryOffer)
                    }
                }
            } else {
                val status = step.percent?.let { stringResource(R.string.languages_downloading, "$it") }
                    ?: stringResource(R.string.languages_waiting)
                val look = Theme.look
                Row(contentModifier, Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp)) {
                        Text(status, style = Theme.caption, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Box(Modifier.fillMaxWidth().height(1.5.dp).background(look.line)) {
                            Box(Modifier.fillMaxWidth((step.percent ?: 0) / 100f).height(1.5.dp).background(look.text))
                        }
                    }
                    Chip(stringResource(R.string.common_cancel), onClick = app.dictation::declineOffer)
                }
            }
        }

        OfferStep.Reading -> Box(contentModifier, Alignment.CenterStart) {
            Text(
                stringResource(R.string.offer_reading),
                style = Theme.caption,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }

        is OfferStep.Done -> {
            val done = stringResource(R.string.offer_done)
            Row(contentModifier, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                Announcement(done)
                Column(Modifier.weight(1f)) {
                    Text(done, style = Theme.caption, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(
                        step.text,
                        style = Theme.caption,
                        color = Theme.look.secondaryText,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Chip(stringResource(R.string.keyboard_paste), isOn = true) {
                    actions.onPaste(step.text)
                    app.dictation.endOffer()
                }
                Chip(stringResource(R.string.common_copy), onClick = app.dictation::copyOffer)
            }
        }
    }
}

@Composable
private fun StripAction(text: String, onClick: () -> Unit) = Box(
    Modifier.height(34.dp).pressable(onClick = onClick),
    Alignment.Center
) { Text(text, style = Theme.label, maxLines = 1) }

@Composable
private fun StripPrimaryAction(text: String, onClick: () -> Unit) {
    val look = Theme.look
    Box(
        Modifier
            .height(32.dp)
            .pressable(onClick = onClick)
            .background(look.text, CircleShape)
            .padding(horizontal = 14.dp),
        Alignment.Center
    ) { Text(text, style = Theme.caption, color = look.background, maxLines = 1) }
}

/** As much of a long text as the rows need. The line break keeps the end in its place when the beginning goes. */
private fun newest(words: List<String>): List<String> {
    val blocks = Block.of(words).takeLast(2)
    return blocks.first().phrases + blocks.drop(1).flatMap { listOf("\n" + it.phrases.first()) + it.phrases.drop(1) }
}

/** The newest two rows. */
@Composable
private fun Words(words: List<String>) = Box(
    Modifier.fillMaxSize().padding(horizontal = 16.dp),
    Alignment.CenterStart
) {
    val style = Theme.keyboardSpeech
    val height = with(LocalDensity.current) { (style.fontSize * style.lineHeight.value * 2).toDp() }
    SpectrumText(
        words,
        style,
        Modifier
            .fillMaxWidth()
            .height(height)
            // Older rows are cut off, but the light below the newest one is not.
            .drawWithContent {
                clipRect(
                    -size.width,
                    0f,
                    2 * size.width,
                    2 * size.height
                ) { this@drawWithContent.drawContent() }
            }
            .wrapContentHeight(Alignment.Bottom, unbounded = true)
    )
}

@Composable
private fun Message(text: String?) {
    // Stays while it fades out.
    var last by remember { mutableStateOf(text.orEmpty()) }
    if (text != null) last = text
    Box(
        Modifier.fillMaxSize().padding(horizontal = 16.dp).semantics { liveRegion = LiveRegionMode.Polite },
        Alignment.CenterStart
    ) { Text(last, style = Theme.caption, maxLines = 2, overflow = TextOverflow.Ellipsis) }
}

@Composable
private fun Chips(app: LoquaraApp, actions: KeyboardActions) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val notes by app.notes.notes.collectAsStateWithLifecycle()
    val isWaiting by app.dictation.pending.isWaiting.collectAsStateWithLifecycle()
    var isChoosingStyle by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxSize().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp),
        Arrangement.spacedBy(8.dp),
        Alignment.CenterVertically
    ) {
        if (isChoosingStyle) {
            TextStyle.entries.forEach { style ->
                Chip(stringResource(style.title), isOn = style == settings.style) {
                    app.settings.update { it.copy(style = style) }
                    isChoosingStyle = false
                }
            }
            return@Row
        }
        if (settings.languages.size > 1) {
            Chip(
                settings.language?.let { app.packs.catalogue.language(it)?.displayName() }
                    ?: context.getString(R.string.languages_auto_short),
                stringResource(R.string.languages_dictate_in)
            ) { app.settings.update { it.withNextLanguage() } }
        }
        Chip(stringResource(settings.style.title), stringResource(R.string.keyboard_style)) { isChoosingStyle = true }
        val last = notes?.firstOrNull() ?: return@Row
        Chip(stringResource(R.string.keyboard_paste), stringResource(R.string.keyboard_paste_last), isOn = isWaiting) {
            actions.onPaste(last.text)
        }
    }
}

/** @param label what [text] is the value of */
@Composable
fun Chip(text: String, label: String? = null, isOn: Boolean = false, onClick: () -> Unit) {
    val look = Theme.look
    Box(
        Modifier.fillMaxHeight().pressable(onClick = onClick).semantics {
            selected = isOn
            if (label == null) return@semantics
            contentDescription = label
            stateDescription = text
        },
        Alignment.Center
    ) {
        Box(
            Modifier
                .background(if (isOn) look.text else look.fill, CircleShape)
                .height(36.dp)
                .widthIn(min = 48.dp)
                .padding(horizontal = 14.dp),
            Alignment.Center
        ) { Text(text, style = Theme.caption, color = if (isOn) look.background else look.text, maxLines = 1) }
    }
}

private const val ERROR_MS = 5_000L
private const val OFFER_MS = 15_000L
