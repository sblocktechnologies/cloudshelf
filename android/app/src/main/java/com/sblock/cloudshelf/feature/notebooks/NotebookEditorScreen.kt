package com.sblock.cloudshelf.feature.notebooks

import android.view.MotionEvent
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsIgnoringVisibility
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.CloudDownload
import androidx.compose.material.icons.outlined.DeleteSweep
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Collections
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.input.pointer.pointerInteropFilter
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.feature.reader.ReaderControlGroup
import com.sblock.cloudshelf.ui.chrome.BarAction
import com.sblock.cloudshelf.ui.chrome.BarPanel
import com.sblock.cloudshelf.ui.chrome.BarPanelRow
import com.sblock.cloudshelf.ui.chrome.BarScrim
import com.sblock.cloudshelf.ui.chrome.DrawingFootBand
import com.sblock.cloudshelf.ui.chrome.DrawingPlaceStrip
import com.sblock.cloudshelf.ui.chrome.ShelfBar

private enum class NotebookPanel { PAGES, PEN, MORE }

/** The pen colours a notebook offers, as stored on the server. */
internal val NotebookPenColors = listOf("#18332A" to "Forest green", "#1D4ED8" to "Blue", "#B91C1C" to "Red", "#111111" to "Black")
internal val NotebookPenWidths = listOf(1f to "Fine", 1.5f to "Medium", 3f to "Bold")

