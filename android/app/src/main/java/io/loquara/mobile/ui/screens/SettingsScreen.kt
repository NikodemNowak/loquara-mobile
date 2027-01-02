package io.loquara.mobile.ui.screens

import android.app.LocaleManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.CreateDocument
import androidx.annotation.RequiresApi
import androidx.compose.foundation.layout.Column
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
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.BuildConfig
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.offerLanguageName
import io.loquara.mobile.notes.Note
import io.loquara.mobile.notes.toMarkdown
import io.loquara.mobile.settings.MicrophoneChoice
import io.loquara.mobile.settings.ThemeChoice
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.NoteActions
import io.loquara.mobile.ui.Screen
import io.loquara.mobile.ui.components.Caption
import io.loquara.mobile.ui.components.ChoiceRow
import io.loquara.mobile.ui.components.Leads
import io.loquara.mobile.ui.components.Page
import io.loquara.mobile.ui.components.PageRow
import io.loquara.mobile.ui.components.Place
import io.loquara.mobile.ui.components.SwitchRow
import io.loquara.mobile.ui.components.TextAction
import io.loquara.mobile.ui.components.Value
import io.loquara.mobile.ui.theme.Theme
import java.io.IOException
import java.time.LocalDate
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val REPOSITORY = "https://github.com/NikodemNowak/loquara-mobile"
private const val DOCUMENTS = "$REPOSITORY/blob/main"
private const val PRIVACY = "https://loquara.app/privacy/"

@Composable
fun SettingsScreen(app: LoquaraApp, navigator: Navigator) {
    Page(stringResource(R.string.settings_title), navigator::back) {
        item { DictationSettings(app, navigator) }
        item { AppSettings(app) }
        item { Places(app, navigator) }
    }
}

/** What dictation needs. */
@Composable
private fun DictationSettings(app: LoquaraApp, navigator: Navigator) {
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val locale = LocalConfiguration.current.locales[0]
    val names = settings.languages.mapNotNull(app.packs.catalogue::language).mapIndexed { index, language ->
        // One list, so only its start is a capital where the language writes names small.
        if (index == 0) language.displayName(locale) else offerLanguageName(language, locale)
    }
    PageRow(
        stringResource(R.string.languages_title),
        place = Place.Languages,
        leads = Leads.ToPage,
        onClick = { navigator.open(Screen.Languages) }
    ) { Value(names.joinToString()) }
    PageRow(
        stringResource(R.string.vocabulary_title),
        place = Place.Vocabulary,
        leads = Leads.ToPage,
        onClick = { navigator.open(Screen.Vocabulary) }
    ) { Value(settings.vocabulary.size.toString()) }
    ChoiceRow(
        stringResource(R.string.microphone_title),
        MicrophoneChoice.entries,
        { stringResource(it.title) },
        settings.microphone,
        place = Place.Microphone,
        explanation = stringResource(R.string.microphone_body)
    ) { choice -> app.settings.update { it.copy(microphone = choice) } }
    val isOn = rememberKeyboardIsOn()
    PageRow(
        stringResource(R.string.settings_keyboard),
        place = Place.Keyboard,
        leads = Leads.ToPage,
        onClick = { navigator.open(Screen.Keyboard) }
    ) { Value(stringResource(if (isOn) R.string.anywhere_on else R.string.anywhere_off)) }
}

/** What the app does and how it looks. */
@Composable
private fun AppSettings(app: LoquaraApp) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    Column(Modifier.padding(top = GROUP_GAP)) {
        SwitchRow(
            stringResource(R.string.settings_copy),
            stringResource(R.string.settings_copy_body),
            settings.copyNotes,
            Place.Copy
        ) { isOn -> app.settings.update { it.copy(copyNotes = isOn) } }
        ChoiceRow(
            stringResource(R.string.theme_android_title),
            ThemeChoice.entries,
            { stringResource(it.title) },
            settings.theme,
            place = Place.Theme
        ) { choice -> app.settings.update { it.copy(theme = choice) } }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            PageRow(
                stringResource(R.string.settings_app_language),
                place = Place.AppLanguage,
                leads = Leads.ToPage,
                onClick = {
                    context.startActivity(
                        Intent(Settings.ACTION_APP_LOCALE_SETTINGS, "package:${context.packageName}".toUri())
                    )
                }
            ) { Value(appLanguage(context)) }
        }
    }
}

