package io.loquara.mobile.ime

import android.content.ComponentName
import android.content.Context
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.edit

/** Another keyboard that is switched on in the system. */
data class OtherKeyboard(val id: String, val isSystem: Boolean, val isForTyping: Boolean)

/** A way to leave this keyboard. */
sealed interface KeyboardStep {
    data class To(val id: String) : KeyboardStep

    /** Whatever Android thinks came before. */
    data object Previous : KeyboardStep

    data object Picker : KeyboardStep
}

/**
 * What to try, in this order, until one works: a tap on the keyboard symbol returns to the keyboard the user came
 * from.
 *
 * @param remembered the last keyboard in use that was not this one
 * @param enabled the others that can be switched to
 */
fun keyboardSteps(remembered: String?, enabled: List<OtherKeyboard>): List<KeyboardStep> {
    val known = enabled.firstOrNull { it.id == remembered }
    // With nothing to go by, a keyboard to type with, never one that only listens.
    val fallback = enabled.firstOrNull { it.isSystem && it.isForTyping }.takeIf { known == null }
    return listOfNotNull(
        known?.let { KeyboardStep.To(it.id) },
        KeyboardStep.Previous,
        fallback?.let { KeyboardStep.To(it.id) },
        KeyboardStep.Picker
    )
}

/**
 * Remembers the keyboard the user was on before this one. It watches as long as the process lives, also while the
 * keyboard's service is gone.
 */
class KeyboardMemory(private val context: Context) {
    private val preferences = context.getSharedPreferences("keyboard", Context.MODE_PRIVATE)

    val previous: String? get() = preferences.getString(PREVIOUS, null)

    private val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
        override fun onChange(selfChange: Boolean) = look()
    }

    fun watch() {
        context.contentResolver.registerContentObserver(
            Settings.Secure.getUriFor(Settings.Secure.DEFAULT_INPUT_METHOD),
            false,
            observer
        )
        look()
    }

    fun look() {
        note(Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD))
    }

    /** @param current the keyboard in use now */
    fun note(current: String?) {
        if (current.isNullOrEmpty() || isOurs(current) || current == previous) return
        preferences.edit { putString(PREVIOUS, current) }
    }

    private fun isOurs(id: String) = ComponentName.unflattenFromString(id)?.packageName == context.packageName

    private companion object {
        const val PREVIOUS = "previous"
    }
}