/**
 * The notebook editor: the page, and the one bar every screen has. Shelf, Pages (this notebook's pages
 * and Add page), Pen (tool, colour, width) and More (clear the page, sync fixes). The strip above the bar
 * shows the time, the notebook and how it is saved, with the page arrows and Undo.
 *
 * A tap on the page draws, so the bar never comes from the page. It shows when the notebook opens, the
 * first stroke puts it away, and a tap on the band under the page brings it back, as the page number does
 * in the text reader. Back closes a panel, then the bar, then the notebook.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun NotebookEditorScreen(
    title: String,
    state: NotebookEditorState,
    onShelf: () -> Unit,
    viewModel: NotebookViewModel,
) {
    var confirmClear by remember { mutableStateOf(false) }
    var barShown by rememberSaveable { mutableStateOf(true) }
    var panel by rememberSaveable { mutableStateOf<NotebookPanel?>(null) }
    val busy = state.pageLoading || state.addingPage
    val loaded = state.details != null
    fun toggle(target: NotebookPanel) { panel = if (panel == target) null else target }
    BackHandler(enabled = panel != null) { panel = null }
    BackHandler(enabled = panel == null && barShown && loaded) { barShown = false }
    // Until the notebook opens there is nothing to draw on, so the bar stays, as it does while a book loads.
    LaunchedEffect(loaded) { if (!loaded) barShown = true }
    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background,
        contentColor = MaterialTheme.colorScheme.onSurface,
    ) {
        Box(Modifier.fillMaxSize()) {
            // Nothing lives at the top: only clearance for a camera cutout.
            Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
                Box(Modifier.weight(1f).fillMaxWidth().padding(start = 10.dp, end = 10.dp, top = 10.dp), contentAlignment = Alignment.Center) {
                    val details = state.details
                    if (details == null) Text("Opening notebook…")
                    else NotebookPage(
                        state = state,
                        modifier = Modifier.aspectRatio(pageAspectRatio(details.pageWidthMm, details.pageHeightMm), matchHeightConstraintsFirst = true).fillMaxSize(),
                        onBegin = { point, eraser -> barShown = false; panel = null; viewModel.beginStroke(point, eraser) },
                        onAppend = viewModel::appendPoints,
                        onFinish = viewModel::finishStroke,
                        onCancel = viewModel::cancelStroke,
                    )
                }
                DrawingFootBand(
                    footLabel(state), MaterialTheme.colorScheme.onBackground, onShowBar = { barShown = true },
                    modifier = Modifier.windowInsetsPadding(
                        WindowInsets.navigationBarsIgnoringVisibility.union(WindowInsets.displayCutout).only(WindowInsetsSides.Bottom),
                    ),
                    height = 28.dp,
                )
            }
            if (barShown) {
                if (panel != null) BarScrim({ panel = null }, Modifier.fillMaxSize())
                Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
                    when (panel) {
                        NotebookPanel.PAGES -> BarPanel("Pages") {
                            Column(Modifier.fillMaxWidth().heightIn(max = 440.dp).verticalScroll(rememberScrollState()).padding(bottom = 8.dp)) {
                                BarPanelRow(Icons.Outlined.Add, if (state.addingPage) "Adding a page…" else "Add page", "Needs a connection") {
                                    if (!busy && state.activePoints.isEmpty()) { panel = null; viewModel.addPage() }
                                }
                                repeat(state.pageCount) { index ->
                                    BarPanelRow(Icons.Outlined.Description, "Page ${index + 1}", selected = index == state.pageIndex) {
                                        panel = null; viewModel.goToPage(index)
                                    }
                                }
                            }
                        }
                        NotebookPanel.PEN -> BarPanel("Pen") { PenControls(state, viewModel) }
                        NotebookPanel.MORE -> BarPanel("More") {
                            when (state.syncState) {
                                NotebookSyncState.CONFLICT -> {
                                    BarPanelRow(Icons.Outlined.Refresh, "Retry local", "Send this device's page") { if (!busy) { panel = null; viewModel.retryConflict() } }
                                    BarPanelRow(Icons.Outlined.CloudDownload, "Reload server", "Use the server's page") { if (!busy) { panel = null; viewModel.reloadServerPage() } }
                                }
                                NotebookSyncState.OFFLINE, NotebookSyncState.ERROR ->
                                    BarPanelRow(Icons.Outlined.Refresh, "Retry saving") { if (!busy) { panel = null; viewModel.retrySave() } }
                                else -> Unit
                            }
                            if (state.document.strokes.isNotEmpty()) BarPanelRow(Icons.Outlined.DeleteSweep, "Clear this page", "Page ${state.pageIndex + 1}") {
                                if (!busy) { panel = null; confirmClear = true }
                            }
                        }
                        null -> DrawingPlaceStrip("$title · ${syncLabel(state)}", message = state.message) {
                            if (loaded) {
                                IconButton(onClick = viewModel::previousPage, enabled = !busy && state.pageIndex > 0) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Previous page") }
                                Text(
                                    "${state.pageIndex + 1} of ${state.pageCount}", style = MaterialTheme.typography.labelMedium,
                                    modifier = Modifier.semantics { contentDescription = "At page ${state.pageIndex + 1} of ${state.pageCount}" },
                                )
                                IconButton(onClick = viewModel::nextPage, enabled = !busy && state.pageIndex + 1 < state.pageCount) { Icon(Icons.AutoMirrored.Outlined.ArrowForward, "Next page") }
                                TextButton(onClick = viewModel::undo, enabled = !busy && state.document.strokes.isNotEmpty()) {
                                    Icon(Icons.AutoMirrored.Outlined.Undo, null, Modifier.size(18.dp))
                                    Text("Undo", Modifier.padding(start = 6.dp))
                                }
                            }
                        }
                    }
                    ShelfBar(
                        onShelf = onShelf,
                        place = BarAction("Pages", Icons.Outlined.Collections, panel == NotebookPanel.PAGES) { toggle(NotebookPanel.PAGES) }.takeIf { loaded },
                        fourth = BarAction("Pen", Icons.Outlined.Edit, panel == NotebookPanel.PEN) { toggle(NotebookPanel.PEN) }.takeIf { loaded },
                        // More holds only what can be done now: a sync fix, or clearing a page with ink on it.
                        onMore = { toggle(NotebookPanel.MORE) }.takeIf { loaded && (state.document.strokes.isNotEmpty() || state.syncState in SyncProblems || panel == NotebookPanel.MORE) },
                        moreSelected = panel == NotebookPanel.MORE,
                    )
                }
            }
        }
    }
    if (confirmClear) AlertDialog(
        onDismissRequest = { confirmClear = false },
        title = { Text("Clear this page?") },
        text = { Text("Only page ${state.pageIndex + 1} will be cleared.") },
        confirmButton = { TextButton(onClick = { confirmClear = false; viewModel.clearPage() }) { Text("Clear page") } },
        dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("Cancel") } },
    )
}

/** The Pen panel: the same groups and chips as a reader's Display panel. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PenControls(state: NotebookEditorState, viewModel: NotebookViewModel) {
    Column(
        Modifier.fillMaxWidth().heightIn(max = 440.dp).verticalScroll(rememberScrollState()).padding(start = 20.dp, end = 20.dp, bottom = 12.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        ReaderControlGroup("Tool") {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(selected = state.tool == InkTool.PEN, onClick = { viewModel.setTool(InkTool.PEN) }, label = { Text("Pen") }, modifier = Modifier.weight(1f))
                FilterChip(selected = state.tool == InkTool.ERASER, onClick = { viewModel.setTool(InkTool.ERASER) }, label = { Text("Eraser") }, modifier = Modifier.weight(1f))
            }
            Text(
                "A stylus button or the pen's eraser end always erases.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        ReaderControlGroup("Colour") {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                NotebookPenColors.forEach { (color, name) ->
                    val chosen = state.color == color
                    Box(
                        Modifier.size(40.dp).background(inkColor(color), CircleShape)
                            .border(if (chosen) 3.dp else 1.dp, if (chosen) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline, CircleShape)
                            .clickable(role = Role.RadioButton) { viewModel.setColor(color) }
                            .semantics { contentDescription = "Pen color $name"; selected = chosen },
                    )
                }
            }
        }
        ReaderControlGroup("Width") {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                NotebookPenWidths.forEach { (width, label) ->
                    FilterChip(selected = state.width == width, onClick = { viewModel.setWidth(width) }, label = { Text(label) }, modifier = Modifier.weight(1f))
                }
            }
        }
    }
}

private val SyncProblems = setOf(NotebookSyncState.CONFLICT, NotebookSyncState.OFFLINE, NotebookSyncState.ERROR)

private fun footLabel(state: NotebookEditorState): String =
    if (state.details == null) "Opening…" else "Page ${state.pageIndex + 1} of ${state.pageCount} · ${syncLabel(state)}"


@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun NotebookPage(
    state: NotebookEditorState,
    modifier: Modifier,
    onBegin: (InkPoint, Boolean) -> Unit,
    onAppend: (List<InkPoint>) -> Unit,
    onFinish: () -> Unit,
    onCancel: () -> Unit,
) {
    val details = state.details ?: return
    var viewSize by remember { mutableStateOf(IntSize.Zero) }
    Canvas(
        modifier.background(Color(0xFFFFFEF8)).border(1.dp, Color(0xFFB8B4A8))
            .onSizeChanged { viewSize = it }
            .pointerInteropFilter { event ->
                fun point(x: Float = event.x, y: Float = event.y, pressure: Float = event.pressure): InkPoint = normalizeInkPoint(
                    x, y, viewSize.width.toFloat(), viewSize.height.toFloat(),
                    details.pageWidthMm, details.pageHeightMm, pressure,
                )
                if (state.pageLoading || state.addingPage) false else when (event.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        val eraser = event.getToolType(0) == MotionEvent.TOOL_TYPE_ERASER || event.buttonState and MotionEvent.BUTTON_STYLUS_PRIMARY != 0
                        onBegin(point(), eraser); true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        if (event.pointerCount != 1) onCancel() else {
                            val samples = buildList {
                                for (history in 0 until event.historySize) add(point(event.getHistoricalX(0, history), event.getHistoricalY(0, history), event.getHistoricalPressure(0, history)))
                                add(point())
                            }
                            onAppend(samples)
                        }
                        true
                    }
                    MotionEvent.ACTION_POINTER_DOWN -> { onCancel(); true }
                    MotionEvent.ACTION_UP -> { if (event.pointerCount == 1) { onAppend(listOf(point())); onFinish() } else onCancel(); true }
                    MotionEvent.ACTION_CANCEL -> { onCancel(); true }
                    else -> true
                }
            }
            .semantics {
                contentDescription = "Writable page ${state.pageIndex + 1} of ${state.pageCount}"
                if (state.pageLoading || state.addingPage) disabled()
            },
    ) {
        val line = Color(0xFF8AA7BE).copy(alpha = .34f)
        if (details.paperStyle == "ruled" || details.paperStyle == "grid") {
            paperLinePositions(details.pageHeightMm, details.lineSpacingMm).forEach { mm ->
                val y = mm / details.pageHeightMm * viewSize.height
                drawLine(line, Offset(0f, y), Offset(viewSize.width.toFloat(), y), 1f)
            }
        }
        if (details.paperStyle == "grid") {
            paperLinePositions(details.pageWidthMm, details.lineSpacingMm).forEach { mm ->
                val x = mm / details.pageWidthMm * viewSize.width
                drawLine(line, Offset(x, 0f), Offset(x, viewSize.height.toFloat()), 1f)
            }
        }
        drawContext.canvas.saveLayer(Rect(Offset.Zero, this.size), Paint())
        val activeStrokes = state.activePoints.takeIf { it.isNotEmpty() }?.let {
            listOf(InkStroke(tool = state.activeTool, color = state.color, width = state.width, points = it))
        }.orEmpty()
        (state.document.strokes + activeStrokes).forEach { stroke ->
            if (stroke.points.isEmpty()) return@forEach
            val pxPerMm = viewSize.width / details.pageWidthMm
            fun width(point: InkPoint) = (stroke.width * pxPerMm * (.45f + (point.pressure ?: 1f) * .55f)).coerceAtLeast(1f)
            fun offset(point: InkPoint) = Offset(point.x / details.pageWidthMm * viewSize.width, point.y / details.pageHeightMm * viewSize.height)
            val color = if (stroke.tool == InkTool.ERASER) Color.Transparent else inkColor(stroke.color)
            val blendMode = if (stroke.tool == InkTool.ERASER) BlendMode.Clear else BlendMode.SrcOver
            if (stroke.points.size == 1) {
                val point = stroke.points.single()
                drawCircle(color, width(point) / 2f, offset(point), blendMode = blendMode)
            } else {
                stroke.points.zipWithNext().forEach { (start, end) ->
                    drawLine(color, offset(start), offset(end), (width(start) + width(end)) / 2f, StrokeCap.Round, blendMode = blendMode)
                }
            }
        }
        drawContext.canvas.restore()
    }
}

private fun syncLabel(state: NotebookEditorState): String = when (state.syncState) {
    NotebookSyncState.OFFLINE -> "Saved locally · Offline"
    NotebookSyncState.SAVING -> "Saving…"
    NotebookSyncState.SAVED -> "Saved"
    NotebookSyncState.CONFLICT -> "Sync conflict"
    NotebookSyncState.ERROR -> "Save error"
}

@Composable private fun syncColor(state: NotebookSyncState): Color = when (state) {
    NotebookSyncState.SAVED -> Color(0xFF74C69D)
    NotebookSyncState.CONFLICT, NotebookSyncState.ERROR -> MaterialTheme.colorScheme.error
    else -> MaterialTheme.colorScheme.onSurfaceVariant
}

private fun inkColor(hex: String): Color = runCatching { Color(android.graphics.Color.parseColor(hex)) }.getOrDefault(Color.Black)
