package io.loquara.mobile.ui.components

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.ui.activeLanguageNames

/** Shows which language is listened for and changes it with two taps. */
@Composable
fun LanguageSwitch(app: LoquaraApp, modifier: Modifier = Modifier, onManage: () -> Unit) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    var open by remember { mutableStateOf(false) }
    val catalogue = app.packs.catalogue
    val label = settings.activeLanguageNames(catalogue).ifEmpty { stringResource(R.string.languages_add) }

    Box(modifier) {
        Text(
            label,
            Modifier
                .clickable(role = Role.DropdownList, onClickLabel = stringResource(R.string.languages_dictate_in)) {
                    if (settings.languages.size > 1) open = true else onManage()
                }
                .heightIn(min = 56.dp)
                .wrapContentHeight(Alignment.CenterVertically)
                .padding(end = 12.dp),
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
        )
        DropdownMenu(open, onDismissRequest = { open = false }) {
            (listOf(null) + settings.languages).forEach { code ->
                val name = code?.let { catalogue.language(it)?.displayName() }
                DropdownMenuItem(
                    text = { Text(name ?: stringResource(R.string.languages_auto)) },
                    trailingIcon = { if (settings.language == code) Icon(Icons.Rounded.Check, null) },
                    onClick = {
                        app.settings.update { it.copy(language = code) }
                        open = false
                    }
                )
            }
            HorizontalDivider()
            DropdownMenuItem(
                text = { Text(stringResource(R.string.languages_title)) },
                onClick = {
                    open = false
                    onManage()
                }
            )
        }
    }
}
