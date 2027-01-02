package io.loquara.mobile.ime

import android.content.ComponentName
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.res.Configuration
import android.database.ContentObserver
import android.inputmethodservice.InputMethodService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.InputType
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodInfo
import android.view.inputmethod.InputMethodManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.ComposeView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.setViewTreeLifecycleOwner
import androidx.savedstate.SavedStateRegistryController
import androidx.savedstate.SavedStateRegistryOwner
import androidx.savedstate.setViewTreeSavedStateRegistryOwner
import io.loquara.mobile.MainActivity
import io.loquara.mobile.app
import io.loquara.mobile.dictation.DictationService
import io.loquara.mobile.dictation.OfferSurface
import io.loquara.mobile.dictation.Phase
import io.loquara.mobile.ui.theme.LoquaraTheme
import kotlinx.coroutines.launch

/** Voice keyboard: dictated text goes straight into the field the user is in. */
class LoquaraImeService :
    InputMethodService(),
    LifecycleOwner,
    SavedStateRegistryOwner {
    private val registry = LifecycleRegistry(this)
    private val savedState = SavedStateRegistryController.create(this)

    /** The field the user is in, as long as they stay there. */
    private var field = Any()
    private var fieldLook: List<Any?> = emptyList()
    private var isPassword by mutableStateOf(false)
    private var shouldAutoStart = false
    private var lastDefaultIme: String? = null
    private var lastOrientation = 0

    /** The last text put into a field: the field, what was dictated, and what went in. */
    private var lastInsert: Triple<Any, String, String>? = null

    /** Grows when the text around the cursor may have changed. */
    private var edits by mutableStateOf(0)
    private val defaultImeObserver = object : ContentObserver(Handler(Looper.getMainLooper())) {
        override fun onChange(selfChange: Boolean) = onDefaultImeChanged(readDefaultIme())
    }

    override val lifecycle: Lifecycle get() = registry
    override val savedStateRegistry get() = savedState.savedStateRegistry

    override fun onCreate() {
        super.onCreate()
        savedState.performRestore(null)
        registry.currentState = Lifecycle.State.CREATED
        lastOrientation = resources.configuration.orientation
        lastDefaultIme = readDefaultIme()
        // In case the process began after the switch.
        app.keyboards.look()
        shouldAutoStart = true
        contentResolver.registerContentObserver(
            Settings.Secure.getUriFor(Settings.Secure.DEFAULT_INPUT_METHOD),
            false,
            defaultImeObserver
        )
        lifecycleScope.launch { app.dictation.state.collect { insertPending() } }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (newConfig.orientation != lastOrientation) {
            lastOrientation = newConfig.orientation
            shouldAutoStart = false
        }
    }

    override fun onCreateInputView(): View {
        // Compose looks for its owners at the root of the window.
        window.window!!.decorView.let {
            it.setViewTreeLifecycleOwner(this)
            it.setViewTreeSavedStateRegistryOwner(this)
        }
        return ComposeView(this).apply {
            setContent {
                val settings by app.settings.settings.collectAsStateWithLifecycle()
                LoquaraTheme(settings.theme, isKeyboard = true) {
                    Keyboard(
                        app,
                        isPassword,
                        KeyboardActions(
                            onDictate = ::dictate,
                            onRestore = ::restore,
                            onPaste = ::paste,
                            onKey = ::sendDownUpKeyEvents,
                            onEnter = ::enter,
                            onSwitchKeyboard = ::switchKeyboard,
                            onChooseKeyboard = ::chooseKeyboard,
                            canReplace = ::canReplace,
                            onReplace = ::replace
                        )
                    )
                }
            }
        }
    }

    override fun onStartInput(attribute: EditorInfo?, restarting: Boolean) {
        super.onStartInput(attribute, restarting)
        isPassword = isPasswordField(attribute)
        // A page in a browser is one field for Android, which only starts again with another look.
        val look = attribute?.run { listOf(packageName, fieldId, inputType, hintText?.toString()) }.orEmpty()
        edits++
        if (restarting && look == fieldLook) return
        field = Any()
        fieldLook = look
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        registry.currentState = Lifecycle.State.RESUMED
        val orientation = resources.configuration.orientation
        val rotated = orientation != lastOrientation
        lastOrientation = orientation
        if (shouldAutoStart) {
            shouldAutoStart = false
            if (!restarting && !rotated) tryAutoStart()
        }
        // The text may have been dictated while the keyboard was hidden.
        insertPending()
    }

    private fun tryAutoStart() {
        if (isPassword) return
        if (!app.settings.settings.value.autoStartKeyboard) return
        if (app.dictation.state.value.phase != Phase.Idle) return
        if (!DictationService.canStart(this)) return
        DictationService.start(this, field, OfferSurface.Keyboard)
    }

    internal fun onDefaultImeChanged(id: String?) {
        if (!isMe(lastDefaultIme) && isMe(id)) shouldAutoStart = true
        if (!isMe(id)) shouldAutoStart = false
        lastDefaultIme = id
        app.keyboards.note(id)
    }

    private fun readDefaultIme(): String? =
        Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)

    private fun isMe(id: String?): Boolean {
        val component = ComponentName(this, javaClass)
        return id == component.flattenToShortString() || id == component.flattenToString()
    }

    override fun onUpdateSelection(
        oldSelStart: Int,
        oldSelEnd: Int,
        newSelStart: Int,
        newSelEnd: Int,
        candidatesStart: Int,
        candidatesEnd: Int
    ) {
        super.onUpdateSelection(oldSelStart, oldSelEnd, newSelStart, newSelEnd, candidatesStart, candidatesEnd)
        edits++
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        super.onFinishInputView(finishingInput)
        registry.currentState = Lifecycle.State.CREATED
    }

    override fun onDestroy() {
        contentResolver.unregisterContentObserver(defaultImeObserver)
        registry.currentState = Lifecycle.State.DESTROYED
        super.onDestroy()
    }

    private fun insertPending() {
        if (!isInputViewShown || isPassword) return
        app.dictation.pending.deliver(field, System.currentTimeMillis(), ::insert)
    }

    private fun insert(text: String): Boolean {
        val input = currentInputConnection ?: return false
        val previous = input.getTextBeforeCursor(1, 0)?.lastOrNull()
        val inserted = app.settings.settings.value.style.insertion(text, previous)
        if (!input.commitText(inserted, 1)) return false
        lastInsert = Triple(field, text, inserted)
        return true
    }

    /** Only in the same field, without a selection, and with all of it still right before the cursor. */
    internal fun canReplace(original: String): Boolean {
        // Read so that the keyboard looks again after every change.
        edits
        val (where, text, inserted) = lastInsert ?: return false
        val input = currentInputConnection ?: return false
        return where === field && text == original && input.getSelectedText(0).isNullOrEmpty() &&
            input.getTextBeforeCursor(inserted.length, 0)?.toString() == inserted
    }

    internal fun replace(original: String, text: String) {
        if (!canReplace(original)) return
        val input = currentInputConnection ?: return
        val length = lastInsert?.third?.length ?: return
        input.beginBatchEdit()
        input.deleteSurroundingText(length, 0)
        insert(text)
        input.endBatchEdit()
    }

    internal fun dictate() {
        when {
            app.dictation.state.value.phase == Phase.Recording -> {
                // The user looks at this field now.
                if (!isPassword) app.dictation.pending.expect(field)
                DictationService.finish(this)
            }

            // Passwords are not for saying aloud, and the note would keep them.
            isPassword -> Unit

            DictationService.canStart(this) -> DictationService.start(this, field, OfferSurface.Keyboard)

            else -> startActivity(MainActivity.dictate(this).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    private fun restore() = DictationService.restore(this, field.takeUnless { isPassword })

    internal fun paste(text: String) {
        // Otherwise text that waits for its field would come once more.
        if (insert(text)) app.dictation.pending.clear()
    }

    private fun enter() {
        // Performs the field's own action, such as "Send", when it has one.
        if (!sendDefaultEditorAction(true)) sendDownUpKeyEvents(KeyEvent.KEYCODE_ENTER)
    }

    /** Back to the keyboard the user came from, the same one with every tap. */
    private fun switchKeyboard() {
        val manager = getSystemService(InputMethodManager::class.java)
        val others = manager.enabledInputMethodList.filter { it.packageName != packageName }.map { it.asOther() }
        for (step in keyboardSteps(app.keyboards.previous, others)) {
            when (step) {
                is KeyboardStep.To -> return switchTo(step.id)
                KeyboardStep.Previous -> if (switchToPrevious()) return
                KeyboardStep.Picker -> manager.showInputMethodPicker()
            }
        }
    }

    private fun InputMethodInfo.asOther() = OtherKeyboard(
        id,
        isSystem = serviceInfo.applicationInfo.flags and ApplicationInfo.FLAG_SYSTEM != 0,
        isForTyping = (0 until subtypeCount).any { getSubtypeAt(it).mode == "keyboard" }
    )

    @Suppress("DEPRECATION")
    private fun switchTo(id: String) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) return switchInputMethod(id)
        getSystemService(InputMethodManager::class.java).setInputMethod(window.window!!.attributes.token, id)
    }

    @Suppress("DEPRECATION")
    private fun switchToPrevious(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) return switchToPreviousInputMethod()
        val manager = getSystemService(InputMethodManager::class.java)
        return manager.switchToLastInputMethod(window.window!!.attributes.token)
    }

    private fun chooseKeyboard() = getSystemService(InputMethodManager::class.java).showInputMethodPicker()

    private fun isPasswordField(field: EditorInfo?): Boolean {
        val type = field?.inputType ?: return false
        val variation = type and InputType.TYPE_MASK_VARIATION
        return when (type and InputType.TYPE_MASK_CLASS) {
            InputType.TYPE_CLASS_TEXT ->
                variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD

            InputType.TYPE_CLASS_NUMBER -> variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD

            else -> false
        }
    }
}
