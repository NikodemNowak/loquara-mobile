package io.loquara.mobile.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.speech.Catalogue
import io.loquara.mobile.speech.Download
import io.loquara.mobile.speech.Language
import io.loquara.mobile.ui.theme.Theme
import java.text.Collator
import java.text.Normalizer

/** Switches the language to dictate in. Hidden while there is nothing to choose from. */
@Composable
fun LanguageMenu(app: LoquaraApp, modifier: Modifier = Modifier) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    if (settings.languages.size < 2) return
    var isOpen by remember { mutableStateOf(false) }
    val catalogue = app.packs.catalogue
    val current = settings.language?.let { catalogue.language(it)?.displayName() }
        ?: stringResource(R.string.languages_auto_short)
    val label = stringResource(R.string.languages_dictate_in)
    Box(
        modifier
            .pressable(role = Role.DropdownList) { isOpen = true }
            .semantics {
                contentDescription = label
                stateDescription = current
            }
            .widthIn(min = 48.dp)
            .heightIn(min = 48.dp),
        Alignment.CenterStart
    ) {
        Text(current, style = Theme.label, maxLines = 1, overflow = TextOverflow.Ellipsis)
        ChoiceMenu(
            isOpen,
            { isOpen = false },
            listOf(null) + settings.languages,
            { code ->
                code?.let { catalogue.language(it)?.displayName() } ?: stringResource(R.string.languages_auto)
            },
            settings.language,
            explanation = null
        ) { code -> app.settings.update { it.copy(language = code) } }
    }
}

/** A language in a list. What it calls itself helps those who cannot read the app's language. */
@Composable
fun LanguageRow(
    language: Language,
    modifier: Modifier = Modifier,
    status: String? = null,
    value: @Composable () -> Unit = {}
) {
    Row(
        modifier.heightIn(min = 64.dp),
        Arrangement.spacedBy(16.dp),
        Alignment.CenterVertically
    ) {
        Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
            Text(language.displayName(), style = Theme.note)
            val below = status ?: language.nativeName().takeIf { it != language.displayName() }
            below?.let { Caption(it) }
        }
        value()
    }
}

/** The download of a language, if there is one. */
@Composable
fun DownloadStatus(download: Download?, onRetry: () -> Unit, modifier: Modifier = Modifier) {
    val look = Theme.look
    when (download) {
        null -> Unit

        Download.Waiting -> Caption(stringResource(R.string.languages_waiting), modifier)

        is Download.Running -> Column(modifier, Arrangement.spacedBy(8.dp)) {
            Caption(stringResource(R.string.languages_downloading, "${(download.fraction * 100).toInt()}"))
            Box(Modifier.fillMaxWidth().height(1.5.dp).background(look.line)) {
                Box(Modifier.fillMaxWidth(download.fraction).height(1.5.dp).background(look.text))
            }
        }

        is Download.Failed -> Column(modifier.padding(vertical = 8.dp), Arrangement.spacedBy(12.dp)) {
            Text(stringResource(download.failure.message), style = Theme.caption)
            CapsuleButton(stringResource(R.string.common_try_again), isMain = false, onClick = onRetry)
        }
    }
}

/** How much the user would download to dictate in [codes]. */
fun Catalogue.downloadBytesFor(codes: List<String>, installed: Set<String>): Long =
    downloadBytes(missingPacks(codes, installed), installed)

/** Those in [first] stay on top, and the rest follow by name. */
fun Catalogue.sorted(first: Collection<String> = emptyList()): List<Language> = languages.sortedWith(
    compareBy<Language> { it.code !in first }.thenBy(Collator.getInstance()) { it.displayName() }
)

fun Language.matches(query: String): Boolean {
    val wanted = fold(query.trim())
    return listOf(displayName(), nativeName(), tag).any { fold(it).contains(wanted) }
}

/** Without accents and case, so that "francais" finds "Français" and "wloski" finds "Włoski". */
private fun fold(text: String) =
    Normalizer.normalize(text.lowercase(), Normalizer.Form.NFD).replace(MARKS, "").replace('ł', 'l')

private val MARKS = Regex("\\p{Mn}+")
