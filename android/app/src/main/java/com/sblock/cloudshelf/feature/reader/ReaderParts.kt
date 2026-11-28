package com.sblock.cloudshelf.feature.reader

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.sizeIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.feature.comics.reader.PageSpread
import com.sblock.cloudshelf.feature.comics.reader.ReaderInteraction
import kotlin.math.roundToInt

/*
 * Pieces both readers draw the same way: the Pages choice, the page number and its switch, the slider
 * in the place strip, the card for a long-pressed paragraph, and a zoomed picture.
 */

/**
 * How many pages share the screen, in the Page layout group of Display. Each reader shows it only where
 * two pages fit side by side; Auto uses the same rule in both (see ReaderLayoutPolicy).
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ReaderPagesChoice(pages: PageSpread, onPages: (PageSpread) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("Pages", style = MaterialTheme.typography.labelLarge, modifier = Modifier.width(52.dp))
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf(PageSpread.AUTO to "Auto", PageSpread.ONE to "One", PageSpread.TWO to "Two").forEach { (choice, label) ->
                FilterChip(
                    selected = pages == choice,
                    onClick = { onPages(choice) },
                    label = { Text(label) },
                    modifier = Modifier.semantics {
                        selected = pages == choice
                        role = Role.RadioButton
                        contentDescription = "Pages $label"
                    },
                )
            }
        }
    }
    if (pages == PageSpread.AUTO) {
        Text(
            "Two pages when the screen is wide enough for both at full size.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** A setting that is on or off, with a line saying which. The whole row toggles it. */
@Composable
internal fun ReaderSwitchRow(
    title: String,
    checked: Boolean,
    onCheckedChange: (Boolean) -> Unit,
    subtitle: String = if (checked) "On" else "Off",
    enabled: Boolean = true,
) {
    Row(
        Modifier.fillMaxWidth().clickable(enabled = enabled) { onCheckedChange(!checked) },
        horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(vertical = 6.dp)) {
            Text(title, style = MaterialTheme.typography.titleSmall)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Switch(
            checked = checked, enabled = enabled, onCheckedChange = onCheckedChange,
            modifier = Modifier.semantics { contentDescription = title },
        )
    }
}

/** The Page number switch in Display. One setting, shared by both readers and every book. */
@Composable
internal fun ReaderPageNumberSwitch(on: Boolean, onChange: (Boolean) -> Unit) =
    ReaderSwitchRow("Page number", on, onChange, if (on) "A small number at the foot of the page" else "Off")

/**
 * The small page number in the page's bottom margin. It takes no band of its own: the caller places it
 * at the foot of the page, clear of the gesture bar. The pill wears the theme's page colour, so it reads
 * over a page image as well as over text, in every theme. A tap on it shows the bar.
 */
