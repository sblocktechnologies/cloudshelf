package com.sblock.cloudshelf.feature.reader

import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.FilterChip
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.ui.theme.AppThemePicker
import com.sblock.cloudshelf.ui.theme.AppThemeSetting

/*
 * The pieces of the "Reading controls" sheet that the text reader and the page reader share, so both
 * sheets have one shape: a header with Home and Done, then titled groups. Colours come from the app
 * theme, like everything else.
 */

/** The Theme group at the head of each reader's Display panel. It sets the theme of the whole app. */
@Composable
internal fun AppThemeGroup(onPicked: (AppThemeSetting) -> Unit = {}) {
    ReaderControlGroup("Theme") {
        AppThemePicker(Modifier.fillMaxWidth(), onPicked)
        Text(
            "Changes the whole app.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** The sheet's first row: leave the reader, what this sheet is and for which title, and close the sheet. */
@Composable
internal fun ReaderSheetHeader(
    title: String,
    subtitle: String,
    leadingLabel: String,
    onLeading: () -> Unit,
    onDone: () -> Unit,
    /** What a screen reader calls Done, when "Done" alone is not enough. */
    doneDescription: String? = null,
    /** Lets a keyboard or controller land on Done when the sheet opens. */
    doneFocus: FocusRequester? = null,
) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        TextButton(onClick = onLeading) { Text(leadingLabel) }
        Column(Modifier.weight(1f).padding(horizontal = 8.dp)) {
            Text(title, style = MaterialTheme.typography.titleLarge, modifier = Modifier.semantics { heading() })
            if (subtitle.isNotBlank()) {
                Text(
                    subtitle, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        var done: Modifier = Modifier
        if (doneFocus != null) done = done.focusRequester(doneFocus).focusable()
        if (doneDescription != null) done = done.semantics { contentDescription = doneDescription }
        TextButton(onClick = onDone, modifier = done) { Text("Done") }
    }
}

/** A titled card that holds one group of controls. */
@Composable
internal fun ReaderControlGroup(title: String, content: @Composable ColumnScope.() -> Unit) {
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.large,
        color = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = .45f),
    ) {
        Column(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(title, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
            content()
        }
    }
}

/**
 * The choice a PDF with real text has that nothing else does: its pages as printed, or its text reflowed.
 * Both readers show this same group, so switching reads as one setting rather than a different app.
 */
@Composable
internal fun ReadingLayoutGroup(reflowed: Boolean, onOriginal: () -> Unit, onReflowed: () -> Unit) {
    ReaderControlGroup("Reading layout") {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(selected = !reflowed, onClick = { if (reflowed) onOriginal() }, label = { Text("Original pages") }, modifier = Modifier.weight(1f))
            FilterChip(selected = reflowed, onClick = { if (!reflowed) onReflowed() }, label = { Text("Reflowed text") }, modifier = Modifier.weight(1f))
        }
        Text(
            if (reflowed) "The PDF's text in your font and size. Charts and pictures stay as images."
            else "The PDF as printed. Reflowed text lets you choose the font and size.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** A labelled value with minus and plus buttons. */
@Composable
internal fun SettingStepper(
    label: String,
    value: String,
    decreaseEnabled: Boolean,
    increaseEnabled: Boolean,
    onDecrease: () -> Unit,
    onIncrease: () -> Unit,
    modifier: Modifier = Modifier,
    decreaseDescription: String = "Decrease ${label.lowercase()}",
    increaseDescription: String = "Increase ${label.lowercase()}",
) {
    Row(modifier.fillMaxWidth().heightIn(min = 52.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
        IconButton(onClick = onDecrease, enabled = decreaseEnabled, modifier = Modifier.size(48.dp).semantics { contentDescription = decreaseDescription }) {
            Text("−", style = MaterialTheme.typography.titleLarge)
        }
        Text(value, Modifier.widthIn(min = 64.dp), textAlign = TextAlign.Center, style = MaterialTheme.typography.labelLarge)
        IconButton(onClick = onIncrease, enabled = increaseEnabled, modifier = Modifier.size(48.dp).semantics { contentDescription = increaseDescription }) {
            Text("+", style = MaterialTheme.typography.titleLarge)
        }
    }
}
