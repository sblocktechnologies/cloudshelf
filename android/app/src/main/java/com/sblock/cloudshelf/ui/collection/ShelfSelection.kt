package com.sblock.cloudshelf.ui.collection

import android.os.SystemClock
import android.view.KeyEvent as AndroidKeyEvent
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaItem

/*
 * One tap rule for every spine, cover, case and box in the app:
 *
 * - The first tap selects the item and shows its action row (title, one line, the filled
 *   primary button and Details).
 * - A tap on the item that is already selected does the primary action, the same as the
 *   filled button. A double tap is two taps, so it selects and starts in one go.
 * - Details is the text button in the row.
 * - A controller's confirm button on a focused item does what a tap on a selected item does.
 *   Focus selects, so the row always shows what confirm will do.
 */

/** What a shelf can start for an item. The main activity provides these to every browse screen. */
data class ShelfItemActions(
    val onOpen: (MediaItem) -> Unit = {},
    val onDownload: (MediaItem) -> Unit = {},
)

/** The open and download actions for shelves below the main activity. Details stays with each screen. */
val LocalShelfItemActions = staticCompositionLocalOf { ShelfItemActions() }

/** The filled button's action, and so what a tap on a selected item does. */
internal fun runShelfPrimary(
    item: MediaItem,
    onOpen: (MediaItem) -> Unit,
    onDownload: (MediaItem) -> Unit,
    onDetails: (MediaItem) -> Unit,
) {
    when {
        immersiveShelfDownloadActive(item) -> Unit
        immersiveShelfCanDownload(item) -> onDownload(item)
        immersiveShelfCanOpen(item) -> onOpen(item)
        else -> onDetails(item)
    }
}

/** The filled button's label, the same word the spoken description uses. */
internal fun shelfPrimaryLabel(item: MediaItem): String = when {
    item.downloadState == DownloadState.QUEUED -> "Waiting…"
    item.downloadState == DownloadState.VERIFYING -> "Verifying…"
    immersiveShelfDownloadActive(item) -> "Downloading ${(item.downloadProgress.coerceIn(0f, 1f) * 100).toInt()}%"
    immersiveShelfCanDownload(item) -> "Download"
    immersiveShelfCanOpen(item) -> openVerb(item.kind)
    else -> "Details"
}

/** What a second activation does, for the spoken description of a selected object. */
internal fun shelfSelectedActionDescription(item: MediaItem): String = when {
    immersiveShelfDownloadActive(item) -> "downloading"
    immersiveShelfCanDownload(item) -> "activate again to download"
    immersiveShelfCanOpen(item) -> "activate again to ${openVerb(item.kind).lowercase()}"
    else -> "activate again for details"
}

/**
 * The tap rule's memory. A double tap is two taps: the first selects, the second starts. When
 * the first tap selects, the shelf moves the item into place, so the second tap can land on a
 * neighbour or in a gap. A tap that comes within the double-tap time and close to the tap that
 * selected is therefore the second half of a double tap, and starts the item just selected.
 * A third tap in the same window does not start it again.
 *
 * Where each touch goes down is recorded by [recordTouches] on the screen or shelf that holds
 * the items, in that holder's own coordinates.
 */
internal class ShelfTaps {
    private var lastStart = -StartGapMillis
    private var downTime = 0L
    private var downX = 0f
    private var downY = 0f
    private var selectTime = -DoubleTapMillis
    private var selectX = 0f
    private var selectY = 0f
    private var selectedItem: MediaItem? = null
    private var slop = 0f

    fun down(x: Float, y: Float, time: Long, slopPx: Float) {
        downX = x
        downY = y
        downTime = time
        slop = slopPx
    }

    /** A tap (or a confirm) on [item]: start it when [selected], otherwise select it. */
    fun tap(item: MediaItem, selected: Boolean, select: () -> Unit, primary: (MediaItem) -> Unit) {
        val previous = selectedItem
        when {
            selected -> start(item, primary)
            previous != null && secondHalf() -> start(previous, primary)
            else -> {
                select()
                selectedItem = item
                selectTime = downTime
                selectX = downX
                selectY = downY
            }
        }
    }

