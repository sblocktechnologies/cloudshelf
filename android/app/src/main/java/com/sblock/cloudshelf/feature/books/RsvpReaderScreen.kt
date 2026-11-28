package com.sblock.cloudshelf.feature.books

import android.view.KeyEvent as AndroidKeyEvent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.util.Locale

@Composable
internal fun RsvpReaderScreen(
    token: RsvpToken?,
    window: RsvpWindow?,
    settings: ReaderSettings,
    loading: Boolean,
    playing: Boolean,
    listening: Boolean,
    narrationSpeed: Float,
    message: String?,
    illustrated: Boolean,
    modifier: Modifier = Modifier,
    onTogglePlayback: () -> Unit,
    onMoveWords: (Int) -> Unit,
    onMoveSentence: (Boolean) -> Unit,
    onChangeSpeed: (Int) -> Unit,
    onChangeNarrationSpeed: (Float) -> Unit,
    onKeyCode: (Int) -> Boolean,
) {
    val focusRequester = remember { FocusRequester() }
    val textMeasurer = rememberTextMeasurer(cacheSize = 128)
    LaunchedEffect(Unit) { focusRequester.requestFocus() }
    val accent = settings.theme.accent
    val contextTokens = rsvpSentenceTokens(window, token)
    val context = buildAnnotatedString {
        contextTokens.forEachIndexed { index, value ->
            if (index > 0) append(" ")
            val style = if (!playing && value.index == token?.index) {
                SpanStyle(background = accent.copy(alpha = .32f))
            } else SpanStyle()
            pushLink(LinkAnnotation.Clickable(
                tag = value.index.toString(),
                styles = TextLinkStyles(style = style),
                linkInteractionListener = { link ->
                    val target = (link as? LinkAnnotation.Clickable)?.tag?.toIntOrNull()
                    if (target != null && token != null) onMoveWords(target - token.index)
                },
            ))
            append(value.text)
            pop()
        }
    }
    val focus = rsvpFocusParts(token?.text.orEmpty())
    val wordSize = when {
        token == null -> 58
        token.text.length <= 12 -> 68
        token.text.length <= 20 -> 52
        else -> 38
    }
    val font = if (settings.font == ReaderFont.SERIF) FontFamily.Serif else FontFamily.SansSerif

    Surface(
        modifier = modifier.fillMaxSize()
            .focusRequester(focusRequester)
            .onPreviewKeyEvent { event ->
                if (event.nativeKeyEvent.action == AndroidKeyEvent.ACTION_DOWN && event.nativeKeyEvent.repeatCount == 0) {
                    onKeyCode(event.nativeKeyEvent.keyCode)
                } else false
            }
            .focusable(),
        color = settings.theme.page.copy(alpha = if (illustrated) .82f else 1f),
        contentColor = settings.theme.ink,
    ) {
        Column(Modifier.fillMaxSize().padding(vertical = 16.dp)) {
            Box(
                Modifier.weight(1f).fillMaxWidth().clickable(enabled = token != null && !loading, onClick = onTogglePlayback)
                    .semantics { contentDescription = token?.let { "Current word ${it.text}" } ?: "Rapid reader is loading" },
                contentAlignment = Alignment.Center,
            ) {
                when {
                    loading -> CircularProgressIndicator()
                    message != null -> Text(
                        message,
                        modifier = Modifier.padding(horizontal = 20.dp),
                        style = MaterialTheme.typography.titleMedium,
                        textAlign = TextAlign.Center,
                    )
                    token != null -> BoxWithConstraints(Modifier.fillMaxWidth()) {
                        val density = LocalDensity.current
                        val baseStyle = TextStyle(fontSize = wordSize.sp, fontFamily = font)
                        val beforeWidth = textMeasurer.measure(focus.before, baseStyle, softWrap = false, maxLines = 1).size.width.toFloat()
                        val focusWidth = textMeasurer.measure(focus.focus, baseStyle, softWrap = false, maxLines = 1).size.width.toFloat()
                        val afterWidth = textMeasurer.measure(focus.after, baseStyle, softWrap = false, maxLines = 1).size.width.toFloat()
                        val fittedSize = (wordSize * rsvpWordScale(
                            beforeWidth,
                            focusWidth,
                            afterWidth,
                            with(density) { maxWidth.toPx() },
                        )).coerceAtLeast(1f).sp
                        val fittedStyle = TextStyle(fontSize = fittedSize, fontFamily = font)
                        val fittedFocusWidth = with(density) {
                            textMeasurer.measure(focus.focus, fittedStyle, softWrap = false, maxLines = 1).size.width.toDp()
                        }
                        val beforeSlot = (maxWidth * RSVP_FOCUS_ANCHOR - fittedFocusWidth / 2).coerceAtLeast(0.dp)
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Text(
                                focus.before,
                                modifier = Modifier.width(beforeSlot),
                                textAlign = TextAlign.End,
                                maxLines = 1,
                                softWrap = false,
                                fontSize = fittedSize,
                                fontFamily = font,
                            )
                            Text(
                                focus.focus,
                                modifier = Modifier.testTag("rsvp-focus"),
                                color = accent,
                                maxLines = 1,
                                softWrap = false,
                                fontSize = fittedSize,
                                fontFamily = font,
                            )
                            Text(
                                focus.after,
                                modifier = Modifier.weight(1f),
                                maxLines = 1,
                                softWrap = false,
                                fontSize = fittedSize,
                                fontFamily = font,
                            )
                        }
                    }
                }
            }
            Text(
                text = context,
                modifier = Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, bottom = 12.dp)
                    .semantics {
                        if (contextTokens.isNotEmpty()) {
                            contentDescription = "Current sentence. Tap a word to pause and move to it."
                        }
                    },
                style = MaterialTheme.typography.bodyMedium.copy(
                    color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = .62f),
                    textAlign = TextAlign.Center,
                ),
                minLines = 3,
                maxLines = 3,
            )
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(onClick = { onMoveSentence(false) }, enabled = token != null && !loading) { Text("Previous sentence") }
                TextButton(onClick = { onMoveSentence(true) }, enabled = token != null && !loading) { Text("Next sentence") }
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 20.dp),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                OutlinedButton(onClick = { onMoveWords(-5) }, enabled = token != null && !loading) { Text("−5 words") }
                Spacer(Modifier.width(16.dp))
                FilledIconButton(onClick = onTogglePlayback, enabled = token != null && !loading, modifier = Modifier.size(64.dp)) {
                    Icon(
                        if (playing) Icons.Default.Pause else Icons.Default.PlayArrow,
                        when {
                            listening && playing -> "Pause narration"
                            listening -> "Resume narration"
                            playing -> "Pause rapid reader"
                            else -> "Play rapid reader"
                        },
                        modifier = Modifier.size(30.dp),
                    )
                }
                Spacer(Modifier.width(16.dp))
                OutlinedButton(onClick = { onMoveWords(5) }, enabled = token != null && !loading) { Text("+5 words") }
            }
            Row(
                Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 20.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (listening) {
                    val speedIndex = narrationPlaybackSpeeds.indexOf(narrationSpeed).coerceAtLeast(0)
                    Text("Listening speed", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
                    IconButton(
                        onClick = { onChangeNarrationSpeed(narrationPlaybackSpeeds[(speedIndex - 1).coerceAtLeast(0)]) },
                        enabled = speedIndex > 0,
                    ) { Text("−", style = MaterialTheme.typography.titleLarge) }
                    Text(
                        String.format(Locale.ROOT, "%.1fx", narrationSpeed),
                        Modifier.width(88.dp),
                        textAlign = TextAlign.Center,
                    )
                    IconButton(
                        onClick = { onChangeNarrationSpeed(narrationPlaybackSpeeds[(speedIndex + 1).coerceAtMost(narrationPlaybackSpeeds.lastIndex)]) },
                        enabled = speedIndex < narrationPlaybackSpeeds.lastIndex,
                    ) { Text("+", style = MaterialTheme.typography.titleLarge) }
                } else {
                    Text("Base speed", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
                    IconButton(
                        onClick = { onChangeSpeed(settings.rsvpWordsPerMinute - RSVP_WPM_STEP) },
                        enabled = settings.rsvpWordsPerMinute > MIN_RSVP_WPM,
                    ) { Text("−", style = MaterialTheme.typography.titleLarge) }
                    Text("${settings.rsvpWordsPerMinute} WPM", Modifier.width(88.dp), textAlign = TextAlign.Center)
                    IconButton(
                        onClick = { onChangeSpeed(settings.rsvpWordsPerMinute + RSVP_WPM_STEP) },
                        enabled = settings.rsvpWordsPerMinute < MAX_RSVP_WPM,
                    ) { Text("+", style = MaterialTheme.typography.titleLarge) }
                }
            }
            if (!listening && settings.rsvpWordsPerMinute > 400) {
                Text(
                    "Higher speeds can reduce comprehension.",
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp),
                    style = MaterialTheme.typography.bodySmall,
                    textAlign = TextAlign.Center,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