@Composable
private fun Places(app: LoquaraApp, navigator: Navigator) {
    Column(Modifier.padding(top = GROUP_GAP)) {
        PageRow(
            stringResource(R.string.notes_title),
            detail = stringResource(R.string.settings_notes_body),
            place = Place.Notes,
            leads = Leads.ToPage,
            onClick = { navigator.open(Screen.Notes) }
        )
        PageRow(
            stringResource(R.string.settings_privacy),
            place = Place.Privacy,
            leads = Leads.ToPage,
            onClick = { navigator.open(Screen.Privacy) }
        )
        PageRow(
            stringResource(R.string.settings_about),
            place = Place.About,
            leads = Leads.ToPage,
            onClick = { navigator.open(Screen.About) }
        ) { Value(BuildConfig.VERSION_NAME) }
    }
}

/** What can be done with all notes at once. */
@Composable
fun NotesSettingsScreen(app: LoquaraApp, navigator: Navigator, actions: NoteActions) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val notes by app.notes.notes.collectAsStateWithLifecycle()
    val hasNotes = !notes.isNullOrEmpty()
    var isConfirming by rememberSaveable { mutableStateOf(false) }
    val export = rememberLauncherForActivityResult(CreateDocument("text/markdown")) { uri ->
        if (uri != null) {
            scope.launch {
                if (!save(context, uri, notes.orEmpty())) {
                    Toast.makeText(context, R.string.settings_export_failed, Toast.LENGTH_LONG).show()
                }
            }
        }
    }

    Page(stringResource(R.string.notes_title), navigator::back) {
        item {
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
    }

    if (isConfirming) ConfirmDeletion(onClose = { isConfirming = false }, onDelete = actions::deleteAll)
}

@Composable
fun PrivacyScreen(navigator: Navigator) {
    val context = LocalContext.current
    Page(stringResource(R.string.settings_privacy), navigator::back) {
        item {
            Text(stringResource(R.string.settings_privacy_body), Modifier.padding(bottom = 12.dp), style = Theme.body)
            PageRow(
                stringResource(R.string.settings_privacy_policy),
                leads = Leads.ToPage,
                onClick = { browse(context, PRIVACY) }
            )
        }
    }
}

@Composable
fun AboutScreen(app: LoquaraApp, navigator: Navigator) {
    val context = LocalContext.current
    Page(stringResource(R.string.settings_about), navigator::back) {
        item {
            Caption(stringResource(R.string.settings_version, BuildConfig.VERSION_NAME))
            PageRow(
                stringResource(R.string.settings_introduction),
                Modifier.padding(top = 12.dp),
                onClick = {
                    navigator.home()
                    app.introduction.restart()
                }
            )
            PageRow(
                stringResource(R.string.settings_source),
                leads = Leads.ToPage,
                onClick = { browse(context, REPOSITORY) }
            )
            PageRow(
                stringResource(R.string.settings_licenses),
                leads = Leads.ToPage,
                onClick = { browse(context, "$DOCUMENTS/THIRD_PARTY.md") }
            )
        }
    }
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

/** Whether the file was written. The chosen place may be full, gone, or not allowed any more. */
private suspend fun save(context: Context, uri: Uri, notes: List<Note>) = withContext(Dispatchers.IO) {
    try {
        context.contentResolver.openOutputStream(uri)?.use { it.write(notes.toMarkdown().toByteArray()) } != null
    } catch (e: IOException) {
        Log.w("Loquara", "The notes are not exported", e)
        false
    } catch (e: SecurityException) {
        Log.w("Loquara", "The notes are not exported", e)
        false
    }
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

private val GROUP_GAP = 22.dp
