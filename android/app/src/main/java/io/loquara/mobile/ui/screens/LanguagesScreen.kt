package io.loquara.mobile.ui.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.Language
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.components.Caption
import io.loquara.mobile.ui.components.DownloadStatus
import io.loquara.mobile.ui.components.GroupTitle
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.LanguageRow
import io.loquara.mobile.ui.components.Page
import io.loquara.mobile.ui.components.SearchField
import io.loquara.mobile.ui.components.SwitchRow
import io.loquara.mobile.ui.components.downloadBytesFor
import io.loquara.mobile.ui.components.matches
import io.loquara.mobile.ui.components.pressable
import io.loquara.mobile.ui.components.sorted
import io.loquara.mobile.ui.light.Globe
import io.loquara.mobile.ui.size

/** The user's own languages, which one to dictate in, and all others to add. */
@Composable
fun LanguagesScreen(app: LoquaraApp, navigator: Navigator) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val packs by app.packs.state.collectAsStateWithLifecycle()
    var query by rememberSaveable { mutableStateOf("") }
    val catalogue = app.packs.catalogue
    val sorted = remember { catalogue.sorted() }
    val codes = settings.languages

    Page(stringResource(R.string.languages_title), navigator::back) {
        if (codes.size > 1) {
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
        if (codes.isNotEmpty()) item("yours") { GroupTitle(stringResource(R.string.languages_yours)) }
        items(codes.mapNotNull(catalogue::language), key = { it.tag }) { language ->
            val download = app.packs.downloadOf(language.code, packs)
            Column(Modifier.animateItem()) {
                UserLanguage(
                    language,
                    download,
                    isChosen = settings.language == language.code,
                    onChoose = if (codes.size > 1) {
                        { app.settings.update { it.copy(language = language.code) } }
                    } else {
                        null
                    },
                    onRemove = { app.packs.remove(language.code) }
                )
                if (download is Download.Failed) {
                    DownloadStatus(download, app.packs::downloadMissing, Modifier.padding(bottom = 12.dp))
                }
            }
        }
        item("add") { GroupTitle(stringResource(R.string.languages_add)) }
        item("search") {
            SearchField(
                stringResource(R.string.languages_search),
                query,
                { query = it },
                Modifier.padding(bottom = 12.dp)
            )
        }
        items(sorted.filter { it.code !in codes && it.matches(query) }, key = { it.tag }) { language ->
            val bytes = catalogue.downloadBytesFor(listOf(language.code), packs.installed.orEmpty())
            LanguageRow(language, Modifier.animateItem().pressable { app.packs.add(listOf(language.code)) }) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(14.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Caption(
                        if (bytes > 0) {
                            size(LocalContext.current, bytes)
                        } else {
                            stringResource(R.string.languages_included)
                        }
                    )
                    Icon(Icons.Rounded.Add, null, Modifier.size(20.dp))
                }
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
        val status = when (download) {
            is Download.Running -> {
                val percent = (download.fraction * 100).toInt()
                Globe(34.dp, Modifier.padding(end = 14.dp), progress = download.fraction)
                stringResource(R.string.languages_downloading, "$percent")
            }

            Download.Waiting -> {
                Globe(34.dp, Modifier.padding(end = 14.dp), progress = 0f)
                stringResource(R.string.languages_waiting)
            }

            else -> null
        }
        LanguageRow(language, Modifier.weight(1f).then(choice), status) {
            if (isChosen) Icon(Icons.Rounded.Check, null, Modifier.size(20.dp))
        }
        // The cross ends where the text of the page does.
        IconAction(
            Icons.Rounded.Close,
            stringResource(R.string.languages_remove, language.displayName()),
            Modifier.offset(x = 14.dp),
            onClick = onRemove
        )
    }
}
