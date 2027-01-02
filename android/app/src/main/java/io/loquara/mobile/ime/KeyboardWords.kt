package io.loquara.mobile.ime

import android.content.res.Configuration
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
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
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalConfiguration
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
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.LanguageOffer
import io.loquara.mobile.dictation.OfferStep
import io.loquara.mobile.dictation.OfferSurface
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.settings.TextStyle
import io.loquara.mobile.speech.DownloadFailure
import io.loquara.mobile.ui.Block
import io.loquara.mobile.ui.components.Announcement
import io.loquara.mobile.ui.components.CardButton
import io.loquara.mobile.ui.components.Glyphs
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.offerWords
import io.loquara.mobile.ui.components.pressable
import io.loquara.mobile.ui.light.Globe
import io.loquara.mobile.ui.light.SpectrumText
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.delay

/** What the top of the keyboard shows. */
private enum class Shown { Chips, Words, Message, Offer }

/** What to dictate in and how, then the words as they come, then a short word about the outcome. */
@Composable
fun KeyboardWords(
    app: LoquaraApp,
    isPassword: Boolean,
    actions: KeyboardActions,
    modifier: Modifier = Modifier,
    isCollapsed: Boolean = false,
    onExpand: () -> Unit = {}
) {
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
        offer != null && !isCollapsed -> Shown.Offer
        else -> Shown.Chips
    }
    AnimatedContent(shown, modifier, transitionSpec = { fadeIn() togetherWith fadeOut() }, label = "words") {
        when (it) {
            Shown.Chips -> Chips(app, actions, offer.takeIf { isCollapsed }, onExpand)
            Shown.Words -> Words(words)
            Shown.Message -> Message(message)
            Shown.Offer -> if (offer != null) OfferStrip(app, offer, actions)
        }
    }
}

/** One line about an offer, in the height of the words. */
@Composable
private fun OfferStrip(app: LoquaraApp, offer: LanguageOffer, actions: KeyboardActions) {
    val dictation = app.dictation
    val step = offer.step
    val words = offerWords(offer)
    val configuration = LocalConfiguration.current
    val close = if (step is OfferStep.Done) dictation::endOffer else dictation::declineOffer
    val main: Pair<String, () -> Unit>? = when {
        step == OfferStep.Asking -> stringResource(R.string.foreign_add) to dictation::acceptOffer

        step == OfferStep.Failed ||
            step is OfferStep.Downloading && step.failure != null && step.failure != DownloadFailure.Network ->
            stringResource(R.string.common_try_again) to dictation::retryOffer

        step is OfferStep.Done -> {
            val original = step.original
            val isReplaceable = original != null && actions.canReplace(original)
            stringResource(if (isReplaceable) R.string.foreign_replace else R.string.keyboard_paste) to {
                if (isReplaceable) actions.onReplace(original.orEmpty(), step.text) else actions.onPaste(step.text)
                dictation.endOffer()
            }
        }

        else -> null
    }
    val title = if (step == OfferStep.Asking) {
        stringResource(R.string.foreign_question_short, offer.title)
    } else {
        words.title
    }
    val body = when {
        step is OfferStep.Downloading && step.failure == DownloadFailure.Network ->
            stringResource(R.string.foreign_offline_short)

        step != OfferStep.Asking -> words.body

        offer.downloadBytes > 0 -> stringResource(R.string.foreign_size, offer.downloadMegabytes)

        else -> null
    }
    Announcement(words.title)
    if (configuration.orientation == Configuration.ORIENTATION_LANDSCAPE) {
        Row(Modifier.fillMaxSize().padding(horizontal = 12.dp), Arrangement.Center, Alignment.CenterVertically) {
            val text = main?.let { "$title ${it.first}" } ?: title
            Chip(text, isOn = main != null) { main?.second?.invoke() }
            if (step != OfferStep.Reading) IconAction(Glyphs.Close, R.string.common_close, onClick = close)
        }
        return
    }
    BoxWithConstraints(Modifier.fillMaxSize().padding(horizontal = 10.dp), Alignment.Center) {
        // The words need the room more than the globe does.
        var isCramped by remember(title, maxWidth) { mutableStateOf(false) }
        val hasGlobe = !isCramped && maxWidth >= NARROW_STRIP && LocalDensity.current.fontScale < LARGE_TEXT
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (hasGlobe) {
                Globe(
                    40.dp,
                    Modifier.padding(start = 6.dp, end = 6.dp),
                    progress = (step as? OfferStep.Downloading)?.let { (it.percent ?: 0) / 100f },
                    isColourless = (step as? OfferStep.Downloading)?.failure != null,
                    isGreeting = step == OfferStep.Asking,
                    isReading = step == OfferStep.Reading
                )
            }
            Column(Modifier.weight(1f).padding(start = 8.dp).fitHeight(MOST_TEXT)) {
                if (step is OfferStep.Done) {
                    Text(step.text, style = Theme.caption, maxLines = 2, overflow = TextOverflow.Ellipsis)
                } else {
                    Text(
                        title,
                        style = Theme.headline,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        // The globe gives way before the words take a second row.
                        onTextLayout = { layout -> if (layout.lineCount > 1) isCramped = true }
                    )
                    body?.let {
                        Text(it, style = Theme.caption, color = Theme.look.cardText, maxLines = 2)
                    }
                }
            }
            if (step != OfferStep.Reading) IconAction(Glyphs.Close, R.string.common_close, onClick = close)
            main?.let { (label, onClick) -> CardButton(label, isMain = true, height = 40.dp, onClick = onClick) }
        }
    }
}

/**
 * The keyboard never changes its height, so large text that does not fit between [most] gets smaller as a whole
 * instead of being cut off or touching the edge.
 */
private fun Modifier.fitHeight(most: Dp) = layout { measurable, constraints ->
    val text = measurable.measure(constraints.copy(minHeight = 0, maxHeight = Constraints.Infinity))
    val height = minOf(text.height, most.roundToPx())
    val scale = height.toFloat() / text.height
    layout(text.width, height) {
        text.placeWithLayer(0, (height - text.height) / 2) {
            scaleX = scale
            scaleY = scale
            transformOrigin = TransformOrigin(if (layoutDirection == LayoutDirection.Ltr) 0f else 1f, 0.5f)
        }
    }
}

/** Whether the offer shows a white button, next to which dictating steps back. */
fun hasMainAction(offer: LanguageOffer): Boolean = when (val step = offer.step) {
    OfferStep.Asking, OfferStep.Failed, is OfferStep.Done -> true
    is OfferStep.Downloading -> step.failure != null && step.failure != DownloadFailure.Network
    OfferStep.Reading -> false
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
    ) {
        Text(
            last,
            Modifier.fitHeight(MOST_TEXT),
            style = Theme.caption,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun Chips(app: LoquaraApp, actions: KeyboardActions, collapsed: LanguageOffer?, onExpand: () -> Unit) {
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
        // Typing put the question aside, it is still there.
        if (collapsed != null) {
            val question = offerWords(collapsed).title
            Box(
                Modifier.size(48.dp).pressable(onClick = onExpand).semantics { contentDescription = question },
                Alignment.Center
            ) { Globe(28.dp) }
        }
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

/** Of the 64 of the words, so that 6 stay free above and below. */
private val MOST_TEXT = 52.dp
private const val ERROR_MS = 5_000L
private const val LARGE_TEXT = 1.3f
private val NARROW_STRIP = 340.dp
