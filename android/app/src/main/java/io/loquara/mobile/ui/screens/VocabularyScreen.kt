package io.loquara.mobile.ui.screens

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.components.Caption
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.Page
import io.loquara.mobile.ui.components.PageRow
import io.loquara.mobile.ui.components.PlainField
import io.loquara.mobile.ui.components.underlined

@Composable
fun VocabularyScreen(app: LoquaraApp, navigator: Navigator) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    var term by rememberSaveable { mutableStateOf("") }
    val hint = stringResource(R.string.vocabulary_add)
    val add = {
        app.settings.update { it.withTerm(term) }
        term = ""
    }

    Page(stringResource(R.string.vocabulary_title), navigator::back) {
        item { Caption(stringResource(R.string.vocabulary_body)) }
        item {
            Row(
                Modifier.padding(vertical = 12.dp).fillMaxWidth().underlined().heightIn(min = 52.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                PlainField(
                    hint,
                    term,
                    { term = it },
                    Modifier.weight(1f),
                    options = KeyboardOptions(
                        KeyboardCapitalization.Sentences,
                        autoCorrectEnabled = false,
                        imeAction = ImeAction.Done
                    ),
                    actions = KeyboardActions(onDone = { add() })
                )
                IconAction(Icons.Rounded.Add, hint, Modifier.offset(x = 14.dp), term.isNotBlank(), add)
            }
        }
        items(settings.vocabulary, key = { it }) { word ->
            PageRow(word, Modifier.animateItem()) {
                IconAction(
                    Icons.Rounded.Close,
                    stringResource(R.string.vocabulary_remove, word),
                    Modifier.offset(x = 14.dp)
                ) { app.settings.update { it.withoutTerm(word) } }
            }
        }
    }
}
