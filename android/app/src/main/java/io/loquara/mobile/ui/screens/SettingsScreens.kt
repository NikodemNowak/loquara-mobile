package io.loquara.mobile.ui.screens

import android.app.LocaleManager
import android.app.StatusBarManager
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.CreateDocument
import androidx.annotation.RequiresApi
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.BuildConfig
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationTileService
import io.loquara.mobile.notes.toMarkdown
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.Screen
import io.loquara.mobile.ui.activeLanguageNames
import io.loquara.mobile.ui.components.IconAction
import io.loquara.mobile.ui.components.ListRow
import io.loquara.mobile.ui.components.SectionTitle
import io.loquara.mobile.ui.components.SwitchRow
import io.loquara.mobile.ui.components.TopBar
import java.time.LocalDate
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val REPOSITORY = "https://github.com/NikodemNowak/loquara-mobile"

@Composable
fun SettingsScreen(app: LoquaraApp, navigator: Navigator) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val notes by app.notes.notes.collectAsStateWithLifecycle()
    var confirmDelete by rememberSaveable { mutableStateOf(false) }
    val export = rememberLauncherForActivityResult(CreateDocument("text/markdown")) { uri ->
        if (uri != null) scope.launch { save(context, uri, notes.orEmpty().toMarkdown()) }
    }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding()) {
        TopBar(stringResource(R.string.settings_title), navigator::back)
        ListRow(stringResource(R.string.languages_title), body = settings.activeLanguageNames(app.packs.catalogue)) {
            navigator.open(Screen.Languages)
        }
        ListRow(stringResource(R.string.vocabulary_title), body = settings.vocabulary.joinToString().ifEmpty { null }) {
            navigator.open(Screen.Vocabulary)
        }
        ListRow(stringResource(R.string.anywhere_title)) { navigator.open(Screen.Anywhere) }
        SwitchRow(
            stringResource(R.string.settings_copy),
            stringResource(R.string.settings_copy_body),
            settings.copyNotes
        ) { on -> app.settings.update { it.copy(copyNotes = on) } }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ListRow(stringResource(R.string.settings_app_language), body = appLanguage(context)) {
                context.startActivity(
                    Intent(Settings.ACTION_APP_LOCALE_SETTINGS, "package:${context.packageName}".toUri())
                )
            }
        }

        SectionTitle(stringResource(R.string.notes_title))
        ListRow(stringResource(R.string.settings_export), enabled = !notes.isNullOrEmpty()) {
            export.launch("Loquara ${LocalDate.now()}.md")
        }
        ListRow(stringResource(R.string.settings_delete_all), enabled = !notes.isNullOrEmpty()) { confirmDelete = true }

        SectionTitle(stringResource(R.string.settings_privacy))
        Text(
            stringResource(R.string.settings_privacy_body),
            Modifier.padding(horizontal = 24.dp, vertical = 8.dp),
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        ListRow(
            stringResource(R.string.settings_privacy_policy)
        ) { browse(context, "$REPOSITORY/blob/main/PRIVACY.md") }
        ListRow(stringResource(R.string.settings_source)) { browse(context, REPOSITORY) }
        ListRow(stringResource(R.string.settings_licenses)) { browse(context, "$REPOSITORY/blob/main/THIRD_PARTY.md") }
        Text(
            stringResource(R.string.settings_version, BuildConfig.VERSION_NAME),
            Modifier.padding(24.dp),
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }

    if (confirmDelete) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            text = { Text(stringResource(R.string.settings_delete_all_confirm)) },
            confirmButton = {
                TextButton(onClick = {
                    app.dictation.pending.clear()
                    app.notes.deleteAll()
                    confirmDelete = false
                }) { Text(stringResource(R.string.common_delete), color = MaterialTheme.colorScheme.error) }
            },
            dismissButton = {
                TextButton(onClick = { confirmDelete = false }) { Text(stringResource(R.string.common_cancel)) }
            }
        )
    }
}