    /** The touch just recorded is the second half of a double tap on the item just selected. */
    fun pendingSecondHalf(): Boolean = selectedItem != null && secondHalf()

    /** Starts the item the last tap selected, as the second half of a double tap does. */
    fun startSelected(primary: (MediaItem) -> Unit) {
        selectedItem?.let { start(it, primary) }
    }

    private fun secondHalf(): Boolean {
        val gap = downTime - selectTime
        return gap in 1..DoubleTapMillis && kotlin.math.hypot(downX - selectX, downY - selectY) <= slop
    }

    private fun start(item: MediaItem, primary: (MediaItem) -> Unit) {
        val now = SystemClock.uptimeMillis()
        if (now - lastStart < StartGapMillis) return
        lastStart = now
        primary(item)
    }

    private companion object {
        val DoubleTapMillis = android.view.ViewConfiguration.getDoubleTapTimeout().toLong()
        const val StartGapMillis = 450L
    }
}

/** Notes where each touch goes down, without taking it, for [ShelfTaps]. */
@Composable
internal fun Modifier.recordTouches(taps: ShelfTaps): Modifier {
    val slop = with(LocalDensity.current) { 64.dp.toPx() }
    return pointerInput(taps, slop) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            taps.down(down.position.x, down.position.y, down.uptimeMillis, slop)
        }
    }
}

/**
 * The one selected object of a screen with several shelves or a grid. [shelfKey] tells apart
 * the same item on two shelves (Recent and its own collection), so only the tapped one opens.
 */
@Stable
class ShelfSelectionState internal constructor(shelfKey: String, itemId: String) {
    var shelfKey by mutableStateOf(shelfKey)
        private set
    var itemId by mutableStateOf(itemId)
        private set
    internal val taps = ShelfTaps()

    val isEmpty: Boolean get() = itemId.isEmpty()

    /** The selected item's id on [shelf], or "" when the selection is elsewhere. */
    fun selectedIn(shelf: String): String = if (shelfKey == shelf) itemId else ""

    fun isSelected(shelf: String, item: MediaItem): Boolean = shelfKey == shelf && itemId == item.id

    fun select(shelf: String, id: String) {
        shelfKey = shelf
        itemId = id
    }

    fun clear() {
        shelfKey = ""
        itemId = ""
    }

    /** The tap rule: select, or start the item that is already selected. */
    fun tap(shelf: String, item: MediaItem, primary: (MediaItem) -> Unit) {
        taps.tap(item, isSelected(shelf, item), { select(shelf, item.id) }, primary)
    }

    companion object {
        val Saver = Saver<ShelfSelectionState, List<String>>(
            save = { listOf(it.shelfKey, it.itemId) },
            restore = { ShelfSelectionState(it[0], it[1]) },
        )
    }
}

@Composable
fun rememberShelfSelection(key: Any? = null): ShelfSelectionState =
    rememberSaveable(key, saver = ShelfSelectionState.Saver) { ShelfSelectionState("", "") }

/**
 * Selects an object when a controller or keyboard moves focus to it, and makes the gamepad's A
 * button do what a tap does. Touch never focuses these objects, so touch is unchanged.
 */
internal fun Modifier.shelfFocusSelects(onFocused: () -> Unit, onConfirm: () -> Unit): Modifier =
    onFocusChanged { if (it.isFocused) onFocused() }.gamepadConfirm(onConfirm)

/** The gamepad's A button confirms, as Enter and the D-pad centre already do for a clickable. */
internal fun Modifier.gamepadConfirm(onConfirm: () -> Unit): Modifier = onPreviewKeyEvent { event ->
    val native = event.nativeKeyEvent
    val confirm = native.keyCode == AndroidKeyEvent.KEYCODE_BUTTON_A
    if (confirm && native.action == AndroidKeyEvent.ACTION_DOWN && native.repeatCount == 0) onConfirm()
    confirm
}

