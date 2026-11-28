package com.sblock.cloudshelf.ui.collection

import androidx.compose.material.icons.outlined.CloudDownload
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.ui.focus.focusRequester
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.List
import androidx.compose.material.icons.outlined.AutoStories
import androidx.compose.material.icons.outlined.CloudOff
import androidx.compose.material.icons.outlined.LibraryMusic
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.SportsEsports
import androidx.compose.material.icons.outlined.ViewModule
import androidx.compose.material.icons.outlined.ViewWeek
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.scrollBy
import androidx.compose.ui.semantics.scrollToIndex
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.data.local.ActivitySessionEntity
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.theme.CloudShelfLogo
import com.sblock.cloudshelf.ui.theme.CloudShelfTokens
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun CollectionsScreen(
    libraries: List<Library>,
    allItems: List<MediaItem>,
    activitySessions: List<ActivitySessionEntity>,
    refreshing: Boolean,
    error: String?,
    onRefresh: () -> Unit,
    onLibrary: (Library) -> Unit,
    onItem: (MediaItem) -> Unit,
) {
    var selectedKindName by rememberSaveable { mutableStateOf("") }
    var homeLayoutName by rememberSaveable { mutableStateOf(LibraryLayout.SPINES.name) }
    val selectedKind = MediaKind.entries.firstOrNull { it.name == selectedKindName }
    val homeLayout = LibraryLayout.entries.firstOrNull { it.name == homeLayoutName } ?: LibraryLayout.SPINES
    // Offline is a filter on this screen, not a screen of its own: the same shelves, holding only what is downloaded.
    var offlineOnly by rememberSaveable { mutableStateOf(false) }
    val shown = remember(allItems, offlineOnly) { if (offlineOnly) allItems.filter { it.isCached } else allItems }
    val sync = (LocalContext.current.applicationContext as com.sblock.cloudshelf.CloudShelfApplication).progressSync
    val syncMessage by sync.message.collectAsStateWithLifecycle()
    val grouped = remember(shown) { itemsByLibrary(shown) }
    val availableKinds = remember(shown) { shown.map { it.kind }.distinct() }
    val visibleGroups = remember(libraries, grouped, selectedKind) {
        libraries.map { it to grouped[it.id].orEmpty().filter { item -> selectedKind == null || item.kind == selectedKind } }
            .filter { it.second.isNotEmpty() }
    }
    val recent = rememberRecentlyOpenedShelf(shown, activitySessions, selectedKind)
    val recentlyAdded = remember(shown, selectedKind) { recentlyAddedShelfItems(shown.filter { selectedKind == null || it.kind == selectedKind }) }
    val selection = rememberShelfSelection()
    Box(
        Modifier.fillMaxSize()
            .background(Brush.verticalGradient(listOf(MaterialTheme.colorScheme.background, MaterialTheme.colorScheme.surfaceContainerLowest)))
            .background(Brush.radialGradient(listOf(MaterialTheme.colorScheme.primaryContainer.copy(.24f), Color.Transparent), center = Offset(180f, 170f), radius = 760f))
            .background(Brush.radialGradient(listOf(MaterialTheme.colorScheme.secondaryContainer.copy(.16f), Color.Transparent), center = Offset(900f, 1500f), radius = 900f)),
    ) {
        Scaffold(containerColor = Color.Transparent, topBar = { ArchiveTopBar(refreshing, onRefresh) }) { padding ->
            if (libraries.isEmpty() && allItems.isEmpty()) {
                EmptyCollection(error, refreshing, onRefresh, Modifier.padding(padding))
            } else ShelfSelectionHost(selection, shown, onItem, Modifier.padding(padding).fillMaxSize()) { primary, rowHeight ->
                LazyColumn(
                    Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(bottom = 12.dp + rowHeight),
                ) {
                    if (error != null) item(key = "connection-error") { OfflineBanner(error) }
                    // A cloud sync problem, or its request to be switched back on, would otherwise never be seen.
                    syncMessage?.let { message -> item(key = "sync-message") { OfflineBanner(message, "Cloud sync needs attention") } }
                    stickyHeader(key = "home-toolbar") {
                        HomeToolbar(
                            availableKinds,
                            selectedKind,
                            { selectedKindName = it?.name.orEmpty() },
                            homeLayout,
                            { homeLayoutName = it.name },
                            offlineOnly,
                            { offlineOnly = !offlineOnly },
                        )
                    }
                    if (offlineOnly) item(key = "offline-summary") {
                        val editions = albumFirstItems(shown).size
                        val bytes = shown.sumOf { item -> item.files.sumOf { it.size } }
                        Text(
                            if (editions == 0) "Nothing is downloaded yet. Download an item from its details screen to keep it on this device."
                            else "Available without a connection: $editions ${if (editions == 1) "edition" else "editions"} · ${formatBytes(bytes)}",
                            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                        )
                    }
                    if (recent.isNotEmpty()) {
                        item(key = "shelf-recent") {
                            CollectionShelf(
                                title = RECENT_SHELF_TITLE,
                                subtitle = recentShelfSubtitle(recent),
                                collection = recent,
                                layout = homeLayout,
                                selection = selection,
                                shelfKey = "recent",
                                onPrimary = primary,
                            )
                        }
                    }
                    if (recentlyAdded.isNotEmpty()) {
                        item(key = "shelf-recently-added") {
                            CollectionShelf(
                                title = RECENTLY_ADDED_SHELF_TITLE,
                                subtitle = recentlyAddedShelfSubtitle(recentlyAdded),
                                collection = recentlyAdded,
                                layout = homeLayout,
                                selection = selection,
                                shelfKey = "recently-added",
                                onPrimary = primary,
                            )
                        }
                    }
                    visibleGroups.forEach { (library, collection) ->
                        item(key = "shelf-${library.id}") {
                            CollectionShelf(
                                title = library.name,
                                subtitle = shelfSubtitle(library, collection),
                                collection = collection,
                                layout = homeLayout,
                                onAll = { onLibrary(library) },
                                selection = selection,
                                shelfKey = "library-${library.id}",
                                onPrimary = primary,
                            )
                        }
                    }
                    if (visibleGroups.isEmpty() && recent.isEmpty() && recentlyAdded.isEmpty()) item { if (!offlineOnly) NoResults(true, { selectedKindName = "" }) }
                }
            }
        }
    }
}

