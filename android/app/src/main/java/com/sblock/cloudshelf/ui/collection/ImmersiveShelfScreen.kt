package com.sblock.cloudshelf.ui.collection

import android.content.Context
import android.view.KeyEvent as AndroidKeyEvent
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.ArrowDropDown
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.TextButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.data.local.ActivitySessionEntity

internal const val IMMERSIVE_SHELF_PREFERENCES = "immersive_shelf"
internal const val IMMERSIVE_SHELF_SELECTED_ITEM = "selected_item_id"
internal const val IMMERSIVE_SHELF_SELECTED_LIBRARY = "selected_library_id"
private const val RECENT_COLLECTION_ID = "@recent"
private const val RECENTLY_ADDED_COLLECTION_ID = "@recently-added"

/** One choice in the shelf's collection menu: a library, or the Recent or Recently Added shelf. */
internal data class ShelfCollection(val id: String, val name: String, val items: List<MediaItem>)
private const val IMMERSIVE_SELECTED_SCALE = 1.10f

/** The default, object-first view of every collection in one continuous shelf. */
@Composable
fun ImmersiveShelfScreen(
    libraries: List<Library>,
    allItems: List<MediaItem>,
    refreshing: Boolean,
    activitySessions: List<ActivitySessionEntity> = emptyList(),
    onOpen: (MediaItem) -> Unit,
    onDetails: (MediaItem) -> Unit,
    onDownload: (MediaItem) -> Unit = {},
) {
    val context = LocalContext.current
    val preferences = remember(context) {
        context.getSharedPreferences(IMMERSIVE_SHELF_PREFERENCES, Context.MODE_PRIVATE)
    }
    val allShelfItems = remember(libraries, allItems) { allCollectionShelfItems(libraries, allItems) }
    val recent = rememberRecentlyOpenedShelf(allItems, activitySessions, null)
    val recentlyAdded = remember(allItems) { recentlyAddedShelfItems(allItems) }
    // Recent and Recently Added come first, as on Home, then one entry per library.
    val collections = remember(libraries, allShelfItems, recent, recentlyAdded) {
        val counts = allShelfItems.groupingBy { it.libraryId }.eachCount()
        listOfNotNull(
            ShelfCollection(RECENT_COLLECTION_ID, RECENT_SHELF_TITLE, recent).takeIf { recent.isNotEmpty() },
            ShelfCollection(RECENTLY_ADDED_COLLECTION_ID, RECENTLY_ADDED_SHELF_TITLE, recentlyAdded).takeIf { recentlyAdded.isNotEmpty() },
        ) + libraries.mapNotNull { library ->
            counts[library.id]?.let { ShelfCollection(library.id, library.name, allShelfItems.filter { it.libraryId == library.id }) }
        }
    }
    var selectedLibraryId by rememberSaveable {
        mutableStateOf(preferences.getString(IMMERSIVE_SHELF_SELECTED_LIBRARY, null))
    }
    val shelfItems = remember(allShelfItems, collections, selectedLibraryId) {
        collections.firstOrNull { it.id == selectedLibraryId }?.items ?: allShelfItems
    }
    var selectedId by rememberSaveable {
        mutableStateOf(preferences.getString(IMMERSIVE_SHELF_SELECTED_ITEM, "").orEmpty())
    }
    val selected = shelfItems.firstOrNull { it.id == selectedId }
    val settleSelection: (String) -> Unit = { itemId ->
        selectedId = itemId
        preferences.edit().putString(IMMERSIVE_SHELF_SELECTED_ITEM, itemId).apply()
    }

    LaunchedEffect(collections, selectedLibraryId) {
        if (selectedLibraryId != null && collections.none { it.id == selectedLibraryId }) {
            selectedLibraryId = null
            preferences.edit().remove(IMMERSIVE_SHELF_SELECTED_LIBRARY).apply()
        }
    }
    LaunchedEffect(shelfItems, selectedId) {
        if (shelfItems.isNotEmpty() && selected == null) settleSelection(shelfItems.first().id)
    }

    BoxWithConstraints(
        Modifier.fillMaxSize()
            .background(
                Brush.verticalGradient(
                    listOf(
                        MaterialTheme.colorScheme.background,
                        MaterialTheme.colorScheme.surfaceContainerLowest,
                        MaterialTheme.colorScheme.background,
                    ),
                ),
            )
            .background(
                Brush.radialGradient(
                    listOf(MaterialTheme.colorScheme.primary.copy(alpha = .12f), Color.Transparent),
                ),
            ),
    ) {
        val compact = maxWidth < 600.dp
        val horizontalMargin = if (compact) 14.dp else 28.dp
        val tallestMillimetres = shelfItems.maxOfOrNull { physicalPackageSpec(it).record.heightMm } ?: 210f
        // A low window lays the title and actions out in one row to leave the shelf its height.
        val short = maxHeight < 480.dp
        val desiredScale = if (compact) 1.32f else 1.62f
        // Everything that is not the objects themselves: top bar, stage foot and headroom, title and actions.
        val reservedHeight = if (short) 192.dp else 262.dp
        val availableShelfHeight = (maxHeight - reservedHeight).coerceAtLeast(if (short) 84.dp else 142.dp)
        val scale = minOf(desiredScale, availableShelfHeight.value / tallestMillimetres).coerceAtLeast(if (short) .4f else .64f)
        val shelfStageHeight = ShelfLayout.stageHeight(shelfItems, scale)

        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            ImmersiveShelfTopBar(
                itemCount = shelfItems.size,
                collections = collections,
                allCount = allShelfItems.size,
                selectedLibraryId = selectedLibraryId,
                onCollectionSelected = { libraryId ->
                    selectedLibraryId = libraryId
                    preferences.edit().run {
                        if (libraryId == null) remove(IMMERSIVE_SHELF_SELECTED_LIBRARY)
                        else putString(IMMERSIVE_SHELF_SELECTED_LIBRARY, libraryId)
                    }.apply()
                },
                margin = horizontalMargin,
            )
            Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                if (shelfItems.isEmpty()) {
                    ImmersiveShelfEmpty(refreshing)
                } else {
                    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                        ImmersiveSpineShelf(
                            items = shelfItems,
                            selectedId = selectedId,
                            onSelectionSettled = settleSelection,
                            onOpen = onOpen,
                            onDownload = onDownload,
                            onDetails = onDetails,
                            scale = scale,
                            stageHeight = shelfStageHeight,
                            horizontalMargin = horizontalMargin,
                        )
                        SelectedShelfActions(
                            item = selected,
                            onOpen = onOpen,
                            onDownload = onDownload,
                            onDetails = onDetails,
                            compact = compact,
                            short = short,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ImmersiveShelfTopBar(
    itemCount: Int,
    collections: List<ShelfCollection>,
    allCount: Int,
    selectedLibraryId: String?,
    onCollectionSelected: (String?) -> Unit,
    margin: Dp,
) {
    var menuExpanded by remember { mutableStateOf(false) }
    val selectedName = collections.firstOrNull { it.id == selectedLibraryId }?.name
    Row(
        Modifier.fillMaxWidth().padding(start = margin, end = margin, top = 10.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Spacer(Modifier.weight(1f))
        Box {
            Surface(
                onClick = { menuExpanded = true },
                modifier = Modifier.testTag("collection-filter"),
                shape = RoundedCornerShape(10.dp),
                color = MaterialTheme.colorScheme.surfaceContainerLow.copy(alpha = .78f),
                border = androidx.compose.foundation.BorderStroke(
                    1.dp,
                    MaterialTheme.colorScheme.outlineVariant,
                ),
            ) {
                Row(
                    Modifier.height(44.dp).padding(start = 12.dp, end = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    Column(horizontalAlignment = Alignment.End) {
                        Text(
                            (selectedName ?: "All collections").uppercase(),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.primary,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            "$itemCount ${if (itemCount == 1) "edition" else "editions"}",
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Icon(Icons.Outlined.ArrowDropDown, null, Modifier.size(18.dp))
                }
            }
            DropdownMenu(expanded = menuExpanded, onDismissRequest = { menuExpanded = false }) {
                DropdownMenuItem(
                    text = { Text("All collections") },
                    trailingIcon = { Text(allCount.toString()) },
                    onClick = {
                        menuExpanded = false
                        onCollectionSelected(null)
                    },
                )
                collections.forEach { collection ->
                    DropdownMenuItem(
                        text = { Text(collection.name) },
                        trailingIcon = { Text(collection.items.size.toString()) },
                        onClick = {
                            menuExpanded = false
                            onCollectionSelected(collection.id)
                        },
                    )
                }
            }
        }
    }
}

@Composable
private fun ImmersiveSpineShelf(
    items: List<MediaItem>,
    selectedId: String,
    onSelectionSettled: (String) -> Unit,
    onOpen: (MediaItem) -> Unit,
    onDownload: (MediaItem) -> Unit,
    onDetails: (MediaItem) -> Unit,
    scale: Float,
    stageHeight: Dp,
    horizontalMargin: Dp,
) {
    BoxWithConstraints(Modifier.fillMaxWidth().height(stageHeight + 18.dp)) {
        val shelfState = rememberLazyListState()
        val shelfFocusRequester = remember { FocusRequester() }
        val taps = remember { ShelfTaps() }
        val density = LocalDensity.current
        val first = items.first()
        val last = items.last()
        val firstHeight = spineObjectHeight(first, 210.dp * scale)
        val lastHeight = spineObjectHeight(last, 210.dp * scale)
        val firstExpandedWidth = firstHeight * coverRatio(first) * IMMERSIVE_SELECTED_SCALE
        val lastExpandedWidth = lastHeight * coverRatio(last) * IMMERSIVE_SELECTED_SCALE
        val startPadding = ((maxWidth - firstExpandedWidth) / 2).coerceAtLeast(horizontalMargin)
        val endPadding = ((maxWidth - lastExpandedWidth) / 2).coerceAtLeast(horizontalMargin)

        LaunchedEffect(shelfFocusRequester) {
            shelfFocusRequester.requestFocus()
        }

        // Keep the original cursor, flip, lift, and spring motion. Nearby cursor
        // steps use one short cancelable glide instead of a full queued row
        // animation. Keep correcting against live layout geometry while adjacent
        // package widths settle, or transitions between dissimilar cases can shake.
        LaunchedEffect(selectedId, items, maxWidth, scale, density) {
            val index = items.indexOfFirst { it.id == selectedId }
            if (index < 0) return@LaunchedEffect
            val item = items[index]
            val height = spineObjectHeight(item, 210.dp * scale)
            val expandedWidth = height * coverRatio(item) * IMMERSIVE_SELECTED_SCALE
            val centeredStart = ((maxWidth - expandedWidth) / 2).coerceAtLeast(horizontalMargin)
            val expandedWidthPx = with(density) { expandedWidth.toPx() }
            var visible = shelfState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
            if (visible == null) {
                shelfState.scrollToItem(index, scrollOffset = -with(density) { centeredStart.roundToPx() })
                withFrameNanos { }
                visible = shelfState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
            }
            val initialInfo = visible ?: return@LaunchedEffect
            val initialViewportCenter =
                (shelfState.layoutInfo.viewportStartOffset + shelfState.layoutInfo.viewportEndOffset) / 2f
            val initialCoverCenter = initialInfo.offset + expandedWidthPx / 2f
            val startNanos = withFrameNanos { it }
            val settleNanos = 500_000_000L
            val glideNanos = 90_000_000f
            var elapsedNanos = 0L
            while (elapsedNanos < settleNanos) {
                val frameNanos = withFrameNanos { it }
                elapsedNanos = frameNanos - startNanos
                val glideProgress = LinearOutSlowInEasing.transform((elapsedNanos / glideNanos).coerceIn(0f, 1f))
                val desiredCenter = initialCoverCenter +
                    (initialViewportCenter - initialCoverCenter) * glideProgress
                val info = shelfState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
                    ?: break
                val currentCoverCenter = info.offset + expandedWidthPx / 2f
                shelfState.scrollBy(currentCoverCenter - desiredCenter)
            }
            shelfState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }?.let { info ->
                val viewportCenter =
                    (shelfState.layoutInfo.viewportStartOffset + shelfState.layoutInfo.viewportEndOffset) / 2f
                shelfState.scrollBy(info.offset + expandedWidthPx / 2f - viewportCenter)
            }
        }

        ShelfPlank(
            Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                .offset(y = -2.dp),
        )
        LazyRow(
            modifier = Modifier.fillMaxSize().testTag("immersive-spine-shelf")
                .recordTouches(taps)
                .spineCursorDrag(items, selectedId, shelfState) { onSelectionSettled(it) }
                .focusRequester(shelfFocusRequester)
                .onPreviewKeyEvent { event ->
                    if (event.nativeKeyEvent.action != AndroidKeyEvent.ACTION_DOWN) {
                        false
                    } else {
                        val current = items.indexOfFirst { it.id == selectedId }.coerceAtLeast(0)
                        val delta = when (event.nativeKeyEvent.keyCode) {
                            AndroidKeyEvent.KEYCODE_DPAD_LEFT,
                            AndroidKeyEvent.KEYCODE_BUTTON_L1 -> -1
                            AndroidKeyEvent.KEYCODE_DPAD_RIGHT,
                            AndroidKeyEvent.KEYCODE_BUTTON_R1 -> 1
                            else -> 0
                        }
                        when {
                            delta != 0 -> {
                                val target = (current + delta).coerceIn(items.indices)
                                if (target != current) onSelectionSettled(items[target].id)
                                true
                            }
                            event.nativeKeyEvent.keyCode == AndroidKeyEvent.KEYCODE_BUTTON_A ||
                                event.nativeKeyEvent.keyCode == AndroidKeyEvent.KEYCODE_DPAD_CENTER -> {
                                // Confirm does what a tap on the selected item does: the filled button.
                                val item = items[current]
                                runShelfPrimary(item, onOpen, onDownload, onDetails)
                                true
                            }
                            else -> false
                        }
                    }
                }
                .focusable(),
            state = shelfState,
            userScrollEnabled = false,
            contentPadding = PaddingValues(start = startPadding, end = endPadding, bottom = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(ShelfLayout.gap),
            verticalAlignment = Alignment.Bottom,
        ) {
            items(items, key = { it.id }) { item ->
                val height = spineObjectHeight(item, 210.dp * scale)
                val revealed = item.id == selectedId
                InteractiveSpineCard(
                    item = item,
                    revealed = revealed,
                    collapsedWidth = spineObjectWidth(item, 0.dp, height),
                    height = height,
                    // The tap rule: the first tap selects, a tap on the selected cover starts it.
                    onClick = {
                        taps.tap(item, revealed, { onSelectionSettled(item.id) }) { runShelfPrimary(it, onOpen, onDownload, onDetails) }
                    },
                    modifier = Modifier.focusProperties { canFocus = false },
                    revealedActionDescription = shelfSelectedActionDescription(item),
                    revealedScale = IMMERSIVE_SELECTED_SCALE,
                )
            }
        }
    }
}

@Composable
private fun ImmersiveShelfEmpty(refreshing: Boolean) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (refreshing) CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 2.dp)
        Text(if (refreshing) "Opening your shelf…" else "Your shelf is empty", style = MaterialTheme.typography.titleLarge)
        if (!refreshing) Text("Use More to refresh, or Collections to browse.", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

internal fun allCollectionShelfItems(libraries: List<Library>, allItems: List<MediaItem>): List<MediaItem> {
    val editions = albumFirstItems(allItems)
    val byLibrary = editions.groupBy { it.libraryId }
    val known = libraries.flatMap { byLibrary[it.id].orEmpty() }
    val knownIds = libraries.mapTo(mutableSetOf()) { it.id }
    return known + editions.filter { it.libraryId !in knownIds }
}

internal fun immersiveShelfCanDownload(item: MediaItem): Boolean =
    item.kind == MediaKind.GAME && !item.isCached

internal fun immersiveShelfDownloadActive(item: MediaItem): Boolean = item.downloadState in setOf(
    DownloadState.QUEUED,
    DownloadState.DOWNLOADING,
    DownloadState.VERIFYING,
)

internal fun immersiveShelfCanOpen(item: MediaItem): Boolean = when (item.kind) {
    MediaKind.GAME -> item.isCached
    MediaKind.BOOK, MediaKind.UNKNOWN -> com.sblock.cloudshelf.feature.reader.ReaderLauncher.canRead(item)
    MediaKind.MOVIE -> false
    MediaKind.COMIC, MediaKind.ANIME, MediaKind.MUSIC, MediaKind.NOTEBOOK -> true
}