/**
 * A screen with several shelves or a grid of covers: its content, with the selected item's
 * action row at the foot of the screen, just above the bar, where the main shelf has it. The
 * row appears with the first tap. Back clears the selection before it leaves the screen.
 *
 * [content] gets the height the row takes, to pad its scrolling list so nothing hides behind it.
 */
@Composable
fun ShelfSelectionHost(
    selection: ShelfSelectionState,
    items: List<MediaItem>,
    onDetails: (MediaItem) -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable BoxScope.(primary: (MediaItem) -> Unit, rowHeight: Dp) -> Unit,
) {
    val actions = LocalShelfItemActions.current
    val selected = if (selection.isEmpty) null else items.firstOrNull { it.id == selection.itemId }
    val primary: (MediaItem) -> Unit = { runShelfPrimary(it, actions.onOpen, actions.onDownload, onDetails) }
    var rowHeight by remember { mutableStateOf(0.dp) }
    val density = LocalDensity.current
    BackHandler(enabled = selected != null) { selection.clear() }
    // Keep the last item through the row's exit, so it does not empty out while it folds away.
    var shown by remember { mutableStateOf<MediaItem?>(null) }
    if (selected != null) shown = selected
    Box(modifier.recordTouches(selection.taps)) {
        content(primary, if (selected != null) rowHeight else 0.dp)
        AnimatedVisibility(
            visible = selected != null,
            modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
            enter = expandVertically(expandFrom = Alignment.Top) + fadeIn(),
            exit = shrinkVertically(shrinkTowards = Alignment.Top) + fadeOut(),
        ) {
            Surface(
                color = MaterialTheme.colorScheme.background,
                modifier = Modifier.fillMaxWidth().testTag("shelf-actions-dock")
                    // The row rises over the bottom of the screen as the first tap selects. If the
                    // second tap of a double tap lands on it, it still starts the item, and never
                    // presses Details or the button by surprise.
                    .pointerInput(selection.taps) {
                        awaitEachGesture {
                            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                            if (selection.taps.pendingSecondHalf()) {
                                down.consume()
                                waitForUpOrCancellation(PointerEventPass.Initial)?.consume()
                                selection.taps.startSelected(primary)
                            }
                        }
                    }
                    .onSizeChanged { rowHeight = with(density) { it.height.toDp() } },
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = .6f))
                    BoxWithConstraints(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                        val compact = maxWidth < 600.dp
                        SelectedShelfActions(
                            item = shown,
                            onOpen = actions.onOpen,
                            onDownload = actions.onDownload,
                            onDetails = onDetails,
                            compact = compact,
                            short = !compact,
                            titleLines = 1,
                        )
                    }
                }
            }
        }
    }
}

/**
 * The selected item's action row: its title, one quiet line about it, one filled button for its
 * main action and a text button for Details. The block keeps one height whatever the title
 * length, so nothing around it moves as the selection changes. [short] lays it out in one row:
 * text on the left, buttons on the right.
 */
