package io.loquara.mobile.ui.components

import androidx.annotation.DrawableRes
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import io.loquara.mobile.R
import io.loquara.mobile.ui.theme.Theme

/**
 * A screen below the notes: a large title and its content on the plain background.
 *
 * @param over what lies above the end of the page, such as a message
 */
@Composable
fun Page(
    title: String,
    onBack: () -> Unit,
    over: @Composable BoxScope.() -> Unit = {},
    content: LazyListScope.() -> Unit
) {
    Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing), Alignment.BottomCenter) {
        Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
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
        over()
    }
}

@Composable
fun BackBar(onBack: () -> Unit, action: @Composable () -> Unit = {}) {
    Row(
        // The arrow stands exactly above the text.
        Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(start = Theme.margin - 12.dp, end = Theme.margin),
        Arrangement.SpaceBetween,
        Alignment.CenterVertically
    ) {
        IconAction(Glyphs.Back, R.string.common_back, onClick = onBack)
        action()
    }
}

/** The pictures in light that stand for the places of the settings. */
enum class Place(@DrawableRes val dark: Int, @DrawableRes val light: Int) {
    Languages(R.drawable.place_languages_dark, R.drawable.place_languages_light),
    Vocabulary(R.drawable.place_vocabulary_dark, R.drawable.place_vocabulary_light),
    Microphone(R.drawable.place_microphone_dark, R.drawable.place_microphone_light),
    Keyboard(R.drawable.place_keyboard_dark, R.drawable.place_keyboard_light),
    Copy(R.drawable.place_copy_dark, R.drawable.place_copy_light),
    Theme(R.drawable.place_theme_dark, R.drawable.place_theme_light),
    AppLanguage(R.drawable.place_app_dark, R.drawable.place_app_light),
    Notes(R.drawable.place_notes_dark, R.drawable.place_notes_light),
    Privacy(R.drawable.place_privacy_dark, R.drawable.place_privacy_light),
    About(R.drawable.place_about_dark, R.drawable.place_about_light)
}

/** What a row leads to, shown at its end. */
enum class Leads { Nowhere, ToPage, ToMenu }

/** One line of a page: what it is on the left, how it is set on the right. */
@Composable
fun PageRow(
    title: String,
    modifier: Modifier = Modifier,
    detail: String? = null,
    enabled: Boolean = true,
    onClick: (() -> Unit)? = null,
    place: Place? = null,
    leads: Leads = Leads.Nowhere,
    value: (@Composable () -> Unit)? = null
) {
    Row(
        modifier
            .fillMaxWidth()
            .then(if (onClick == null) Modifier else Modifier.pressable(enabled, onClick = onClick))
            .alpha(if (enabled) 1f else DISABLED)
            .heightIn(min = if (detail == null) 56.dp else 72.dp)
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (place != null) PlacePicture(place)
        Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
            TitleAndValue(title, value)
            if (detail != null) Caption(detail)
        }
        if (leads != Leads.Nowhere) {
            Icon(
                if (leads == Leads.ToPage) Glyphs.Page else Glyphs.Menu,
                null,
                // Its line ends where the text of the page does.
                Modifier.padding(start = 6.dp).offset(x = 4.dp).size(18.dp),
                tint = Theme.look.secondaryText
            )
        }
    }
}

/** 28 across, in a picture of 40, as its light reaches further. It says nothing that the title does not. */
@Composable
private fun PlacePicture(place: Place) {
    Box(Modifier.padding(end = 16.dp).size(28.dp), Alignment.Center) {
        Image(painterResource(if (Theme.look.isDark) place.dark else place.light), null, Modifier.requiredSize(40.dp))
    }
}

/**
 * Side by side where the value fits whole, otherwise the value goes below the title. Nothing is cut short beside a
 * title. What is narrow, such as a switch or a number, stays beside a title of any length.
 */
