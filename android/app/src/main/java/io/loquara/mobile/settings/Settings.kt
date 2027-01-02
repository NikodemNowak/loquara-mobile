package io.loquara.mobile.settings

import androidx.annotation.StringRes
import io.loquara.mobile.R
import org.json.JSONArray
import org.json.JSONObject

/** Which microphone to record with. */
enum class MicrophoneChoice(@StringRes val title: Int) {
    /** The phone, or a headset with a cable. */
    Automatic(R.string.microphone_automatic),
    Phone(R.string.microphone_phone),

    /** Also one without a cable. */
    Headset(R.string.microphone_headset)
}

/** Which look the app and the keyboard use. */
enum class ThemeChoice(@StringRes val title: Int) {
    System(R.string.theme_android_system),
    Light(R.string.theme_android_light),
    Dark(R.string.theme_android_dark)
}

/**
 * @property languages codes of the languages the user dictates in, in the order they were added
 * @property language the one to dictate in now, or null to detect it among [languages]
 * @property vocabulary names and terms to prefer when recognizing
 * @property style only for text the keyboard inserts
 */
data class Settings(
    val languages: List<String> = emptyList(),
    val language: String? = null,
    val vocabulary: List<String> = emptyList(),
    val copyNotes: Boolean = true,
    val onboarded: Boolean = false,
    val microphone: MicrophoneChoice = MicrophoneChoice.Automatic,
    val style: TextStyle = TextStyle.Plain,
    val theme: ThemeChoice = ThemeChoice.System,
    val autoStartKeyboard: Boolean = false
) {
    val detectsLanguage get() = language == null && languages.size > 1

    /** Languages to pass to the recognizer. */
    val activeLanguages get() = language?.let(::listOf) ?: languages

    fun withLanguage(code: String) = if (code in languages) this else copy(languages = languages + code)

    fun withoutLanguage(code: String) = copy(languages = languages - code, language = language.takeIf { it != code })

    /** With [code] at its old place among [before]'s languages, and chosen again if it was. */
    fun withRestored(code: String, before: Settings): Settings {
        val all = before.languages.filter { it == code || it in languages }
        return copy(
            languages = all + (languages - all.toSet()),
            language = if (before.language == code) code else language
        )
    }

    /** Cycles through detection and every language, for one-tap switching. */
    fun withNextLanguage(): Settings {
        if (languages.size < 2) return this
        val choices = listOf(null) + languages
        return copy(language = choices[(choices.indexOf(language) + 1) % choices.size])
    }

    fun withTerm(raw: String): Settings {
        val term = raw.trim().replace(Regex("\\s+"), " ")
        if (term.isEmpty() || vocabulary.any { it.equals(term, ignoreCase = true) }) return this
        return copy(vocabulary = vocabulary + term)
    }

    fun withoutTerm(term: String) = copy(vocabulary = vocabulary - term)

    fun toJson(): String = JSONObject()
        .put("languages", JSONArray(languages))
        .put("language", language ?: JSONObject.NULL)
        .put("vocabulary", JSONArray(vocabulary))
        .put("copyNotes", copyNotes)
        .put("onboarded", onboarded)
        .put("microphone", microphone.name)
        .put("style", style.name)
        .put("theme", theme.name)
        .put("autoStartKeyboard", autoStartKeyboard)
        .toString()

    companion object {
        fun fromJson(json: String): Settings {
            val root = JSONObject(json)
            val languages = root.optJSONArray("languages").strings()
            return Settings(
                languages = languages,
                language = root.optString("language").takeIf { it in languages },
                vocabulary = root.optJSONArray("vocabulary").strings(),
                copyNotes = root.optBoolean("copyNotes", true),
                onboarded = root.optBoolean("onboarded", false),
                microphone = root.choice("microphone", MicrophoneChoice.Automatic),
                style = root.choice("style", TextStyle.Plain),
                theme = root.choice("theme", ThemeChoice.System),
                autoStartKeyboard = root.optBoolean("autoStartKeyboard", false)
            )
        }

        /** Missing in an older file. */
        private inline fun <reified T : Enum<T>> JSONObject.choice(key: String, default: T): T =
            enumValues<T>().find { it.name == optString(key) } ?: default

        private fun JSONArray?.strings() = this?.let { array -> List(array.length()) { array.getString(it) } }.orEmpty()
    }
}