private suspend fun save(context: Context, uri: Uri, text: String) = withContext(Dispatchers.IO) {
    context.contentResolver.openOutputStream(uri)?.use { it.write(text.toByteArray()) }
}

private fun browse(context: Context, address: String) {
    try {
        context.startActivity(Intent(Intent.ACTION_VIEW, address.toUri()))
    } catch (_: ActivityNotFoundException) {
        // The phone has no browser.
    }
}

@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private fun appLanguage(context: Context): String? =
    context.getSystemService(LocaleManager::class.java).applicationLocales.get(0)?.let { locale ->
        locale.getDisplayName(locale).replaceFirstChar { it.titlecase(locale) }
    }

@Composable
fun VocabularyScreen(app: LoquaraApp, navigator: Navigator) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    var draft by rememberSaveable { mutableStateOf("") }
    val add = {
        app.settings.update { it.withTerm(draft) }
        draft = ""
    }

    LazyColumn(Modifier.fillMaxSize().imePadding(), contentPadding = PaddingValues(bottom = 32.dp)) {
        item { TopBar(stringResource(R.string.vocabulary_title), navigator::back) }
        item {
            Column(Modifier.padding(horizontal = 24.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                Text(stringResource(R.string.vocabulary_body), color = MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedTextField(
                    draft,
                    onValueChange = { draft = it },
                    Modifier.fillMaxWidth(),
                    placeholder = { Text(stringResource(R.string.vocabulary_add)) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Sentences,
                        imeAction = ImeAction.Done
                    ),
                    keyboardActions = KeyboardActions(onDone = { add() })
                )
            }
        }
        items(settings.vocabulary.asReversed(), key = { it }) { term ->
            ListRow(term, modifier = Modifier.animateItem(), trailing = {
                IconAction(Icons.Rounded.Close, stringResource(R.string.vocabulary_remove, term)) {
                    app.settings.update { it.withoutTerm(term) }
                }
            })
        }
    }
}

@Composable
fun AnywhereScreen(navigator: Navigator) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).navigationBarsPadding()) {
        TopBar(stringResource(R.string.anywhere_title), navigator::back)
        AnywhereSetup()
    }
}

/** How to dictate outside the app: the keyboard and the Quick Settings tile. */
@Composable
fun AnywhereSetup() {
    val context = LocalContext.current
    var enabled by remember { mutableStateOf(isKeyboardEnabled(context)) }
    LifecycleResumeEffect(Unit) {
        enabled = isKeyboardEnabled(context)
        onPauseOrDispose {}
    }

    Way(
        stringResource(R.string.anywhere_keyboard),
        stringResource(R.string.anywhere_android_keyboard_body),
        stringResource(
            if (enabled) R.string.anywhere_android_keyboard_switch else R.string.anywhere_android_keyboard_enable
        ),
        state = stringResource(if (enabled) R.string.anywhere_on else R.string.anywhere_off)
    ) {
        if (enabled) {
            context.getSystemService(InputMethodManager::class.java).showInputMethodPicker()
        } else {
            context.startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
        }
    }
    val canAddTile = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
    Way(
        stringResource(R.string.anywhere_android_tile),
        stringResource(R.string.anywhere_android_tile_body),
        if (canAddTile) stringResource(R.string.anywhere_android_tile_add) else null
    ) { if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) addTile(context) }
}

@Composable
private fun Way(title: String, body: String, action: String?, state: String? = null, onAction: () -> Unit) {
    Column(Modifier.padding(horizontal = 24.dp, vertical = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
            if (state != null) Text(state, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Text(body, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (action != null) Button(onClick = onAction) { Text(action) }
    }
}

private fun isKeyboardEnabled(context: Context) =
    context.getSystemService(InputMethodManager::class.java).enabledInputMethodList
        .any { it.packageName == context.packageName }

@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private fun addTile(context: Context) = context.getSystemService(StatusBarManager::class.java).requestAddTileService(
    ComponentName(context, DictationTileService::class.java),
    context.getString(R.string.tile_label),
    Icon.createWithResource(context, R.drawable.ic_mic),
    context.mainExecutor
) {}
