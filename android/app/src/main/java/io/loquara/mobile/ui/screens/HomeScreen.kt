package io.loquara.mobile.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.DictationState
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.notes.Note
import io.loquara.mobile.notes.matching
import io.loquara.mobile.ui.Block
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.NoteActions
import io.loquara.mobile.ui.Screen
import io.loquara.mobile.ui.Spoken
import io.loquara.mobile.ui.components.Notices
import io.loquara.mobile.ui.components.SearchField
import io.loquara.mobile.ui.components.bottomFade
import io.loquara.mobile.ui.light.LiveWave
import io.loquara.mobile.ui.light.SpectrumText
import io.loquara.mobile.ui.theme.Theme

/** The room the wave needs. */
val WAVE_HEIGHT = 268.dp

/** From the centre of the button up to the centre of the wave. */
private val WAVE_RISE = 146.dp

/** Three rows. */
private val HINT_HEIGHT = 76.dp

private val TOP_AND_SIDES = WindowInsetsSides.Top + WindowInsetsSides.Horizontal

/** The one place for notes and dictation. While somebody speaks, their words and their voice take over. */
@Composable
fun HomeScreen(app: LoquaraApp, navigator: Navigator, actions: NoteActions, spoken: Spoken, onDictate: () -> Unit) {
    val context = LocalContext.current
    val notes by app.notes.notes.collectAsStateWithLifecycle()
    val state by app.dictation.state.collectAsStateWithLifecycle()
    var isSearching by rememberSaveable { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    val isBusy = state.phase != Phase.Idle
    val endSearch = {
        isSearching = false
        query = ""
    }

    LaunchedEffect(isBusy) { if (isBusy) endSearch() }
    BackHandler(isSearching, endSearch)
    // Leaving the app keeps recording; going back inside it must not lose what was said.
    BackHandler(state.phase == Phase.Recording) { DictationService.finish(context) }

    Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(TOP_AND_SIDES))) {
        Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
            if (isSearching) {
                SearchField(
                    stringResource(R.string.notes_search),
                    query,
                    { query = it },
                    Modifier.widthIn(max = Theme.readableWidth).padding(horizontal = Theme.margin),
                    endSearch
                )
            }
            Notes(notes, spoken.session, isBusy, hint(state) != null, isSearching, query, actions) {
                navigator.open(Screen.Note, it)
            }
        }
        AnimatedVisibility(!isSearching, Modifier.align(Alignment.BottomCenter), fadeIn(), fadeOut()) {
            Bottom(app, navigator, actions, onDictate) { isSearching = true }
        }
    }
}

@Composable
private fun Notes(
    notes: List<Note>?,
    session: Spoken.Session,
    isBusy: Boolean,
    hasHint: Boolean,
    isSearching: Boolean,
    query: String,
    actions: NoteActions,
    onOpen: (Long) -> Unit
) {
    val list = rememberLazyListState()
    val shown = remember(notes, query, isSearching, session.note) {
        notes.orEmpty().matching(query).filter { isSearching || it.id != session.note }
    }
    // The notes leave quickly and come back gently from below.
    val reveal by animateFloatAsState(
        if (isBusy) 0f else 1f,
        if (isBusy) tween(200) else tween(600, delayMillis = 200),
        label = "notes"
    )
    val hasNotes by remember { derivedStateOf { reveal > 0 } }
    val revealed = Modifier.graphicsLayer {
        alpha = reveal
        translationY = if (isBusy) 0f else (1 - reveal) * 22.dp.toPx()
    }

    val blocks = remember(session.phrases) { Block.of(session.phrases) }
    val note = notes?.find { it.id == session.note }

    LaunchedEffect(session) { list.scrollToItem(0) }
    LaunchedEffect(session.phrases, isBusy, hasHint) { if (isBusy) list.animateScrollToItem(blocks.size) }
    LaunchedEffect(isBusy) { if (!isBusy) list.animateScrollToItem(0) }

    LazyColumn(
        Modifier
            .widthIn(max = Theme.readableWidth)
            .fillMaxSize()
            .then(if (isSearching) Modifier.imePadding() else Modifier),
        list,
        PaddingValues(
            start = Theme.margin,
            end = Theme.margin,
            top = if (isSearching) 12.dp else 28.dp,
            bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding() +
                if (isBusy) 0.dp else 170.dp
        )
    ) {
        if (!isSearching) {
            items(blocks.size - 1, key = { "words $it" }) { Words(blocks[it], note, actions, onOpen) }
        }
        item("words") { if (!isSearching) NewestWords(session, note, actions, onOpen) }
        // Keeps the newest words above the wave and the hint.
        item("room") {
            val room = WAVE_RISE + WAVE_HEIGHT / 2 + if (hasHint) 20.dp + HINT_HEIGHT else 20.dp
            Spacer(Modifier.height(if (isBusy) room else 0.dp))
        }
        if (!hasNotes) return@LazyColumn
        if (shown.isNotEmpty() && session.phrases.isNotEmpty() && !isSearching) {
            item("line") {
                Spacer(
                    Modifier
                        .padding(top = 18.dp, bottom = 8.dp)
                        .fillMaxWidth()
                        .height(1.dp)
                        .then(revealed)
                        .background(Theme.look.line)
                )
            }
        }
        items(shown, key = { it.id }) { note ->
            // A deleted note fades, and then the gap closes.
            val moves = Modifier.animateItem(fadeOutSpec = tween(100), placementSpec = tween(160, delayMillis = 100))
            NoteRow(note, actions, moves.then(revealed)) { onOpen(note.id) }
        }
        when {
            shown.isNotEmpty() || notes == null -> Unit

            query.isNotBlank() -> item("nothing") {
                Text(
                    stringResource(R.string.notes_no_results, query.trim()),
                    style = Theme.note,
                    color = Theme.look.secondaryText
                )
            }

            notes.isEmpty() -> item("empty") { EmptyNotes(revealed) }
        }
    }
}

