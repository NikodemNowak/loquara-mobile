package io.loquara.mobile.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import io.loquara.mobile.R
import io.loquara.mobile.ui.theme.Theme

/** @param onCancel set for a search that opens and closes. It takes the keyboard at once. */
@Composable
fun SearchField(
    hint: String,
    query: String,
    onChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    onCancel: (() -> Unit)? = null
) {
    val focus = remember { FocusRequester() }
    if (onCancel != null) LaunchedEffect(Unit) { focus.requestFocus() }
    val look = Theme.look
    Row(modifier.fillMaxWidth(), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
        Row(
            Modifier
                .weight(1f)
                // On a light page the card is white, and a white pill would hardly show.
                .background(if (look.isDark) look.card else look.cardButton, CircleShape)
                .heightIn(min = 50.dp)
                .padding(horizontal = 16.dp),
            Arrangement.spacedBy(12.dp),
            Alignment.CenterVertically
        ) {
            Icon(Glyphs.Search, null, Modifier.size(20.dp), tint = look.secondaryText)
            PlainField(
                hint,
                query,
                onChange,
                Modifier.weight(1f).focusRequester(focus),
                Theme.label,
                KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search)
            )
        }
        if (onCancel != null) TextAction(stringResource(R.string.common_cancel), onClick = onCancel)
    }
}

/** A line to type into, without a box around it. */
@Composable
fun PlainField(
    hint: String,
    text: String,
    onChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    style: TextStyle = Theme.body,
    options: KeyboardOptions = KeyboardOptions.Default,
    actions: KeyboardActions = KeyboardActions.Default,
    singleLine: Boolean = true
) = BasicTextField(
    text,
    onChange,
    modifier.semantics { contentDescription = hint },
    singleLine = singleLine,
    textStyle = style.copy(color = Theme.look.text),
    cursorBrush = SolidColor(Theme.look.text),
    keyboardOptions = options,
    keyboardActions = actions,
    decorationBox = { field ->
        Box(contentAlignment = Alignment.CenterStart) {
            if (text.isEmpty()) Text(hint, style = style, color = Theme.look.secondaryText)
            field()
        }
    }
)

/** With a thin line along the bottom. */
@Composable
fun Modifier.underlined(): Modifier {
    val color = Theme.look.line
    return drawBehind {
        drawLine(color, Offset(0f, size.height), Offset(size.width, size.height), 1.dp.toPx())
    }
}
