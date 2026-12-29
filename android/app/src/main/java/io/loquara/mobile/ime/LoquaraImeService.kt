package io.loquara.mobile.ime

import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.content.Intent
import android.inputmethodservice.InputMethodService
import android.os.Build
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import io.loquara.mobile.MainActivity
import io.loquara.mobile.core.DictationHelpers
import io.loquara.mobile.core.DictationStore
import io.loquara.mobile.service.DictationService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch

/**
 * Lightweight voice-input keyboard styled to match desktop Loquara's dark pill aesthetic:
 * - Sleek `#101010` pill container with subtle border and rounded corners
 * - GPU-only reactive audio level bar driven by live RMS amplitude
 * - Record / Stop toggle in `#ECECEC` (idle) / `#E6979B` on `#382529` (recording)
 * - Auto-commits each completed utterance EXACTLY ONCE via peek + markConsumed
 * - One-tap "Klawiatura" switcher returns straight to the user's previous IME
 * - One-tap "Wklej ostatnie" button re-inserts the latest transcript
 */
class LoquaraImeService : InputMethodService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var stateJob: Job? = null

    private object Colors {
        const val CHROME = 0xFF0F0F0F.toInt()
        const val PILL_BG = 0xF0101010.toInt()
        const val PILL_BORDER = 0x2BFFFFFF
        const val SURFACE_RAISED = 0xFF242424.toInt()
        const val SURFACE_BORDER = 0x17FFFFFF
        const val TEXT = 0xFFF4F4F4.toInt()
        const val MUTED = 0xFFACACAC.toInt()
        const val FAINT = 0xFF8F8F8F.toInt()
        const val ACCENT = 0xFFECECEC.toInt()
        const val ON_ACCENT = 0xFF141414.toInt()
        const val RECORDING = 0xFFE6979B.toInt()
        const val RECORDING_SOFT = 0xFF382529.toInt()
        const val SUCCESS = 0xFFA8CCB0.toInt()
        const val WARNING = 0xFFE0C49A.toInt()
        const val DANGER = 0xFFF29EA6.toInt()
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics,
        ).toInt()

    private fun roundedBg(
        fillColor: Int,
        radiusDp: Float,
        strokeColor: Int? = null,
        strokeWidthDp: Int = 1,
    ): GradientDrawable = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        cornerRadius = radiusDp * resources.displayMetrics.density
        setColor(fillColor)
        if (strokeColor != null) {
            setStroke(dp(strokeWidthDp), strokeColor)
        }
    }

    private fun commitWithSmartSpacing(ic: InputConnection?, rawText: String): Boolean {
        if (ic == null || rawText.isEmpty()) return false
        val before = runCatching { ic.getTextBeforeCursor(1, 0) }.getOrNull()
        val needsLeadingSpace = !before.isNullOrEmpty() && !before.last().isWhitespace()
        val toCommit = if (needsLeadingSpace) " $rawText" else rawText
        return ic.commitText(toCommit, 1)
    }

    override fun onCreate() {
        super.onCreate()
        DictationStore.init(this)
    }

    override fun onStartInputView(info: EditorInfo?, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        // Dictation finished while the keyboard was hidden: no state change will follow.
        commitPending()
    }

    private fun isPasswordField(): Boolean {
        val type = currentInputEditorInfo?.inputType ?: return false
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

    /** Marks the transcript consumed only after commitText succeeds, so it lands exactly once. */
    private fun commitPending() {
        val pending = DictationStore.peekPendingUtterance() ?: return
        if (!pending.isInsertable() || !isInputViewShown || isPasswordField()) return
        if (commitWithSmartSpacing(currentInputConnection, pending.text)) {
            DictationStore.markPendingUtteranceConsumed(pending.id)
        }
    }

    private fun onMicTapped() {
        val recording = DictationStore.state.value.isRecording
        if (!recording && !DictationService.canStart(this)) {
            startActivity(
                MainActivity.startDictationIntent(this).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            return
        }
        runCatching { DictationService.toggle(this) }
            .onFailure { DictationStore.setError(it.message ?: "Nie można uruchomić mikrofonu") }
    }

    private fun returnToKeyboard() {
        val switched = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && switchToPreviousInputMethod()
        if (!switched) {
            getSystemService(InputMethodManager::class.java)?.showInputMethodPicker()
        }
    }

    override fun onCreateInputView(): View {
        stateJob?.cancel()
        stateJob = null

        val outer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setBackgroundColor(Colors.CHROME)
            setPadding(dp(12), dp(12), dp(12), dp(16))
        }

        val pill = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = roundedBg(Colors.PILL_BG, 22f, Colors.PILL_BORDER)
            setPadding(dp(16), dp(14), dp(16), dp(14))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            )
        }

        val statusRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            )
        }

        val statusDot = View(this).apply {
            background = roundedBg(Colors.SUCCESS, 99f)
            layoutParams = LinearLayout.LayoutParams(dp(7), dp(7)).apply {
                marginEnd = dp(7)
            }
        }

        val statusText = TextView(this).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setTextColor(Colors.MUTED)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            text = "Loquara · TinyASR (offline)"
        }

        statusRow.addView(statusDot)
        statusRow.addView(statusText)

        // Reactive audio level track (GPU-only scaleX animation)
        val levelTrack = FrameLayout(this).apply {
            background = roundedBg(Colors.SURFACE_RAISED, 99f)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(4),
            ).apply {
                topMargin = dp(12)
                bottomMargin = dp(14)
            }
        }

        val levelFill = View(this).apply {
            background = roundedBg(Colors.RECORDING, 99f)
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.START,
            )
            pivotX = 0f
            scaleX = 0f
        }
        levelTrack.addView(levelFill)

        // Primary Record / Stop pill button
        val micBtn = TextView(this).apply {
            text = "●  Dyktuj"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            setTextColor(Colors.ON_ACCENT)
            gravity = Gravity.CENTER
            background = roundedBg(Colors.ACCENT, 99f)
            setPadding(dp(24), dp(14), dp(24), dp(14))
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                bottomMargin = dp(10)
            }
            isClickable = true
            isFocusable = true
            setOnClickListener {
                onMicTapped()
            }
        }

        // Secondary action row: Klawiatura & Wklej ostatnie
        val actionRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            )
        }

        val backBtn = TextView(this).apply {
            text = "Klawiatura"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setTextColor(Colors.TEXT)
            gravity = Gravity.CENTER
            background = roundedBg(Colors.SURFACE_RAISED, 99f, Colors.SURFACE_BORDER)
            minHeight = dp(48)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginEnd = dp(8)
            }
            isClickable = true
            isFocusable = true
            setOnClickListener { returnToKeyboard() }
        }

        val pasteLastBtn = TextView(this).apply {
            text = "Wklej ostatnie"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            setTextColor(Colors.TEXT)
            gravity = Gravity.CENTER
            background = roundedBg(Colors.SURFACE_RAISED, 99f, Colors.SURFACE_BORDER)
            minHeight = dp(48)
            setPadding(dp(12), dp(10), dp(12), dp(10))
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginEnd = dp(8)
            }
            isClickable = true
            isFocusable = true
            setOnClickListener {
                val last = DictationStore.state.value.lastText
                if (last.isNotEmpty()) commitWithSmartSpacing(currentInputConnection, last)
            }
        }

        val deleteBtn = TextView(this).apply {
            text = "⌫"
            contentDescription = "Usuń znak"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            setTextColor(Colors.TEXT)
            gravity = Gravity.CENTER
            background = roundedBg(Colors.SURFACE_RAISED, 99f, Colors.SURFACE_BORDER)
            layoutParams = LinearLayout.LayoutParams(dp(56), dp(48))
            isClickable = true
            isFocusable = true
            setOnClickListener { sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL) }
        }

        actionRow.addView(backBtn)
        actionRow.addView(pasteLastBtn)
        actionRow.addView(deleteBtn)

        pill.addView(statusRow)
        pill.addView(levelTrack)
        pill.addView(micBtn)
        pill.addView(actionRow)
        outer.addView(pill)

        stateJob = scope.launch {
            DictationStore.state.collectLatest { st ->
                when {
                    st.isRecording -> {
                        statusDot.background = roundedBg(Colors.RECORDING, 99f)
                        statusText.setTextColor(Colors.RECORDING)
                        statusText.text = "Słucham… ${(st.level * 100).toInt()}%"
                        micBtn.text = "■  Zatrzymaj"
                        micBtn.setTextColor(Colors.RECORDING)
                        micBtn.background = roundedBg(Colors.RECORDING_SOFT, 99f, Colors.RECORDING)
                    }
                    st.isTranscribing -> {
                        statusDot.background = roundedBg(Colors.WARNING, 99f)
                        statusText.setTextColor(Colors.WARNING)
                        statusText.text = "Dekodowanie TinyASR…"
                        micBtn.text = "Przetwarzam…"
                        micBtn.setTextColor(Colors.MUTED)
                        micBtn.background = roundedBg(Colors.SURFACE_RAISED, 99f, Colors.SURFACE_BORDER)
                    }
                    st.error != null -> {
                        statusDot.background = roundedBg(Colors.DANGER, 99f)
                        statusText.setTextColor(Colors.DANGER)
                        statusText.text = st.error
                        micBtn.text = "●  Dyktuj"
                        micBtn.setTextColor(Colors.ON_ACCENT)
                        micBtn.background = roundedBg(Colors.ACCENT, 99f)
                    }
                    !st.modelInstalled -> {
                        statusDot.background = roundedBg(Colors.WARNING, 99f)
                        statusText.setTextColor(Colors.MUTED)
                        statusText.text = "Pobierz model TinyASR w aplikacji"
                        micBtn.text = "Otwórz Loquara"
                        micBtn.setTextColor(Colors.TEXT)
                        micBtn.background = roundedBg(Colors.SURFACE_RAISED, 99f, Colors.SURFACE_BORDER)
                    }
                    else -> {
                        statusDot.background = roundedBg(Colors.SUCCESS, 99f)
                        statusText.setTextColor(Colors.MUTED)
                        val mult = DictationHelpers.formatRealtimeMultiplier(st.lastDurationMs, st.lastDecodeMs)
                        statusText.text = when {
                            st.lastDecodeMs > 0 && mult != null -> "Gotowy · ${st.lastDecodeMs} ms ($mult)"
                            st.lastDecodeMs > 0 -> "Gotowy · ${st.lastDecodeMs} ms"
                            else -> "Loquara · TinyASR (${st.language.uppercase()})"
                        }
                        micBtn.text = "●  Dyktuj"
                        micBtn.setTextColor(Colors.ON_ACCENT)
                        micBtn.background = roundedBg(Colors.ACCENT, 99f)
                    }
                }

                micBtn.isEnabled = !st.isTranscribing
                pasteLastBtn.alpha = if (st.lastText.isNotEmpty()) 1f else 0.45f
                pasteLastBtn.isEnabled = st.lastText.isNotEmpty()

                levelFill.pivotX = 0f
                levelFill.scaleX = if (st.isRecording) st.level.coerceIn(0.06f, 1f) else 0f

                commitPending()
            }
        }
        return outer
    }

    override fun onDestroy() {
        stateJob?.cancel()
        stateJob = null
        scope.cancel()
        super.onDestroy()
    }
}