@Composable
private fun NewestWords(session: Spoken.Session, note: Note?, actions: NoteActions, onOpen: (Long) -> Unit) {
    AnimatedContent(
        session,
        transitionSpec = { fadeIn(tween(0)) togetherWith fadeOut(tween(250)) using SizeTransform(clip = false) },
        label = "words"
    ) { shown ->
        val blocks = remember(shown.phrases) { Block.of(shown.phrases) }
        key(blocks.size) { Words(blocks.last(), note.takeIf { shown === session }, actions, onOpen) }
    }
}

@Composable
private fun Words(block: Block, note: Note?, actions: NoteActions, onOpen: (Long) -> Unit) =
    NoteMenu(note, actions, { note?.let { onOpen(it.id) } }) {
        val space = with(LocalDensity.current) { (Theme.speech.fontSize * Theme.speech.lineHeight.value).toDp() }
        SpectrumText(block.phrases, Theme.speech, Modifier.padding(bottom = if (block.isApart) space else 0.dp))
    }

@Composable
private fun EmptyNotes(modifier: Modifier) {
    Column(modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(16.dp)) {
        Text(stringResource(R.string.notes_empty_title), style = Theme.title)
        Text(stringResource(R.string.notes_empty_body), style = Theme.body, color = Theme.look.secondaryText)
    }
}

@Composable
private fun Bottom(
    app: LoquaraApp,
    navigator: Navigator,
    actions: NoteActions,
    onDictate: () -> Unit,
    onSearch: () -> Unit
) {
    val state by app.dictation.state.collectAsStateWithLifecycle()
    val isBusy = state.phase != Phase.Idle
    Box(Modifier.fillMaxWidth(), Alignment.BottomCenter) {
        AnimatedVisibility(!isBusy, enter = fadeIn(), exit = fadeOut()) {
            Spacer(Modifier.fillMaxWidth().height(230.dp).bottomFade(126.dp))
        }
        LiveWave(
            { app.dictation.level.value },
            isOn = state.phase == Phase.Recording,
            Modifier
                .navigationBarsPadding()
                .padding(bottom = BUTTON_CENTRE + WAVE_RISE - WAVE_HEIGHT / 2)
                .fillMaxWidth()
                .height(WAVE_HEIGHT)
        )
        Column(
            Modifier.navigationBarsPadding().widthIn(max = Theme.readableWidth),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            if (isBusy) {
                Hint(hint(state), Modifier.padding(bottom = WAVE_RISE + 70.dp))
            } else {
                Notices(app, actions, state) { navigator.open(Screen.Languages) }
            }
            DictationBar(app, state, onDictate, onSearch) { navigator.open(Screen.Settings) }
        }
    }
}

/** What the user should know while they speak, if anything. */
@Composable
private fun hint(state: DictationState): String? {
    val (advice, minutes) = state.advice to state.minutesLeft
    return when {
        state.isPaused -> stringResource(R.string.record_waiting)
        advice != null -> stringResource(advice.message)
        minutes != null -> stringResource(R.string.record_little_room, minutes.toString())
        else -> null
    }
}

@Composable
private fun Hint(hint: String?, modifier: Modifier) {
    AnimatedContent(
        hint,
        modifier.semantics { liveRegion = LiveRegionMode.Polite },
        transitionSpec = { fadeIn() togetherWith fadeOut() },
        label = "hint"
    ) { shown ->
        if (shown != null) {
            Text(
                shown,
                Modifier.padding(horizontal = Theme.margin),
                style = Theme.label,
                color = Theme.look.secondaryText,
                textAlign = TextAlign.Center
            )
        }
    }
}
