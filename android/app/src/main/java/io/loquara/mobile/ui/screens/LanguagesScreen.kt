package io.loquara.mobile.ui.screens

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.Language
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.Screen
import io.loquara.mobile.ui.components.ChoiceRow
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.ListRow
import io.loquara.mobile.ui.components.SearchField
import io.loquara.mobile.ui.components.SectionTitle
import io.loquara.mobile.ui.components.TopBar
import io.loquara.mobile.ui.describe
import io.loquara.mobile.ui.size
import java.text.Collator

/** Which language to dictate in, and the user's own list of them. */
@Composable
fun LanguagesScreen(app: LoquaraApp, navigator: Navigator) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val packs by app.packs.state.collectAsStateWithLifecycle()
    val several = settings.languages.size > 1

    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 32.dp)) {
        item { TopBar(stringResource(R.string.languages_title), navigator::back) }
        if (several) {
            item {
                ChoiceRow(
                    stringResource(R.string.languages_auto),
                    stringResource(R.string.languages_auto_body),
                    selected = settings.language == null,
                    onSelect = { app.settings.update { it.copy(language = null) } }
                )
            }
        }
        items(settings.languages.mapNotNull(app.packs.catalogue::language), key = { it.code }) { language ->
            val download = app.packs.downloadOf(language.code, packs)
            Column(Modifier.animateItem()) {
                ChoiceRow(
                    language.displayName(),
                    download?.describe(context),
                    selected = if (several) settings.language == language.code else null,
                    onSelect = { app.settings.update { it.copy(language = language.code) } }
                ) {
                    if (download is Download.Failed) {
                        IconAction(Icons.Rounded.Refresh, R.string.common_try_again, app.packs::downloadMissing)
                    }
                    IconAction(
                        Icons.Rounded.Close,
                        stringResource(R.string.languages_remove, language.displayName())
                    ) { app.packs.remove(language.code) }
                }
                if (download is Download.Running) {
                    LinearProgressIndicator(
                        progress = { download.fraction },
                        Modifier.fillMaxWidth().padding(horizontal = 24.dp)
                    )
                }
            }
        }
        item {
            ListRow(
                stringResource(R.string.languages_add),
                icon = Icons.Rounded.Add
            ) { navigator.open(Screen.AddLanguage) }
        }
    }
}

@Composable
fun AddLanguageScreen(app: LoquaraApp, navigator: Navigator) {
    Column(Modifier.fillMaxSize().imePadding()) {
        TopBar(stringResource(R.string.languages_add), navigator::back)
        LanguagePicker(app, Modifier.weight(1f)) { language ->
            app.packs.add(listOf(language.code))
            navigator.back()
        }
    }
}

/** All languages the user does not have yet, by name in the app's language. */
@Composable
private fun LanguagePicker(app: LoquaraApp, modifier: Modifier = Modifier, onPick: (Language) -> Unit) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val packs by app.packs.state.collectAsStateWithLifecycle()
    var query by rememberSaveable { mutableStateOf("") }
    val catalogue = app.packs.catalogue
    val sorted = remember(settings.languages) {
        catalogue.languages.filter {
            it.code !in settings.languages
        }.sortedWith(compareBy(Collator.getInstance()) { it.displayName() })
    }
    val shown = sorted.filter { language ->
        query.isBlank() ||
            language.displayName().contains(query.trim(), ignoreCase = true) ||
            language.nativeName().contains(query.trim(), ignoreCase = true)
    }

    Column(modifier) {
        SearchField(
            query,
            onChange = { query = it },
            hint = stringResource(R.string.languages_search),
            autoFocus = false,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp)
        )
        LazyColumn(contentPadding = PaddingValues(vertical = 12.dp)) {
            items(shown, key = { it.code }) { language ->
                val installed = packs.installed.orEmpty()
                val bytes = catalogue.downloadBytes(catalogue.missingPacks(listOf(language.code), installed), installed)
                ListRow(
                    language.displayName(),
                    body = language.nativeName().takeIf { it != language.displayName() },
                    value = if (bytes > 0) size(context, bytes) else stringResource(R.string.languages_included)
                ) { onPick(language) }
            }
        }
    }
}

/** Lets the user tick languages before anything is downloaded. */
@Composable
fun LanguageChecklist(app: LoquaraApp, chosen: Set<String>, modifier: Modifier = Modifier, onToggle: (String) -> Unit) {
    var query by rememberSaveable { mutableStateOf("") }
    // Sorted once, so that rows do not jump away under the finger.
    val sorted = remember {
        app.packs.catalogue.languages.sortedWith(
            compareBy<Language> { it.code !in chosen }.thenBy(Collator.getInstance()) { it.displayName() }
        )
    }
    val shown = sorted.filter {
        query.isBlank() ||
            it.displayName().contains(query.trim(), ignoreCase = true) ||
            it.nativeName().contains(query.trim(), ignoreCase = true)
    }
    Column(modifier) {
        SearchField(
            query,
            onChange = { query = it },
            hint = stringResource(R.string.languages_search),
            autoFocus = false,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp)
        )
        LazyColumn(contentPadding = PaddingValues(vertical = 12.dp)) {
            if (query.isBlank()) item { SectionTitle(stringResource(R.string.languages_yours)) }
            items(shown, key = { it.code }) { language ->
                ChoiceRow(
                    language.displayName(),
                    language.nativeName().takeIf { it != language.displayName() },
                    selected = language.code in chosen,
                    multiple = true,
                    onSelect = { onToggle(language.code) }
                )
            }
        }
    }
}
