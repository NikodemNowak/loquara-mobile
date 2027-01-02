package io.loquara.mobile.ui.screens

import android.app.LocaleManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.CreateDocument
import androidx.annotation.RequiresApi
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.BuildConfig
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.notes.toMarkdown
import io.loquara.mobile.settings.MicrophoneChoice
import io.loquara.mobile.settings.ThemeChoice
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.NoteActions
import io.loquara.mobile.ui.Screen
import io.loquara.mobile.ui.components.Caption
import io.loquara.mobile.ui.components.ChoiceRow
import io.loquara.mobile.ui.components.GroupTitle
import io.loquara.mobile.ui.components.Page
import io.loquara.mobile.ui.components.PageRow
import io.loquara.mobile.ui.components.SwitchRow
import io.loquara.mobile.ui.components.TextAction
import io.loquara.mobile.ui.components.Value
import io.loquara.mobile.ui.theme.Theme
import java.time.LocalDate
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val REPOSITORY = "https://github.com/NikodemNowak/loquara-mobile"
private const val DOCUMENTS = "$REPOSITORY/blob/main"
private const val PRIVACY = "https://loquara.app/privacy/"

@Composable
fun SettingsScreen(app: LoquaraApp, navigator: Navigator, actions: NoteActions) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val notes by app.notes.notes.collectAsStateWithLifecycle()
    val hasNotes = !notes.isNullOrEmpty()
    var isConfirming by rememberSaveable { mutableStateOf(false) }
    val export = rememberLauncherForActivityResult(CreateDocument("text/markdown")) { uri ->
        if (uri != null) scope.launch { save(context, uri, notes.orEmpty().toMarkdown()) }
    }

    Page(stringResource(R.string.settings_title), navigator::back) {
        item { DictationSettings(app, navigator) }
        item {
            val settings by app.settings.settings.collectAsStateWithLifecycle()
            GroupTitle(stringResource(R.string.settings_other_apps))
            PageRow(stringResource(R.string.anywhere_title), onClick = { navigator.open(Screen.Anywhere) })
            SwitchRow(
                stringResource(R.string.settings_android_auto_start),
                isOn = settings.autoStartKeyboard
            ) { isOn -> app.settings.update { it.copy(autoStartKeyboard = isOn) } }
        }
        item {
            GroupTitle(stringResource(R.string.notes_title))
            PageRow(
                stringResource(R.string.settings_export),
                enabled = hasNotes,
                onClick = { export.launch("Loquara ${LocalDate.now()}.md") }
            )
            PageRow(
                stringResource(R.string.settings_delete_all),
                enabled = hasNotes,
                onClick = { isConfirming = true }
            )
        }
        item {
            GroupTitle(stringResource(R.string.settings_privacy))
            Text(stringResource(R.string.settings_privacy_body), Modifier.padding(vertical = 8.dp), style = Theme.body)
            PageRow(
                stringResource(R.string.settings_privacy_policy),
                onClick = { browse(context, PRIVACY) }
            )
        }
        item { About(app, onIntroduction = app.introduction::restart) }
    }

    if (isConfirming) ConfirmDeletion(onClose = { isConfirming = false }, onDelete = actions::deleteAll)
}

@Composable
private fun DictationSettings(app: LoquaraApp, navigator: Navigator) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    SwitchRow(
        stringResource(R.string.settings_copy),
        stringResource(R.string.settings_copy_body),
        settings.copyNotes
    ) { isOn -> app.settings.update { it.copy(copyNotes = isOn) } }
    val names = settings.languages.mapNotNull { app.packs.catalogue.language(it)?.displayName() }
    PageRow(stringResource(R.string.languages_title), onClick = { navigator.open(Screen.Languages) }) {
        Value(names.joinToString())
    }
    PageRow(stringResource(R.string.vocabulary_title), onClick = { navigator.open(Screen.Vocabulary) }) {
        Value(settings.vocabulary.size.toString())
    }
    ChoiceRow(
        stringResource(R.string.microphone_title),
        MicrophoneChoice.entries,
        { stringResource(it.title) },
        settings.microphone,
        detail = stringResource(R.string.microphone_body)
    ) { choice -> app.settings.update { it.copy(microphone = choice) } }
}

@Composable
private fun About(app: LoquaraApp, onIntroduction: () -> Unit) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    ChoiceRow(
        stringResource(R.string.theme_android_title),
        choices = ThemeChoice.entries,
        name = { stringResource(it.title) },
        chosen = settings.theme,
        modifier = Modifier.padding(top = 32.dp)
    ) { choice -> app.settings.update { it.copy(theme = choice) } }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        PageRow(
            stringResource(R.string.settings_app_language),
            onClick = {
                context.startActivity(
                    Intent(Settings.ACTION_APP_LOCALE_SETTINGS, "package:${context.packageName}".toUri())
                )
            }
        ) { Value(appLanguage(context)) }
    }
    PageRow(stringResource(R.string.settings_source), onClick = { browse(context, REPOSITORY) })
    PageRow(
        stringResource(R.string.settings_licenses),
        onClick = { browse(context, "$DOCUMENTS/THIRD_PARTY.md") }
    )
    PageRow(stringResource(R.string.settings_introduction), onClick = onIntroduction)
    Caption(stringResource(R.string.settings_version, BuildConfig.VERSION_NAME), Modifier.padding(top = 20.dp))
}

@Composable
private fun ConfirmDeletion(onClose: () -> Unit, onDelete: () -> Unit) = AlertDialog(
    onDismissRequest = onClose,
    text = { Text(stringResource(R.string.settings_delete_all_confirm), style = Theme.body, color = Theme.look.text) },
    confirmButton = {
        TextAction(stringResource(R.string.common_delete), Modifier.padding(start = 24.dp)) {
            onClose()
            onDelete()
        }
    },
    dismissButton = { TextAction(stringResource(R.string.common_cancel), onClick = onClose) }
)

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

/** What it calls itself. */
@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private fun appLanguage(context: Context): String {
    val chosen = context.getSystemService(LocaleManager::class.java).applicationLocales
    val locale = if (chosen.isEmpty) context.resources.configuration.locales[0] else chosen[0]
    return locale.getDisplayLanguage(locale).replaceFirstChar { it.titlecase(locale) }
}
