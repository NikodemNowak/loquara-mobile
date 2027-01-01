package io.loquara.mobile.introduction

import android.content.SharedPreferences
import androidx.core.content.edit
import io.loquara.mobile.settings.SettingsStore
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

enum class Step { Welcome, Languages, Microphone, Keyboard, Tile, Trial }

/**
 * Where the user is in the introduction. Kept on the disk, because Android may close the app while
 * the user is in the settings of the phone.
 *
 * @param isNeeded false for steps that have nothing to ask on this phone
 */
class Introduction(
    private val settings: SettingsStore,
    private val preferences: SharedPreferences,
    private val isNeeded: (Step) -> Boolean
) {
    private val current = MutableStateFlow(
        preferences.getString(KEY, null)?.let { name -> Step.entries.find { it.name == name } }
    )

    /** Null before the first step is over, and when the introduction is. See [step]. */
    val kept: StateFlow<Step?> = current.asStateFlow()

    /** Null when the introduction is over. */
    val step: Step? get() = step(kept.value, settings.settings.value.onboarded)

    fun next() {
        val from = step ?: return
        val next = Step.entries.firstOrNull { it > from && isNeeded(it) }
        if (next == null) finish() else keep(next)
    }

    fun back() {
        val from = step ?: return
        Step.entries.lastOrNull { it < from && isNeeded(it) }?.let(::keep)
    }

    fun chooseLanguages() = keep(Step.Languages)

    /** For those who want to see it once more. */
    fun restart() = keep(Step.Welcome)

    fun finish() {
        settings.update { it.copy(onboarded = true) }
        keep(null)
    }

    private fun keep(step: Step?) {
        preferences.edit { putString(KEY, step?.name) }
        current.value = step
    }

    companion object {
        private const val KEY = "step"

        fun step(kept: Step?, isOnboarded: Boolean): Step? = kept ?: Step.Welcome.takeIf { !isOnboarded }
    }
}
