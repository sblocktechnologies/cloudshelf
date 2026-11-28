package com.sblock.cloudshelf.feature.comics.reader.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.sblock.cloudshelf.feature.comics.reader.text.TextBox
import com.sblock.cloudshelf.feature.comics.reader.text.TextLayerPage
import com.sblock.cloudshelf.feature.comics.reader.text.TextToken

// The card wears the app theme, like the bar and panels of the reader it floats over.
private val CardSurface @Composable get() = MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = .96f)
private val CardText @Composable get() = MaterialTheme.colorScheme.onSurface
private val CardMuted @Composable get() = MaterialTheme.colorScheme.onSurfaceVariant
private val CardAccent @Composable get() = MaterialTheme.colorScheme.primary
private val CardLexicon @Composable get() = MaterialTheme.colorScheme.tertiary
private val CardError @Composable get() = MaterialTheme.colorScheme.error
private val CardSelected @Composable get() = MaterialTheme.colorScheme.onSurface.copy(alpha = .14f)

/**
 * Lookup for one OCR text box, drawn as a card beside the bubble: the line with furigana over kanji,
 * the tapped word's gloss underneath, and chevrons that step through the page in reading order. Words
 * in the line are tappable; the first dictionary word starts selected. "All words" lists every gloss.
 */
@Composable
fun TextLookupCard(
    page: TextLayerPage,
    boxIndex: Int,
    onStep: (Int) -> Unit,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val box = page.boxes.getOrNull(boxIndex) ?: return
    val contentTokens = remember(box) { box.tokens.withIndex().filter { it.value.isContent }.map { it.index } }
    var selected by remember(box) { mutableIntStateOf(contentTokens.firstOrNull() ?: -1) }
    var showAll by remember(box) { mutableStateOf(false) }
    val position = page.readingOrder.indexOf(boxIndex)
    Surface(
        modifier.semantics { contentDescription = "Text lookup" },
        shape = RoundedCornerShape(16.dp),
        color = CardSurface,
        contentColor = CardText,
        tonalElevation = 0.dp,
        shadowElevation = 8.dp,
    ) {
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "${position + 1} of ${page.boxes.size}",
                    Modifier.weight(1f),
                    style = MaterialTheme.typography.labelLarge,
                    color = CardMuted,
                )
                IconButton(onClick = { onStep(-1) }, enabled = page.step(boxIndex, -1) != null) {
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, contentDescription = "Previous text box", tint = if (page.step(boxIndex, -1) != null) CardText else CardMuted.copy(alpha = .3f))
                }
                IconButton(onClick = { onStep(1) }, enabled = page.step(boxIndex, 1) != null) {
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = "Next text box", tint = if (page.step(boxIndex, 1) != null) CardText else CardMuted.copy(alpha = .3f))
                }
                IconButton(onClick = onDismiss) { Icon(Icons.Outlined.Close, contentDescription = "Close lookup") }
            }
            RubyText(box, selected = selected, onSelect = { index -> selected = index; showAll = false })
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant, modifier = Modifier.padding(end = 8.dp))
            when {
                contentTokens.isEmpty() -> Text("No dictionary words in this line.", style = MaterialTheme.typography.bodyMedium, color = CardMuted)
                showAll -> contentTokens.forEach { index -> GlossRow(box.tokens[index], expanded = true, highlight = index == selected) }
                else -> AnimatedContent(targetState = selected, label = "gloss") { index ->
                    box.tokens.getOrNull(index)?.let { GlossRow(it, expanded = true, highlight = false) }
                }
            }
            if (contentTokens.size > 1) {
                TextButton(onClick = { showAll = !showAll }, contentPadding = androidx.compose.foundation.layout.PaddingValues(horizontal = 4.dp)) {
                    Text(if (showAll) "One word" else "All ${contentTokens.size} words", color = CardAccent, style = MaterialTheme.typography.labelLarge)
                }
            }
        }
    }
}

/** The line laid out horizontally, wrapping by token, readings above kanji only. Tap a word to select it. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RubyText(box: TextBox, selected: Int, onSelect: (Int) -> Unit) {
    FlowRow(
        Modifier.fillMaxWidth().padding(end = 8.dp).semantics { contentDescription = box.text },
        horizontalArrangement = Arrangement.spacedBy(0.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        box.tokens.forEachIndexed { index, token ->
            val isSelected = index == selected
            Row(
                Modifier.clip(RoundedCornerShape(6.dp))
                    .background(if (isSelected) CardSelected else Color.Transparent)
                    .then(if (token.isContent) Modifier.clickable { onSelect(index) }.semantics { this.selected = isSelected } else Modifier)
                    .padding(horizontal = 2.dp, vertical = 2.dp),
                verticalAlignment = Alignment.Bottom,
            ) {
                token.ruby.forEach { segment ->
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(
                            segment.rt ?: "",
                            style = MaterialTheme.typography.labelSmall.copy(fontSize = 11.sp, lineHeight = 12.sp),
                            color = CardMuted,
                        )
                        Text(
                            segment.text,
                            style = MaterialTheme.typography.headlineSmall.copy(fontSize = 26.sp, lineHeight = 32.sp),
                            color = when {
                                token.unknown -> CardError
                                token.gloss?.lexicon == true -> CardLexicon
                                token.isContent -> CardText
                                else -> CardText.copy(alpha = .8f)
                            },
                            textDecoration = if (token.unknown) TextDecoration.Underline else null,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun GlossRow(token: TextToken, expanded: Boolean, highlight: Boolean) {
    val gloss = token.gloss
    Column(
        Modifier.fillMaxWidth().padding(end = 8.dp)
            .semantics { contentDescription = "${token.surface}, ${token.reading ?: ""}, ${gloss?.glosses?.firstOrNull() ?: "no entry"}" },
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(token.surface, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, color = if (highlight) CardAccent else CardText)
            token.reading?.takeIf { it != token.surface }?.let { reading ->
                Spacer(Modifier.width(8.dp))
                Text(reading, style = MaterialTheme.typography.bodyMedium, color = CardMuted)
            }
            gloss?.takeIf { it.headword != token.surface }?.let { entry ->
                Spacer(Modifier.width(8.dp))
                Text(entry.headword, style = MaterialTheme.typography.bodyMedium, color = CardMuted)
            }
        }
        when {
            gloss == null -> Text(
                if (token.unknown) "Not in the dictionary. Possibly an OCR misread or a cry." else "No dictionary entry.",
                style = MaterialTheme.typography.bodyMedium, color = CardMuted,
            )
            expanded -> gloss.glosses.take(MAX_SENSES).forEachIndexed { index, sense ->
                Text(
                    if (gloss.glosses.size > 1) "${index + 1}. $sense" else sense,
                    style = MaterialTheme.typography.bodyMedium,
                    color = if (gloss.lexicon) CardLexicon else CardText,
                )
            }
            else -> Text(gloss.glosses.firstOrNull().orEmpty(), style = MaterialTheme.typography.bodyMedium, color = if (gloss.lexicon) CardLexicon else CardText)
        }
        Spacer(Modifier.height(2.dp))
    }
}

private const val MAX_SENSES = 6
