package io.loquara.mobile.ui.components

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.UnfoldMore
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import io.loquara.mobile.R
import io.loquara.mobile.ui.theme.Theme

/** A screen below the notes: a large title and its content on the plain background. */
@Composable
fun Page(title: String, onBack: () -> Unit, content: LazyListScope.() -> Unit) {
    Column(
        Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        BackBar(onBack)
        LazyColumn(
            Modifier.widthIn(max = Theme.readableWidth).fillMaxSize(),
            contentPadding = PaddingValues(start = Theme.margin, end = Theme.margin, bottom = 40.dp)
        ) {
            item {
                Text(
                    title,
                    Modifier.padding(top = 8.dp, bottom = 20.dp).semantics { heading() },
                    style = Theme.title
                )
            }
            content()
        }
    }
}

@Composable
fun BackBar(onBack: () -> Unit, action: @Composable () -> Unit = {}) {
    Row(
        // The arrow stands exactly above the text.
        Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(start = Theme.margin - 16.dp, end = Theme.margin),
        Arrangement.SpaceBetween,
        Alignment.CenterVertically
    ) {
        IconAction(Icons.AutoMirrored.Rounded.ArrowBack, R.string.common_back, onClick = onBack)
        action()
    }
}

/** One line of a page: what it is on the left, how it is set on the right. */
@Composable
fun PageRow(
    title: String,
    modifier: Modifier = Modifier,
    detail: String? = null,
    enabled: Boolean = true,
    onClick: (() -> Unit)? = null,
    value: @Composable () -> Unit = {}
) {
    Column(
        modifier
            .fillMaxWidth()
            .then(if (onClick == null) Modifier else Modifier.pressable(enabled, onClick = onClick))
            .alpha(if (enabled) 1f else DISABLED)
            .heightIn(min = 54.dp)
            .padding(vertical = 14.dp),
        Arrangement.spacedBy(4.dp, Alignment.CenterVertically)
    ) {
        if (LocalDensity.current.fontScale > LARGE_TEXT) {
            Text(title, style = Theme.body)
            value()
        } else {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(title, Modifier.weight(1f).padding(end = 16.dp), style = Theme.body)
                value()
            }
        }
        if (detail != null) Caption(detail, Modifier.padding(end = 60.dp))
    }
}

/** How a [PageRow] is set. */
@Composable
fun Value(text: String) = Text(
    text,
    Modifier.widthIn(max = 200.dp),
    style = Theme.label,
    color = Theme.look.secondaryText,
    maxLines = 1,
    overflow = TextOverflow.Ellipsis
)

@Composable
fun Caption(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier, style = Theme.caption, color = Theme.look.secondaryText)

/** Stands above a group of rows. */
@Composable
fun GroupTitle(text: String) = Caption(text, Modifier.padding(top = 32.dp, bottom = 4.dp).semantics { heading() })

/** A switch in the colours of the text. */
@Composable
fun SwitchRow(title: String, detail: String? = null, isOn: Boolean, onChange: (Boolean) -> Unit) {
    val look = Theme.look
    val place by animateDpAsState(if (isOn) 24.dp else 4.dp, label = "switch")
    PageRow(title, Modifier.toggleable(isOn, role = Role.Switch, onValueChange = onChange), detail) {
        Box(
            Modifier.size(50.dp, 30.dp).background(if (isOn) look.text else look.text.copy(alpha = 0.25f), CircleShape),
            Alignment.CenterStart
        ) {
            Box(
                Modifier
                    .offset { IntOffset(place.roundToPx(), 0) }
                    .size(22.dp)
                    .background(look.background, CircleShape)
            )
        }
    }
}

/** Opens a menu to choose one of a few values. */
@Composable
fun <T> ChoiceRow(
    title: String,
    choices: List<T>,
    name: @Composable (T) -> String,
    chosen: T,
    modifier: Modifier = Modifier,
    detail: String? = null,
    onChoose: (T) -> Unit
) {
    var isOpen by remember { mutableStateOf(false) }
    PageRow(title, modifier, detail = detail, onClick = { isOpen = true }) {
        Box {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Value(name(chosen))
                Icon(
                    Icons.Rounded.UnfoldMore,
                    null,
                    Modifier.padding(start = 4.dp).offset(x = 4.dp).size(18.dp),
                    tint = Theme.look.secondaryText
                )
            }
            ChoiceMenu(isOpen, { isOpen = false }, choices, name, chosen, onChoose)
        }
    }
}

@Composable
fun <T> ChoiceMenu(
    isOpen: Boolean,
    onClose: () -> Unit,
    choices: List<T>,
    name: @Composable (T) -> String,
    chosen: T,
    onChoose: (T) -> Unit
) = DropdownMenu(isOpen, onClose) {
    choices.forEach { choice ->
        DropdownMenuItem(
            text = { Text(name(choice), style = Theme.body) },
            trailingIcon = { if (choice == chosen) Icon(Icons.Rounded.Check, null) },
            onClick = {
                onClose()
                onChoose(choice)
            },
            modifier = Modifier.semantics { selected = choice == chosen }
        )
    }
}

private const val LARGE_TEXT = 1.5f