@Composable
internal fun SelectedShelfActions(
    item: MediaItem?,
    onOpen: (MediaItem) -> Unit,
    onDownload: (MediaItem) -> Unit,
    onDetails: (MediaItem) -> Unit,
    compact: Boolean,
    short: Boolean,
    titleLines: Int = if (short) 1 else 2,
) {
    val titleStyle = if (compact || short) MaterialTheme.typography.titleLarge else MaterialTheme.typography.headlineSmall
    val lineStyle = MaterialTheme.typography.bodyMedium
    val textHeight = with(LocalDensity.current) {
        (titleStyle.lineHeight * titleLines).toDp() + lineStyle.lineHeight.toDp() + 2.dp
    }
    val horizontal = if (compact) 20.dp else 32.dp
    if (item == null) {
        Spacer(Modifier.height(if (short) maxOf(textHeight, 48.dp) + 12.dp else textHeight + 80.dp))
        return
    }
    val canDownload = immersiveShelfCanDownload(item)
    val downloadActive = immersiveShelfDownloadActive(item)
    val canOpen = immersiveShelfCanOpen(item)
    val downloadEstimate = rememberDownloadEstimate(item)
    val about = when {
        downloadActive && downloadEstimate != null -> formatDownloadEstimate(downloadEstimate)
        else -> subtitle(item)?.takeIf { it.isNotBlank() } ?: kindLabel(item)
    }
    val text: @Composable (Modifier, Alignment.Horizontal) -> Unit = { modifier, alignment ->
        Column(modifier, verticalArrangement = Arrangement.Center, horizontalAlignment = alignment) {
            Text(
                shelfTitle(item),
                style = titleStyle,
                fontWeight = FontWeight.SemiBold,
                textAlign = if (alignment == Alignment.Start) TextAlign.Start else TextAlign.Center,
                maxLines = titleLines,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                about,
                style = lineStyle,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 2.dp),
            )
        }
    }
    val buttons: @Composable () -> Unit = {
        // Nothing to start here (a movie, or a format with no reader): Details is the one action.
        if (!canDownload && !canOpen && !downloadActive) {
            ShelfPrimaryButton("Details", Icons.Outlined.Info, enabled = true, progress = null) { onDetails(item) }
        } else {
            ShelfPrimaryButton(
                label = shelfPrimaryLabel(item),
                icon = if (canDownload || downloadActive) Icons.Outlined.Download else openVerbIcon(item.kind),
                enabled = !downloadActive,
                progress = item.downloadProgress.coerceIn(0f, 1f).takeIf { downloadActive },
            ) { runShelfPrimary(item, onOpen, onDownload, onDetails) }
            TextButton(
                onClick = { onDetails(item) },
                modifier = Modifier.height(48.dp),
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.onSurfaceVariant),
                contentPadding = PaddingValues(horizontal = 16.dp),
            ) { Text("Details", maxLines = 1) }
        }
    }
    if (short) {
        // A wide, low strip: text on the left, actions on the right.
        Row(
            Modifier.widthIn(max = 760.dp).fillMaxWidth().padding(horizontal = horizontal, vertical = 6.dp).testTag("shelf-actions"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            text(Modifier.weight(1f).heightIn(min = textHeight), Alignment.Start)
            buttons()
        }
    } else {
        Column(
            Modifier.widthIn(max = 560.dp).fillMaxWidth().padding(horizontal = horizontal).padding(top = 8.dp, bottom = 10.dp)
                .testTag("shelf-actions"),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            text(Modifier.fillMaxWidth().height(textHeight), Alignment.CenterHorizontally)
            Row(
                Modifier.padding(top = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) { buttons() }
        }
    }
}

/** The shelf's one filled button. While a download runs it is disabled and a thin bar along its foot fills. */
@Composable
private fun ShelfPrimaryButton(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    enabled: Boolean,
    progress: Float?,
    onClick: () -> Unit,
) {
    val progressColor = MaterialTheme.colorScheme.primary
    Button(
        onClick = onClick,
        enabled = enabled,
        modifier = Modifier.height(48.dp).widthIn(min = 148.dp).clip(CircleShape).drawWithContent {
            drawContent()
            if (progress != null) {
                val bar = 3.dp.toPx()
                drawRect(progressColor, Offset(0f, size.height - bar), Size(size.width * progress, bar))
            }
        },
        shape = CircleShape,
        contentPadding = PaddingValues(start = 20.dp, end = 26.dp),
    ) {
        Icon(icon, null, Modifier.size(20.dp))
        Text(label, Modifier.padding(start = 8.dp), style = MaterialTheme.typography.titleSmall, maxLines = 1)
    }
}