/**
 * Search across every collection: titles, series and creators. It opens from the bar's Search place on
 * any browse screen. An album or a series appears once, as on the shelves.
 */
@Composable
fun SearchScreen(allItems: List<MediaItem>, onItem: (MediaItem) -> Unit) {
    var search by rememberSaveable { mutableStateOf("") }
    val focus = remember { androidx.compose.ui.focus.FocusRequester() }
    LaunchedEffect(Unit) { if (search.isEmpty()) runCatching { focus.requestFocus() } }
    val results = remember(allItems, search) { if (search.isBlank()) emptyList() else albumFirstItems(allItems, search.trim()) }
    BoxWithConstraints(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))) {
        val compact = maxWidth < 600.dp
        val margin = if (compact) 16.dp else 28.dp
        Column(Modifier.fillMaxSize()) {
            SearchField(
                search, { search = it },
                Modifier.fillMaxWidth().padding(horizontal = margin, vertical = 12.dp).focusRequester(focus),
                "Search your library",
            )
            when {
                search.isBlank() -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text("Search titles, series and creators in every collection.", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(32.dp))
                }
                results.isEmpty() -> NoResults(true, { search = "" }, Modifier.weight(1f))
                else -> {
                    Text(
                        "${results.size} found", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(horizontal = margin).padding(bottom = 6.dp),
                    )
                    LazyColumn(
                        Modifier.widthIn(max = CloudShelfTokens.maxContentWidth).fillMaxWidth().weight(1f),
                        contentPadding = PaddingValues(start = margin, end = margin, top = 4.dp, bottom = 24.dp),
                        verticalArrangement = Arrangement.spacedBy(7.dp),
                    ) { items(results, key = { it.id }) { item -> MediaDetailRow(item, { onItem(item) }) } }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ArchiveTopBar(refreshing: Boolean, onRefresh: () -> Unit) {
    TopAppBar(
        title = {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                CloudShelfLogo(Modifier.size(31.dp))
                Text("CloudShelf", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Normal)
            }
        },
        actions = {
            Surface(shape = CircleShape, color = Color.Transparent, border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)) {
                IconButton(onClick = onRefresh, enabled = !refreshing, modifier = Modifier.size(42.dp)) {
                    if (refreshing) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 1.5.dp, color = MaterialTheme.colorScheme.secondary)
                    else Icon(Icons.Outlined.Refresh, "Refresh collection", Modifier.size(20.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        },
        colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent),
    )
}

@Composable
private fun KindChips(kinds: List<MediaKind>, selected: MediaKind?, onSelected: (MediaKind?) -> Unit) {
    LazyRow(
        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 5.dp),
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        item { ArchiveKindPill(null, selected == null) { onSelected(null) } }
        items(kinds, key = { it.name }) { kind -> ArchiveKindPill(kind, selected == kind) { onSelected(kind) } }
    }
}

@Composable
private fun ArchiveKindPill(kind: MediaKind?, selected: Boolean, onClick: () -> Unit) {
    val icon = when (kind) {
        MediaKind.GAME -> Icons.Outlined.SportsEsports
        MediaKind.MOVIE, MediaKind.ANIME -> Icons.Outlined.Movie
        MediaKind.MUSIC -> Icons.Outlined.LibraryMusic
        MediaKind.BOOK, MediaKind.COMIC -> Icons.Outlined.AutoStories
        else -> Icons.Outlined.ViewModule
    }
    Surface(
        onClick = onClick,
        shape = CircleShape,
        color = if (selected) MaterialTheme.colorScheme.primary.copy(alpha = .14f) else Color.Transparent,
        border = androidx.compose.foundation.BorderStroke(1.dp, if (selected) MaterialTheme.colorScheme.primary.copy(.88f) else MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.height(38.dp),
    ) {
        Row(Modifier.padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            Icon(icon, null, Modifier.size(16.dp), tint = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
            Text(kind?.let(::kindName) ?: "All", style = MaterialTheme.typography.labelLarge, color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun HomeToolbar(
    kinds: List<MediaKind>,
    selected: MediaKind?,
    onSelected: (MediaKind?) -> Unit,
    layout: LibraryLayout,
    onLayout: (LibraryLayout) -> Unit,
    offlineOnly: Boolean,
    onOffline: () -> Unit,
) {
    Surface(color = MaterialTheme.colorScheme.background.copy(alpha = .97f), shadowElevation = 2.dp) {
        LazyRow(
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 7.dp),
            horizontalArrangement = Arrangement.spacedBy(7.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            item { ArchiveKindPill(null, selected == null) { onSelected(null) } }
            items(kinds, key = { it.name }) { kind -> ArchiveKindPill(kind, selected == kind) { onSelected(kind) } }
            item { Box(Modifier.padding(horizontal = 3.dp).width(1.dp).height(24.dp).background(MaterialTheme.colorScheme.outlineVariant)) }
            item { ArchiveBrowsePill("Covers", Icons.Outlined.ViewModule, layout == LibraryLayout.COVERS, { onLayout(LibraryLayout.COVERS) }) }
            item { ArchiveBrowsePill("Spines", Icons.Outlined.ViewWeek, layout == LibraryLayout.SPINES, { onLayout(LibraryLayout.SPINES) }) }
            item { Box(Modifier.padding(horizontal = 3.dp).width(1.dp).height(24.dp).background(MaterialTheme.colorScheme.outlineVariant)) }
            item { ArchiveBrowsePill("Offline", Icons.Outlined.CloudDownload, offlineOnly, onOffline) }
        }
    }
}

@Composable
private fun LibraryIndexStrip(entries: List<LibraryIndexEntry>, onLibrary: (Library) -> Unit) {
    Column(Modifier.padding(top = 6.dp)) {
        Text("COLLECTIONS", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
        LazyRow(contentPadding = PaddingValues(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            items(entries, key = { it.library.id }) { entry ->
                LibraryIndexCard(entry, { onLibrary(entry.library) }, Modifier.width(286.dp))
            }
        }
    }
}

@Composable
internal fun CollectionShelf(
    title: String,
    subtitle: String,
    collection: List<MediaItem>,
    layout: LibraryLayout = LibraryLayout.COVERS,
    onAll: (() -> Unit)? = null,
    /** The screen's one selection; the action row for it sits at the foot of the screen. */
    selection: ShelfSelectionState,
    shelfKey: String = title,
    /** The selected item's filled button: what a tap on it, or confirm, does. */
    onPrimary: (MediaItem) -> Unit,
) {
    val selectedId = selection.selectedIn(shelfKey)
    val coverShelfState = rememberLazyListState()
    val coverShelfFling = rememberSnapFlingBehavior(coverShelfState)
    val spineShelfState = rememberLazyListState()
    val renderedSpines = remember(collection) { shelfSpineItems(collection) }
    val renderedCovers = remember(collection) { shelfCoverItems(collection) }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val availableWidth = maxWidth
        if (layout == LibraryLayout.SPINES) CenterRevealedSpine(selectedId, renderedSpines, spineShelfState, availableWidth)
        else CenterRevealedSpine(selectedId, renderedCovers, coverShelfState, availableWidth)
        val compact = availableWidth < 600.dp
        val margin = if (compact) 16.dp else if (availableWidth < 840.dp) 24.dp else 32.dp
        val cardWidth = if (compact) 64.dp else if (maxWidth < 840.dp) 78.dp else 86.dp
        val coverDensity = if (compact) ShelfCardDensity.COMPACT else ShelfCardDensity.REGULAR
        val coverStageHeight = if (compact) 104.dp else 144.dp
        val coverSelectionHeadroom = 10.dp
        val coverScale = remember(renderedCovers, cardWidth, coverStageHeight) {
            coverShelfScale(renderedCovers.map { shelfObjectWidth(it, cardWidth).value to coverRatio(it) }, coverStageHeight.value)
        }
        val coverWidth = { item: MediaItem -> shelfObjectWidth(item, cardWidth) * coverScale }
        val firstCoverWidth = renderedCovers.firstOrNull()?.let(coverWidth) ?: cardWidth
        val lastCoverWidth = renderedCovers.lastOrNull()?.let(coverWidth) ?: cardWidth
        val coverStartPadding = ((availableWidth - firstCoverWidth) / 2).coerceAtLeast(margin)
        val coverEndPadding = ((availableWidth - lastCoverWidth) / 2).coerceAtLeast(margin)
        val shelfScale = LocalShelfDpPerMm.current
        val spineStageHeight = ShelfLayout.stageHeight(renderedSpines, shelfScale)
        Column(Modifier.fillMaxWidth().padding(top = 4.dp)) {
            Row(Modifier.fillMaxWidth().padding(start = margin, end = margin - 4.dp, bottom = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(title, style = MaterialTheme.typography.headlineSmall, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                Text(subtitle, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelSmall, modifier = Modifier.padding(end = 6.dp))
                if (onAll != null) TextButton(onClick = onAll) { Text("VIEW ALL", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary) }
            }
            if (collection.isEmpty()) {
                Text("This collection has no editions.", color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(horizontal = margin, vertical = 18.dp))
            } else if (layout == LibraryLayout.SPINES) {
                Column(Modifier.fillMaxWidth()) {
                    Box(Modifier.fillMaxWidth().height(spineStageHeight + 14.dp)) {
                        ShelfPlank(Modifier.fillMaxWidth().offset(y = spineStageHeight))
                        LazyRow(
                            Modifier.fillMaxSize().testTag("spine-shelf").spineCursorDrag(renderedSpines, selectedId, spineShelfState) { selection.select(shelfKey, it) },
                            state = spineShelfState,
                            userScrollEnabled = false,
                            contentPadding = PaddingValues(start = margin, end = margin, bottom = 2.dp),
                            horizontalArrangement = Arrangement.spacedBy(ShelfLayout.gap),
                            verticalAlignment = Alignment.Bottom,
                        ) {
                            items(renderedSpines, key = { it.id }) { media ->
                                val spineHeight = spineObjectHeight(media, 210.dp * shelfScale)
                                val collapsedWidth = spineObjectWidth(media, 0.dp, spineHeight)
                                InteractiveSpineCard(
                                    item = media,
                                    revealed = selectedId == media.id,
                                    collapsedWidth = collapsedWidth,
                                    height = spineHeight,
                                    onClick = { selection.tap(shelfKey, media, onPrimary) },
                                    modifier = Modifier.shelfFocusSelects(
                                        onFocused = { selection.select(shelfKey, media.id) },
                                        onConfirm = { selection.tap(shelfKey, media, onPrimary) },
                                    ),
                                )
                            }
                        }
                    }
                }
            } else {
                val showsMusicMetadata = collection.any { it.kind == MediaKind.MUSIC }
                val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
                val coverMetadataHeight = if (showsMusicMetadata) {
                    (if (compact) 48.dp else 52.dp) * fontScale + 18.dp
                } else {
                    18.dp
                }
                Box(Modifier.fillMaxWidth().height(coverSelectionHeadroom + coverStageHeight + coverMetadataHeight)) {
                    ShelfPlank(Modifier.fillMaxWidth().offset(y = coverSelectionHeadroom + coverStageHeight))
                    LazyRow(
                        Modifier.fillMaxSize().testTag("cover-shelf"),
                        state = coverShelfState,
                        flingBehavior = coverShelfFling,
                        userScrollEnabled = true,
                        contentPadding = PaddingValues(start = coverStartPadding, top = coverSelectionHeadroom, end = coverEndPadding),
                        horizontalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 12.dp),
                    ) {
                        items(renderedCovers, key = { it.id }) { media ->
                            MediaShelfCard(
                                item = media,
                                onClick = { selection.tap(shelfKey, media, onPrimary) },
                                modifier = Modifier.width(coverWidth(media)),
                                density = coverDensity,
                                showTitle = media.kind == MediaKind.MUSIC,
                                selected = selectedId == media.id,
                                onFocused = { selection.select(shelfKey, media.id) },
                            )
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LibraryScreen(library: Library, items: List<MediaItem>, onBack: () -> Unit, onItem: (MediaItem) -> Unit) {
    var search by rememberSaveable { mutableStateOf("") }
    var offlineOnly by rememberSaveable { mutableStateOf(false) }
    val selection = rememberShelfSelection(library.id)
    var layoutName by rememberSaveable(library.id) { mutableStateOf(defaultLibraryLayout(library.kind).name) }
    val layout = LibraryLayout.entries.firstOrNull { it.name == layoutName } ?: LibraryLayout.COVERS
    val supportsSpines = supportsSpineLayout(items)
    val albumFirst = remember(items) { albumFirstItems(items) }
    val visible = remember(items, search, offlineOnly) { albumFirstItems(items, search, offlineOnly) }
    val spineShelfState = rememberLazyListState()
    Scaffold(topBar = {
        TopAppBar(
            title = { Column { Text(library.name, style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis); Text(kindName(library.kind).uppercase(), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary) } },
            navigationIcon = { IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back") } },
            colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        )
    }) { padding ->
        ShelfSelectionHost(selection, visible, onItem, Modifier.padding(padding).fillMaxSize()) { primary, rowHeight ->
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val availableWidth = maxWidth
            val revealedSpineId = selection.selectedIn(LIBRARY_SHELF)
            CenterRevealedSpine(revealedSpineId, visible, spineShelfState, availableWidth)
            val compact = availableWidth < 600.dp
            val margin = if (compact) 16.dp else if (availableWidth < 840.dp) 24.dp else 32.dp
            val coverCell = if (compact) 104.dp else if (availableWidth < 840.dp) 128.dp else 140.dp
            val spineVerticalScroll = rememberScrollState()
            val shelfScale = LocalShelfDpPerMm.current
            Column(Modifier.fillMaxSize().then(if (layout == LibraryLayout.SPINES) Modifier.verticalScroll(spineVerticalScroll) else Modifier)) {
                Row(Modifier.fillMaxWidth().padding(start = margin, end = margin, top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    val noun = if (library.kind == MediaKind.MUSIC) "albums" else "editions"
                    Text("${visible.size} of ${albumFirst.size} $noun", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                SearchField(search, { search = it }, Modifier.fillMaxWidth().padding(horizontal = margin, vertical = 8.dp))
                BrowseChips(offlineOnly, { offlineOnly = !offlineOnly }, supportsSpines, layout, { layoutName = it.name }, Modifier.padding(start = margin, end = margin, bottom = 8.dp))
                if (visible.isEmpty()) NoResults(search.isNotBlank() || offlineOnly, { search = ""; offlineOnly = false }, Modifier.weight(1f))
                else when (layout) {
                    LibraryLayout.COVERS -> LazyVerticalGrid(
                        columns = GridCells.Adaptive(coverCell),
                        modifier = Modifier.widthIn(max = CloudShelfTokens.maxContentWidth).fillMaxWidth().fillMaxHeight(),
                        contentPadding = PaddingValues(start = margin, end = margin, top = 6.dp, bottom = 32.dp + rowHeight),
                        horizontalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 14.dp),
                        verticalArrangement = Arrangement.spacedBy(18.dp),
                    ) {
                        items(visible, key = { it.id }) { item ->
                            MediaCard(
                                item, { selection.tap(LIBRARY_SHELF, item, primary) }, showKind = true,
                                selected = selection.isSelected(LIBRARY_SHELF, item),
                                onFocused = { selection.select(LIBRARY_SHELF, item.id) },
                            )
                        }
                    }
                    LibraryLayout.SPINES -> Column(
                        Modifier.widthIn(max = 820.dp).fillMaxWidth(),
                    ) {
                        Box(Modifier.fillMaxWidth().height(ShelfLayout.stageHeight(visible, shelfScale) + 14.dp)) {
                            ShelfPlank(Modifier.align(Alignment.BottomCenter).fillMaxWidth())
                            LazyRow(
                                Modifier.fillMaxSize().testTag("spine-shelf").spineCursorDrag(visible, revealedSpineId, spineShelfState) { selection.select(LIBRARY_SHELF, it) },
                                state = spineShelfState,
                                userScrollEnabled = false,
                                contentPadding = PaddingValues(start = margin, end = margin, bottom = 2.dp),
                                horizontalArrangement = Arrangement.spacedBy(ShelfLayout.gap),
                                verticalAlignment = Alignment.Bottom,
                            ) {
                                items(visible, key = { it.id }) { item ->
                                    val spineHeight = spineObjectHeight(item, 210.dp * shelfScale)
                                    val spineWidth = spineObjectWidth(item, 0.dp, spineHeight)
                                    InteractiveSpineCard(
                                        item = item,
                                        revealed = revealedSpineId == item.id,
                                        collapsedWidth = spineWidth,
                                        height = spineHeight,
                                        onClick = { selection.tap(LIBRARY_SHELF, item, primary) },
                                        modifier = Modifier.shelfFocusSelects(
                                            onFocused = { selection.select(LIBRARY_SHELF, item.id) },
                                            onConfirm = { selection.tap(LIBRARY_SHELF, item, primary) },
                                        ),
                                    )
                                }
                            }
                        }
                        Spacer(Modifier.height(rowHeight))
                    }
                    LibraryLayout.DETAILS -> LazyColumn(
                        Modifier.widthIn(max = CloudShelfTokens.maxContentWidth).fillMaxWidth().fillMaxHeight(),
                        contentPadding = PaddingValues(start = margin, end = margin, top = 4.dp, bottom = 32.dp + rowHeight),
                        verticalArrangement = Arrangement.spacedBy(7.dp),
                    ) { items(visible, key = { it.id }) { item -> MediaDetailRow(item, { onItem(item) }) } }
                }
            }
        }
        }
    }
}

/** The library screen has one shelf or grid, so its selection needs no shelf name. */
private const val LIBRARY_SHELF = "library"

@Composable
private fun CenterRevealedSpine(
    selectedId: String,
    items: List<MediaItem>,
    shelfState: LazyListState,
    viewportWidth: Dp,
) {
    // The first and last objects naturally stop at the row padding. Every
    // interior selection follows the viewport center while its cover unfolds.
    LaunchedEffect(selectedId, items, viewportWidth) {
        val index = items.indexOfFirst { it.id == selectedId }
        if (index < 0) return@LaunchedEffect
        var visible = shelfState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
        if (visible == null) {
            shelfState.scrollToItem(index)
            withFrameNanos { }
            visible = shelfState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
        }
        val initialInfo = visible ?: return@LaunchedEffect
        val viewportCenter =
            (shelfState.layoutInfo.viewportStartOffset + shelfState.layoutInfo.viewportEndOffset) / 2f
        val initialCenter = initialInfo.offset + initialInfo.size / 2f
        val startNanos = withFrameNanos { it }
        val settleNanos = 500_000_000L
        val glideNanos = 90_000_000f
        var elapsedNanos = 0L
        while (elapsedNanos < settleNanos) {
            elapsedNanos = withFrameNanos { it } - startNanos
            val progress = LinearOutSlowInEasing.transform((elapsedNanos / glideNanos).coerceIn(0f, 1f))
            val desiredCenter = initialCenter + (viewportCenter - initialCenter) * progress
            val info = shelfState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
                ?: break
            shelfState.scrollBy(info.offset + info.size / 2f - desiredCenter)
        }
        shelfState.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }?.let { info ->
            shelfState.scrollBy(info.offset + info.size / 2f - viewportCenter)
        }
    }
}

@Composable
internal fun Modifier.spineCursorDrag(
    items: List<MediaItem>,
    selectedId: String,
    shelfState: LazyListState,
    onSelectionSettled: ((String) -> Unit)? = null,
    onSelected: (String) -> Unit,
): Modifier {
    if (items.isEmpty()) return this
    val scope = rememberCoroutineScope()
    val latestSelectedId by rememberUpdatedState(selectedId)
    val latestOnSelected by rememberUpdatedState(onSelected)
    val latestOnSelectionSettled by rememberUpdatedState(onSelectionSettled)
    val step = with(LocalDensity.current) { 30.dp.toPx() }
    // The drag is an edition cursor, not a competing native fling. Keep an explicit
    // scroll action so accessibility can still reach off-screen editions.
    return semantics {
        scrollToIndex { index ->
            if (index !in items.indices) false else {
                scope.launch { shelfState.scrollToItem(index) }
                true
            }
        }
        scrollBy { x, _ ->
            scope.launch { shelfState.animateScrollBy(x) }
            true
        }
    }.pointerInput(items, step) {
        var distance = 0f
        var cursor = -1
        detectHorizontalDragGestures(
            onDragStart = {
                distance = 0f
                cursor = items.indexOfFirst { item -> item.id == latestSelectedId }
            },
            onDragEnd = { cursor.takeIf { it in items.indices }?.let { latestOnSelectionSettled?.invoke(items[it].id) } },
            onDragCancel = { cursor.takeIf { it in items.indices }?.let { latestOnSelectionSettled?.invoke(items[it].id) } },
            onHorizontalDrag = { change, amount ->
                change.consume()
                distance += amount
                while (distance <= -step) {
                    cursor = if (cursor < 0) 0 else (cursor + 1).coerceAtMost(items.lastIndex)
                    latestOnSelected(items[cursor].id)
                    distance += step
                }
                while (distance >= step) {
                    cursor = if (cursor < 0) 0 else (cursor - 1).coerceAtLeast(0)
                    latestOnSelected(items[cursor].id)
                    distance -= step
                }
            },
        )
    }
}

@Composable
private fun SearchField(value: String, onValueChange: (String) -> Unit, modifier: Modifier, placeholder: String = "Search titles, series, creators…") {
    OutlinedTextField(value, onValueChange, placeholder = { Text(placeholder) }, leadingIcon = { Icon(Icons.Outlined.Search, null) }, singleLine = true, shape = RoundedCornerShape(10.dp), modifier = modifier)
}

@Composable
private fun BrowseChips(offlineOnly: Boolean, toggleOffline: () -> Unit, supportsSpines: Boolean, layout: LibraryLayout, onLayout: (LibraryLayout) -> Unit, modifier: Modifier = Modifier) {
    LazyRow(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        item { ArchiveBrowsePill("Offline only", Icons.Outlined.CloudOff, offlineOnly, toggleOffline, iconOnly = true) }
        item { ArchiveBrowsePill("Covers", Icons.Outlined.ViewModule, layout == LibraryLayout.COVERS, { onLayout(LibraryLayout.COVERS) }) }
        if (supportsSpines) item { ArchiveBrowsePill("Spines", Icons.Outlined.ViewWeek, layout == LibraryLayout.SPINES, { onLayout(LibraryLayout.SPINES) }) }
        item { ArchiveBrowsePill("Details", Icons.AutoMirrored.Outlined.List, layout == LibraryLayout.DETAILS, { onLayout(LibraryLayout.DETAILS) }) }
    }
}

@Composable
private fun ArchiveBrowsePill(label: String, icon: ImageVector, selected: Boolean, onClick: () -> Unit, iconOnly: Boolean = false) {
    Surface(
        onClick = onClick,
        shape = CircleShape,
        color = if (selected) MaterialTheme.colorScheme.primary.copy(.15f) else Color.Transparent,
        border = androidx.compose.foundation.BorderStroke(1.dp, if (selected) MaterialTheme.colorScheme.primary.copy(.82f) else MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.height(38.dp),
    ) {
        Row(Modifier.padding(horizontal = if (iconOnly) 11.dp else 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(icon, if (iconOnly) label else null, Modifier.size(16.dp), tint = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
            if (!iconOnly) Text(label, style = MaterialTheme.typography.labelLarge, color = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun OfflineBanner(error: String, title: String = "Catalog connection unavailable") {
    Surface(color = MaterialTheme.colorScheme.secondaryContainer, contentColor = MaterialTheme.colorScheme.onSecondaryContainer, shape = RoundedCornerShape(10.dp), modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Icon(Icons.Outlined.CloudOff, null, Modifier.size(20.dp)); Column { Text(title, style = MaterialTheme.typography.labelLarge); Text(error, style = MaterialTheme.typography.bodySmall, maxLines = 2) }
        }
    }
}

@Composable
private fun NoResults(hasFilters: Boolean, onClear: () -> Unit, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(32.dp).widthIn(max = 360.dp)) {
            Icon(Icons.Outlined.Search, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Text("No matches", style = MaterialTheme.typography.headlineSmall)
            Text("Nothing matches the current filters.", color = MaterialTheme.colorScheme.onSurfaceVariant)
            if (hasFilters) TextButton(onClick = onClear) { Text("Clear filters") }
        }
    }
}

@Composable
private fun OfflineEmpty() {
    Column(Modifier.fillMaxWidth().padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Icon(Icons.Outlined.CloudOff, null, tint = MaterialTheme.colorScheme.tertiary)
        Text("No offline editions", style = MaterialTheme.typography.headlineSmall)
        Text("Downloaded editions will appear here.", color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun EmptyCollection(error: String?, refreshing: Boolean, onRefresh: () -> Unit, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp), modifier = Modifier.padding(32.dp).widthIn(max = 380.dp)) {
            if (refreshing) { CircularProgressIndicator(color = MaterialTheme.colorScheme.secondary); Text("Opening your archive…", style = MaterialTheme.typography.headlineSmall) }
            else if (error != null) { Icon(Icons.Outlined.CloudOff, null, tint = MaterialTheme.colorScheme.error); Text("Your archive is unavailable", style = MaterialTheme.typography.headlineSmall); Text(error, color = MaterialTheme.colorScheme.onSurfaceVariant); Button(onClick = onRefresh) { Text("Try again") } }
            else { Icon(Icons.Outlined.AutoStories, null, tint = MaterialTheme.colorScheme.primary); Text("Your archive is ready", style = MaterialTheme.typography.headlineSmall); Text("Collections from your CloudShelf server will appear here.", color = MaterialTheme.colorScheme.onSurfaceVariant); Button(onClick = onRefresh) { Text("Refresh") } }
        }
    }
}

private fun shelfSubtitle(library: Library, collection: List<MediaItem>): String {
    val noun = if (library.kind == MediaKind.MUSIC) "album" else "piece"
    val count = "${collection.size} ${if (collection.size == 1) noun else "${noun}s"}"
    val series = collection.mapNotNull { (it.details as? MediaDetails.Comic)?.series }.distinct().size
    return if (library.kind == MediaKind.COMIC && series > 0) "$count · $series series" else count
}

private fun formatBytes(bytes: Long): String = when {
    bytes >= 1_073_741_824 -> "%.1f GB".format(bytes / 1_073_741_824.0)
    bytes >= 1_048_576 -> "%.1f MB".format(bytes / 1_048_576.0)
    bytes >= 1024 -> "%.1f KB".format(bytes / 1024.0)
    else -> "$bytes B"
}
