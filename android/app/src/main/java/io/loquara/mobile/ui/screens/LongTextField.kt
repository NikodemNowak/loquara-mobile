package io.loquara.mobile.ui.screens

import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.res.ResourcesCompat
import androidx.core.widget.doAfterTextChanged
import io.loquara.mobile.R
import io.loquara.mobile.ui.theme.Theme

/**
 * For the text of hours. Compose lays out all of a text again after every letter, Android's own field only
 * the paragraph that changed.
 */
@Composable
fun LongTextField(
    text: String,
    label: String,
    isEditing: Boolean,
    onChange: (String) -> Unit,
    onFocus: (Boolean) -> Unit,
    modifier: Modifier = Modifier
) {
    val color = Theme.look.text.toArgb()
    val currentOnChange by rememberUpdatedState(onChange)
    val currentOnFocus by rememberUpdatedState(onFocus)
    AndroidView(
        factory = { context ->
            EditText(context).apply {
                background = null
                setPadding(0, 0, 0, 0)
                gravity = Gravity.TOP
                contentDescription = label
                inputType = InputType.TYPE_CLASS_TEXT or
                    InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                typeface = ResourcesCompat.getFont(context, R.font.onest_book)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, Theme.editor.fontSize.value)
                isVerticalScrollBarEnabled = true
                setText(text)
                doAfterTextChanged { currentOnChange(it.toString()) }
                setOnFocusChangeListener { _, isFocused -> currentOnFocus(isFocused) }
            }
        },
        modifier = modifier,
        update = { field ->
            if (!isEditing && field.hasFocus()) {
                field.clearFocus()
                val keyboard = field.context.getSystemService(InputMethodManager::class.java)
                keyboard.hideSoftInputFromWindow(field.windowToken, 0)
            }
            field.setTextColor(color)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                field.lineHeight = (Theme.editor.lineHeight.value * field.textSize).toInt()
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                field.textCursorDrawable = GradientDrawable().apply {
                    setColor(color)
                    setSize((2 * field.resources.displayMetrics.density).toInt(), 0)
                }
            }
        }
    )
}