@Composable
internal fun ReaderPageNumber(text: String, description: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val colors = MaterialTheme.colorScheme
    Box(
        modifier
            .background(colors.background.copy(alpha = .78f), RoundedCornerShape(50))
            .clickable(onClickLabel = "Show the bar", onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 1.dp)
            .semantics(mergeDescendants = true) { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Text(text, style = MaterialTheme.typography.labelSmall, color = colors.onBackground.copy(alpha = .72f), maxLines = 1)
    }
}

/**
 * The slider in the place strip, through the whole document, in pages from 0 to [last]. While it is
 * dragged [onPreview] gets the page it would land on, so the strip can show it; the reader moves only
 * on release ([onCommit]). It runs the way the pages do: right to left for manga and vertical Japanese.
 */
@Composable
internal fun ReaderPlaceSlider(
    value: Int,
    last: Int,
    rightToLeft: Boolean,
    enabled: Boolean,
    onPreview: (Int?) -> Unit,
    onCommit: (Int) -> Unit,
) {
    if (last <= 0) return
    var target by remember { mutableStateOf<Int?>(null) }
    CompositionLocalProvider(LocalLayoutDirection provides if (rightToLeft) LayoutDirection.Rtl else LayoutDirection.Ltr) {
        Slider(
            value = (target ?: value).coerceIn(0, last).toFloat(),
            onValueChange = { target = it.roundToInt().coerceIn(0, last); onPreview(target) },
            onValueChangeFinished = { target?.let(onCommit); target = null; onPreview(null) },
            valueRange = 0f..last.toFloat(),
            enabled = enabled,
            colors = SliderDefaults.colors(
                inactiveTrackColor = MaterialTheme.colorScheme.surfaceVariant,
                inactiveTickColor = Color.Transparent, activeTickColor = Color.Transparent,
            ),
            modifier = Modifier.fillMaxWidth().height(40.dp).semantics { contentDescription = "Page slider" },
        )
    }
}

/**
 * The paragraph picked with a long press, as real selectable text: drag the handles to copy part of it,
 * or Copy all. [onReflow] is the page reader's "Reflow from here", where a PDF has reflowed text.
 */
@Composable
internal fun ReaderSelectionCard(
    place: String,
    description: String,
    text: String,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
    onReflow: (() -> Unit)? = null,
) {
    val clipboard = LocalClipboardManager.current
    BackHandler(onBack = onDismiss)
    Box(modifier.fillMaxSize().padding(12.dp), contentAlignment = Alignment.BottomCenter) {
        Surface(
            color = MaterialTheme.colorScheme.surface, contentColor = MaterialTheme.colorScheme.onSurface,
            shape = RoundedCornerShape(18.dp), shadowElevation = 8.dp,
            modifier = Modifier.fillMaxWidth().sizeIn(maxWidth = 640.dp).semantics { contentDescription = description },
        ) {
            Column(Modifier.padding(start = 18.dp, end = 8.dp, top = 6.dp, bottom = 10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(place, Modifier.weight(1f), color = LocalContentColor.current.copy(alpha = .62f), style = MaterialTheme.typography.labelLarge, maxLines = 1)
                    TextButton(onClick = { clipboard.setText(AnnotatedString(text)); onDismiss() }) { Text("Copy all") }
                    onReflow?.let { open -> TextButton(onClick = open) { Text("Reflow from here") } }
                    IconButton(onClick = onDismiss, modifier = Modifier.size(44.dp)) { Icon(Icons.Outlined.Close, "Close selection") }
                }
                SelectionContainer(Modifier.heightIn(max = 220.dp).verticalScroll(rememberScrollState()).padding(end = 10.dp)) {
                    Text(text, style = MaterialTheme.typography.bodyLarge)
                }
            }
        }
    }
}

/**
 * A picture opened from the text, over the whole screen in the theme's page colour, zoomed the way the
 * page reader zooms a page: pinch to zoom, drag to pan, double tap for 250% and back. A single tap or
 * Back closes it.
 */
@Composable
internal fun ZoomedImage(bitmap: Bitmap, description: String, onClose: () -> Unit, modifier: Modifier = Modifier) {
    BackHandler(onBack = onClose)
    var scale by remember(bitmap) { mutableFloatStateOf(1f) }
    var pan by remember(bitmap) { mutableStateOf(Offset.Zero) }
    var size by remember { mutableStateOf(IntSize.Zero) }
    fun clampPan(value: Offset, atScale: Float): Offset {
        val maxX = (atScale - 1f) * size.width / 2f
        val maxY = (atScale - 1f) * size.height / 2f
        return Offset(value.x.coerceIn(-maxX, maxX), value.y.coerceIn(-maxY, maxY))
    }
    val transform = rememberTransformableState { zoomChange, panChange, _ ->
        scale = (scale * zoomChange).coerceIn(1f, ReaderInteraction.MAX_SCALE)
        pan = clampPan(pan + panChange, scale)
    }
    val image = remember(bitmap) { bitmap.asImageBitmap() }
    Box(
        modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)
            .onSizeChanged { size = it }
            .semantics { contentDescription = "Zoomed picture. Tap to close" }
            .pointerInput(bitmap) {
                detectTapGestures(
                    onDoubleTap = {
                        if (scale > 1f) { scale = 1f; pan = Offset.Zero } else scale = ReaderInteraction.DOUBLE_TAP_SCALE
                    },
                    onTap = { onClose() },
                )
            }
            .transformable(transform),
        contentAlignment = Alignment.Center,
    ) {
        androidx.compose.foundation.Image(
            bitmap = image,
            contentDescription = description,
            contentScale = ContentScale.Fit,
            modifier = Modifier.fillMaxSize().padding(8.dp).graphicsLayer {
                scaleX = scale
                scaleY = scale
                translationX = pan.x
                translationY = pan.y
            },
        )
    }
}
