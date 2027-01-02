package io.loquara.mobile.ui.screens

import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.settings.Settings
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.Language
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.components.Caption
import io.loquara.mobile.ui.components.CardButton
import io.loquara.mobile.ui.components.CardSlot
import io.loquara.mobile.ui.components.CompactCard
import io.loquara.mobile.ui.components.DownloadStatus
import io.loquara.mobile.ui.components.Glyphs
import io.loquara.mobile.ui.components.GroupTitle
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.LanguageRow
import io.loquara.mobile.ui.components.Page
import io.loquara.mobile.ui.components.SearchField
import io.loquara.mobile.ui.components.SwitchRow
import io.loquara.mobile.ui.components.downloadBytesFor
import io.loquara.mobile.ui.components.matches
import io.loquara.mobile.ui.components.pressable
import io.loquara.mobile.ui.components.rememberUndoMillis
import io.loquara.mobile.ui.components.sorted
import io.loquara.mobile.ui.light.Globe
import io.loquara.mobile.ui.size
import io.loquara.mobile.ui.theme.Theme
import kotlinx.coroutines.delay

/** A search, the user's own languages, which one to dictate in, and all others to add. */
@Composable
fun LanguagesScreen(app: LoquaraApp, navigator: Navigator) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val packs = app.packs.state.collectAsStateWithLifecycle()
    val installed by remember { derivedStateOf { packs.value.installed.orEmpty() } }
    var query by rememberSaveable { mutableStateOf("") }
    // The settings as they were when a language was removed, as long as that can be taken back.
    var removed by remember { mutableStateOf<Pair<Language, Settings>?>(null) }
    val catalogue = app.packs.catalogue
    val sorted = remember { catalogue.sorted() }
    val codes = settings.languages
    val yours = codes.mapNotNull(catalogue::language).filter { it.matches(query) }
    val others = sorted.filter { it.code !in codes && it.matches(query) }
    val view = LocalView.current
    val context = LocalContext.current
    DisposableEffect(Unit) { onDispose { app.packs.forgetRemoved() } }

    val undo: @Composable BoxScope.() -> Unit = {
        CardSlot(removed, Modifier.align(Alignment.BottomCenter)) { (language, before) ->
            val millis = rememberUndoMillis()
            LaunchedEffect(language) {
                delay(millis)
                removed = null
                app.packs.forgetRemoved()
            }
            CompactCard(stringResource(R.string.languages_removed, language.displayName())) {
                CardButton(stringResource(R.string.common_undo), height = 40.dp) {
                    removed = null
                    app.packs.restore(language.code, before)
                }
            }
        }
    }

    Page(stringResource(R.string.languages_title), navigator::back, undo) {
        item("search") {
            SearchField(
                stringResource(R.string.languages_search),
                query,
                { query = it },
                Modifier.padding(bottom = 12.dp)
            )
        }
        if (codes.size > 1 && query.isBlank()) {
            item("auto") {
                SwitchRow(
                    stringResource(R.string.languages_auto),
                    stringResource(R.string.languages_auto_body),
                    settings.language == null
                ) { detects ->
                    app.settings.update { it.copy(language = if (detects) null else it.languages.firstOrNull()) }
                }
            }
        }
        if (codes.isEmpty() && query.isBlank()) {
            item("none") {
                Text(stringResource(R.string.error_no_language), Modifier.padding(vertical = 12.dp), style = Theme.body)
            }
        }
        if (yours.isNotEmpty()) item("yours") { GroupTitle(stringResource(R.string.languages_yours)) }
        items(yours, key = { it.tag }) { language ->
            // Each row watches its own download, so progress redraws no other.
            val download by remember(language) { derivedStateOf { app.packs.downloadOf(language.code, packs.value) } }
            Column(Modifier.animateItem(placementSpec = tween(MOVE_MS))) {
                UserLanguage(
                    language,
                    download,
                    isChosen = settings.language == language.code,
                    onChoose = if (codes.size > 1) {
                        { app.settings.update { it.copy(language = language.code) } }
                    } else {
                        null
                    },
                    onRemove = {
                        removed = language to app.settings.settings.value
                        app.packs.removeForNow(language.code)
                    }
                )
                if (download is Download.Failed) {
                    DownloadStatus(download, app.packs::downloadMissing, Modifier.padding(bottom = 12.dp))
                }
            }
        }
        if (others.isNotEmpty()) item("add") { GroupTitle(stringResource(R.string.languages_available)) }
        items(others, key = { it.tag }) { language ->
            val bytes = catalogue.downloadBytesFor(listOf(language.code), installed)
            val added = stringResource(R.string.foreign_added, language.displayName())
            val add = {
                // It may be the one that was just removed.
                if (removed?.first == language) removed = null
                app.packs.add(listOf(language.code))
                query = ""
                @Suppress("DEPRECATION")
                view.announceForAccessibility(added)
            }
            LanguageRow(language, Modifier.animateItem(placementSpec = tween(MOVE_MS)).pressable(onClick = add)) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Caption(if (bytes > 0) size(context, bytes) else stringResource(R.string.languages_included))
                    Icon(Glyphs.Add, null, Modifier.size(20.dp))
                }
            }
        }
        if (yours.isEmpty() && others.isEmpty()) {
            item("nothing") {
                Text(
                    stringResource(R.string.languages_nothing_found),
                    Modifier.padding(vertical = 12.dp).semantics { liveRegion = LiveRegionMode.Polite },
                    style = Theme.body,
                    color = Theme.look.secondaryText
                )
            }
        }
    }
}

/** @param onChoose null when there is nothing to choose from */
@Composable
private fun UserLanguage(
    language: Language,
    download: Download?,
    isChosen: Boolean,
    onChoose: (() -> Unit)?,
    onRemove: () -> Unit
) {
    val choice = if (onChoose == null) {
        Modifier
    } else {
        Modifier.pressable(role = Role.RadioButton, onClick = onChoose).semantics { selected = isChosen }
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        // The globe is the progress of a download, and only then there.
        val globe = Modifier.padding(end = 14.dp)
        val status = when (download) {
            is Download.Running -> {
                val percent = (download.fraction * 100).toInt()
                Globe(32.dp, globe, progress = percent / 100f)
                stringResource(R.string.languages_downloading, "$percent")
            }

            Download.Waiting -> {
                Globe(32.dp, globe, progress = 0f)
                stringResource(R.string.languages_waiting)
            }

            // What went wrong is said below, with what to do about it.
            is Download.Failed -> {
                Globe(32.dp, globe, progress = 0f, isColourless = true)
                null
            }

            null -> null
        }
        LanguageRow(language, Modifier.weight(1f).then(choice), status) {
            if (isChosen) Icon(Glyphs.Done, null, Modifier.size(20.dp))
        }
        // The cross ends where the text of the page does.
        IconAction(
            Glyphs.Close,
            stringResource(R.string.languages_remove, language.displayName()),
            Modifier.offset(x = 14.dp),
            onClick = onRemove
        )
    }
}

/** A row moves from one list to the other. */
private const val MOVE_MS = 200