@Composable
private fun TitleAndValue(title: String, value: (@Composable () -> Unit)?) {
    Layout({
        Text(title, style = Theme.body)
        if (value != null) Box { value() }
    }) { measurables, constraints ->
        val width = constraints.maxWidth
        val loose = Constraints(maxWidth = width)
        val gap = 12.dp.roundToPx()
        val wanted = measurables.getOrNull(1)?.maxIntrinsicWidth(Constraints.Infinity) ?: 0
        val titleWidth = measurables[0].maxIntrinsicWidth(Constraints.Infinity)
        val isBeside = wanted <= width * NARROW_VALUE ||
            wanted <= width * WIDEST_VALUE && titleWidth + gap + wanted <= width
        val set = measurables.getOrNull(1)?.measure(loose)
        val name = measurables[0].measure(
            if (isBeside && set != null) Constraints(maxWidth = width - set.width - gap) else loose
        )
        val height = if (isBeside) maxOf(name.height, set?.height ?: 0) else name.height + (set?.height ?: 0)
        layout(width, height) {
            name.placeRelative(0, if (isBeside) (height - name.height) / 2 else 0)
            set?.placeRelative(
                if (isBeside) width - set.width else 0,
                if (isBeside) (height - set.height) / 2 else name.height
            )
        }
    }
}

/** How a [PageRow] is set. */
@Composable
fun Value(text: String) = Text(
    text,
    style = Theme.caption,
    color = Theme.look.secondaryText,
    maxLines = 1,
    overflow = TextOverflow.Ellipsis
)

@Composable
fun Caption(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier, style = Theme.caption, color = Theme.look.secondaryText)

/** Stands above a group of rows. */
@Composable
fun GroupTitle(text: String) = Caption(text, Modifier.padding(top = 24.dp, bottom = 4.dp).semantics { heading() })

/** A switch in the colours of the text. */
@Composable
fun SwitchRow(title: String, detail: String? = null, isOn: Boolean, place: Place? = null, onChange: (Boolean) -> Unit) {
    val look = Theme.look
    val knob by animateDpAsState(if (isOn) 24.dp else 4.dp, label = "switch")
    PageRow(title, Modifier.toggleable(isOn, role = Role.Switch, onValueChange = onChange), detail, place = place) {
        Box(
            Modifier.size(50.dp, 30.dp).background(if (isOn) look.text else look.text.copy(alpha = 0.25f), CircleShape),
            Alignment.CenterStart
        ) {
            Box(
                Modifier
                    .offset { IntOffset(knob.roundToPx(), 0) }
                    .size(22.dp)
                    .background(look.background, CircleShape)
            )
        }
    }
}

/**
 * Opens a menu to choose one of a few values.
 *
 * @param explanation stands in the menu, where the choice is made
 */
@Composable
fun <T> ChoiceRow(
    title: String,
    choices: List<T>,
    name: @Composable (T) -> String,
    chosen: T,
    place: Place? = null,
    explanation: String? = null,
    onChoose: (T) -> Unit
) {
    var isOpen by remember { mutableStateOf(false) }
    PageRow(title, onClick = { isOpen = true }, place = place, leads = Leads.ToMenu) {
        Box {
            Value(name(chosen))
            ChoiceMenu(isOpen, { isOpen = false }, choices, name, chosen, explanation, onChoose)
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
    explanation: String? = null,
    onChoose: (T) -> Unit
) = DropdownMenu(isOpen, onClose) {
    choices.forEach { choice ->
        DropdownMenuItem(
            text = { Text(name(choice), style = Theme.body) },
            trailingIcon = { if (choice == chosen) Icon(Glyphs.Done, null, Modifier.size(20.dp)) },
            onClick = {
                onClose()
                onChoose(choice)
            },
            modifier = Modifier.semantics { selected = choice == chosen }
        )
    }
    if (explanation != null) {
        Caption(
            explanation,
            Modifier.widthIn(max = 260.dp).padding(horizontal = 12.dp, vertical = 8.dp)
        )
    }
}

/** Of the width of a row. */
private const val NARROW_VALUE = 0.25f
private const val WIDEST_VALUE = 0.55f
