package io.loquara.mobile.ui.screens

import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.annotation.RequiresApi
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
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
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.loquara.mobile.LoquaraApp
import io.loquara.mobile.R
import io.loquara.mobile.dictation.DictationTileService
import io.loquara.mobile.ui.Navigator
import io.loquara.mobile.ui.components.CapsuleButton
import io.loquara.mobile.ui.components.Page
import io.loquara.mobile.ui.components.PageRow
import io.loquara.mobile.ui.components.PlainField
import io.loquara.mobile.ui.components.SwitchRow
import io.loquara.mobile.ui.components.Value
import io.loquara.mobile.ui.theme.Theme

/** The keyboard, and the other way to dictate without opening the app first. */
@Composable
fun KeyboardScreen(app: LoquaraApp, navigator: Navigator) {
    val context = LocalContext.current
    val settings by app.settings.settings.collectAsStateWithLifecycle()
    val isOn = rememberKeyboardIsOn()
    Page(stringResource(R.string.settings_keyboard), navigator::back) {
        item {
            PageRow(stringResource(R.string.anywhere_keyboard)) {
                Value(stringResource(if (isOn) R.string.anywhere_on else R.string.anywhere_off))
            }
            Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
                Explanation(stringResource(R.string.anywhere_android_keyboard_body))
                if (isOn) KeyboardTrial()
                CapsuleButton(
                    stringResource(
                        if (isOn) {
                            R.string.anywhere_android_keyboard_switch
                        } else {
                            R.string.anywhere_android_keyboard_enable
                        }
                    ),
                    isMain = false
                ) { if (isOn) switchKeyboard(context) else openKeyboardSettings(context) }
            }
        }
        item {
            Column(Modifier.padding(top = 24.dp)) {
                SwitchRow(
                    stringResource(R.string.settings_android_auto_start),
                    isOn = settings.autoStartKeyboard
                ) { on -> app.settings.update { it.copy(autoStartKeyboard = on) } }
            }
        }
        item {
            PageRow(stringResource(R.string.anywhere_android_tile), Modifier.padding(top = 24.dp))
            Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
                Explanation(stringResource(R.string.anywhere_android_tile_body))
                AddTileButton()
            }
        }
    }
}

@Composable
private fun Explanation(text: String) = Text(text, style = Theme.body, color = Theme.look.secondaryText)

/** Before Android 13 only the user can add a tile. */
@Composable
fun AddTileButton() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
    val context = LocalContext.current
    CapsuleButton(stringResource(R.string.anywhere_android_tile_add), isMain = false) { addTile(context) }
}

/** A field to try the keyboard in. */
@Composable
fun KeyboardTrial() {
    var trial by rememberSaveable { mutableStateOf("") }
    PlainField(
        stringResource(R.string.anywhere_keyboard_try_field),
        trial,
        { trial = it },
        Modifier
            .fillMaxWidth()
            .border(1.dp, Theme.look.line, RoundedCornerShape(24.dp))
            .padding(horizontal = 18.dp, vertical = 16.dp),
        singleLine = false
    )
}

/** Turned on in the settings of the phone, so it is looked at again whenever the user comes back. */
@Composable
fun rememberKeyboardIsOn(): Boolean {
    val context = LocalContext.current
    var isOn by remember { mutableStateOf(isKeyboardOn(context)) }
    LifecycleResumeEffect(Unit) {
        isOn = isKeyboardOn(context)
        onPauseOrDispose {}
    }
    return isOn
}

private fun isKeyboardOn(context: Context) =
    context.getSystemService(InputMethodManager::class.java).enabledInputMethodList
        .any { it.packageName == context.packageName }

fun openKeyboardSettings(context: Context) = context.startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))

fun switchKeyboard(context: Context) = context.getSystemService(InputMethodManager::class.java).showInputMethodPicker()

@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private fun addTile(context: Context) = context.getSystemService(StatusBarManager::class.java).requestAddTileService(
    ComponentName(context, DictationTileService::class.java),
    context.getString(R.string.tile_label),
    Icon.createWithResource(context, R.drawable.ic_mark),
    context.mainExecutor
) {}
