package com.sblock.cloudshelf

import com.sblock.cloudshelf.ui.theme.applySavedWindowTheme
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.outlined.CloudDownload
import androidx.compose.material.icons.outlined.Dns
import androidx.compose.material.icons.outlined.CollectionsBookmark
import androidx.compose.material.icons.automirrored.outlined.QueueMusic
import androidx.compose.material.icons.outlined.Palette
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.ScreenRotation
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.ui.graphics.Color
import androidx.compose.material.icons.outlined.QueryStats
import androidx.compose.material.icons.outlined.SearchOff
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.lifecycleScope
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.data.CatalogRepository
import com.sblock.cloudshelf.data.local.ActivitySessionEntity
import com.sblock.cloudshelf.data.MusicState
import com.sblock.cloudshelf.data.MusicStateRepository
import com.sblock.cloudshelf.data.download.GameDownloadWorker
import com.sblock.cloudshelf.data.download.GameStorage
import com.sblock.cloudshelf.feature.activity.ActivityEditorScreen
import com.sblock.cloudshelf.feature.activity.ActivityOverviewScreen
import com.sblock.cloudshelf.feature.activity.ActivityTimerService
import com.sblock.cloudshelf.feature.activity.ActivityTimerStrip
import com.sblock.cloudshelf.feature.activity.ItemActivityScreen
import com.sblock.cloudshelf.feature.books.BookDetailScreen
import com.sblock.cloudshelf.feature.comics.ComicDetailScreen
import com.sblock.cloudshelf.feature.games.GameActions
import com.sblock.cloudshelf.feature.games.GameDetailScreen
import com.sblock.cloudshelf.feature.movies.MovieDetailScreen
import com.sblock.cloudshelf.feature.music.MusicDetailScreen
import com.sblock.cloudshelf.feature.music.MusicMiniPlayer
import com.sblock.cloudshelf.feature.music.MusicPlayerService
import com.sblock.cloudshelf.feature.music.MusicHomeScreen
import com.sblock.cloudshelf.feature.music.ArtistScreen
import com.sblock.cloudshelf.feature.music.PlaylistScreen
import com.sblock.cloudshelf.feature.music.FAVORITES_PLAYLIST_ID
import com.sblock.cloudshelf.feature.music.musicArtists
import com.sblock.cloudshelf.feature.music.orderedAlbumTracks
import com.sblock.cloudshelf.feature.music.NowPlayingScreen
import com.sblock.cloudshelf.feature.notebooks.NotebookDetailScreen
import com.sblock.cloudshelf.feature.video.AnimeDetailScreen
import com.sblock.cloudshelf.ui.artwork.ArtworkRetryScope
import com.sblock.cloudshelf.ui.collection.CollectionsScreen
import com.sblock.cloudshelf.ui.collection.albumFirstItems
import com.sblock.cloudshelf.ui.collection.ImmersiveShelfScreen
import com.sblock.cloudshelf.ui.collection.LibraryScreen
import com.sblock.cloudshelf.ui.collection.TopLevelDestination
import com.sblock.cloudshelf.ui.collection.immersiveShelfCanOpen
import com.sblock.cloudshelf.ui.collection.relatedItems
import com.sblock.cloudshelf.ui.theme.AppThemePicker
import com.sblock.cloudshelf.ui.theme.AppThemeSetting
import com.sblock.cloudshelf.ui.theme.AppThemeStore
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import com.sblock.cloudshelf.ui.theme.ThemedEdgeToEdge
import com.sblock.cloudshelf.widget.EXTRA_WIDGET_ITEM_ID
import com.sblock.cloudshelf.widget.RecentlyOpenedStore
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private lateinit var repository: CatalogRepository
    private var widgetItemId by mutableStateOf<String?>(null)
    /** Counts requests from other screens (a reader, the video player) to return to the shelf. */
    private var shelfRequests by mutableStateOf(0)

    override fun onCreate(savedInstanceState: Bundle?) {
        // The saved theme from the window's first frame: no flash of Android's colours on a cold start.
        applySavedWindowTheme()
        super.onCreate(savedInstanceState)
        // First run: nothing to show until the app knows its server and token.
        if (needsServerSetup(this)) {
            startActivity(ServerSetupActivity.intent(this))
            finish()
            return
        }
        enableEdgeToEdge()
        repository = (application as CloudShelfApplication).repository
        widgetItemId = intent.getStringExtra(EXTRA_WIDGET_ITEM_ID)
        DisplayRotationPreferences.apply(this)
        setContent {
            CloudShelfTheme {
                ThemedEdgeToEdge()
                ArtworkRetryScope {
                    Surface(Modifier.fillMaxSize()) {
                        CloudShelfApp(repository, widgetItemId, shelfRequests) { handled ->
                            if (widgetItemId == handled) widgetItemId = null
                        }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.getBooleanExtra(com.sblock.cloudshelf.ui.chrome.EXTRA_SHOW_SHELF, false)) shelfRequests++
        widgetItemId = intent.getStringExtra(EXTRA_WIDGET_ITEM_ID)
    }

    override fun onStart() {
        super.onStart()
        ActivityTimerService.restore(this)
    }

    override fun onResume() {
        super.onResume()
        if (!::repository.isInitialized) return
        lifecycleScope.launch {
            runCatching { repository.refresh() }
            runCatching { (application as CloudShelfApplication).activityRepository.refresh() }
        }
        val progressSync = (application as CloudShelfApplication).progressSync
        progressSync.schedule()
        // The scheduled worker backs off for up to five hours after a run of failures, such as days
        // with the VPN off. Sync now as well, so a book opened next knows the other devices' places.
        lifecycleScope.launch { runCatching { progressSync.refresh() } }
    }
}

@Composable
private fun CloudShelfApp(
    repository: CatalogRepository,
    widgetItemId: String?,
    shelfRequests: Int,
    onWidgetItemHandled: (String) -> Unit,
) {
    val context = LocalContext.current
    val application = context.applicationContext as CloudShelfApplication
    val musicStateRepository = application.musicStateRepository
    val videoStateRepository = application.videoStateRepository
    val nav = rememberNavController()
    val libraries by repository.libraries.collectAsStateWithLifecycle(initialValue = emptyList())
    val allItems by repository.allItems.collectAsStateWithLifecycle(initialValue = emptyList())
    val musicState by musicStateRepository.state.collectAsStateWithLifecycle(initialValue = MusicState())
    val videoState by videoStateRepository.state.collectAsStateWithLifecycle(initialValue = emptyList())
    val activitySessions by application.activityRepository.sessions.collectAsStateWithLifecycle(initialValue = emptyList())
    val activityTimer by ActivityTimerService.state.collectAsStateWithLifecycle()
    val musicPlayer = application.musicPlayer
    LaunchedEffect(Unit) { musicPlayer.connect() }
    var refreshing by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    var pendingStorageDownload by remember { mutableStateOf<String?>(null) }
    val storagePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) runCatching { GameStorage(context).persistTree(uri) }
            .onSuccess {
                Toast.makeText(context, "Game storage ready", Toast.LENGTH_SHORT).show()
                pendingStorageDownload?.let { GameDownloadWorker.enqueue(context, it) }
            }
            .onFailure { Toast.makeText(context, it.message ?: "Could not use folder", Toast.LENGTH_LONG).show() }
        pendingStorageDownload = null
    }
    val refresh: () -> Unit = {
        scope.launch {
            refreshing = true
            error = null
            runCatching { repository.refresh(); musicStateRepository.refresh(); videoStateRepository.refresh(); application.activityRepository.refresh() }.onFailure { error = it.message ?: "Could not reach CloudShelf" }
            refreshing = false
        }
        Unit
    }
    LaunchedEffect(Unit) { refresh() }
    val currentRoute = nav.currentBackStackEntryAsState().value?.destination?.route
    val topLevel = TopLevelDestination.entries.firstOrNull { it.route == currentRoute }
    // What is open above the bar: nothing, the Display panel or the More list.
    var panel by remember { mutableStateOf<AppPanel?>(null) }
    LaunchedEffect(currentRoute) { panel = null }
    LaunchedEffect(shelfRequests) { if (shelfRequests > 0) nav.popBackStack("shelf", inclusive = false) }
    androidx.activity.compose.BackHandler(enabled = panel != null) { panel = null }
    var queueRequests by remember { mutableStateOf(0) }
    androidx.compose.material3.Scaffold(
        contentWindowInsets = WindowInsets(0, 0, 0, 0),
        snackbarHost = { SnackbarHost(snackbar, Modifier.windowInsetsPadding(WindowInsets.safeDrawing)) },
        bottomBar = {
            Column {
                activityTimer?.let { ActivityTimerStrip(it) }
                if (currentRoute != "now-playing") {
                    MusicMiniPlayer(player = musicPlayer, onOpen = { nav.navigate("now-playing") })
                }
                // The same bar on every screen. Its second place is the screen's own list.
                com.sblock.cloudshelf.ui.chrome.ShelfBar(
                    onShelf = { panel = null; nav.popBackStack("shelf", inclusive = false) },
                    // Only one place is lit: an open panel takes the light from the screen behind it.
                    onShelfScreen = panel == null && currentRoute == "shelf",
                    place = if (currentRoute == "now-playing") {
                        com.sblock.cloudshelf.ui.chrome.BarAction("Queue", Icons.AutoMirrored.Outlined.QueueMusic) { panel = null; queueRequests++ }
                    } else {
                        com.sblock.cloudshelf.ui.chrome.BarAction(
                            "Collections", Icons.Outlined.CollectionsBookmark,
                            selected = panel == null && (topLevel == TopLevelDestination.COLLECTIONS || currentRoute?.startsWith("library/") == true),
                        ) { panel = null; nav.navigateTopLevel(TopLevelDestination.COLLECTIONS) }
                    },
                    onSearch = { panel = null; nav.navigate("search") { launchSingleTop = true } },
                    searchSelected = panel == null && currentRoute == "search",
                    // While browsing, the fourth place is Activity: these screens have almost nothing to set.
                    fourth = com.sblock.cloudshelf.ui.chrome.BarAction(
                        "Activity", Icons.Outlined.QueryStats,
                        selected = panel == null && (topLevel == TopLevelDestination.ACTIVITY || currentRoute?.startsWith("activity/") == true),
                    ) { panel = null; nav.navigateTopLevel(TopLevelDestination.ACTIVITY) },
                    onMore = { panel = if (panel == AppPanel.MORE) null else AppPanel.MORE },
                    moreSelected = panel == AppPanel.MORE,
                )
            }
        },
    ) { contentPadding ->
        Box(Modifier.fillMaxSize().padding(contentPadding)) {
        CloudShelfNavHost(
            nav = nav,
            modifier = Modifier.fillMaxSize(),
            queueRequests = queueRequests,
            libraries = libraries,
            allItems = allItems,
            musicState = musicState,
            musicStateRepository = musicStateRepository,
            videoState = videoState,
            activitySessions = activitySessions,
            widgetItemId = widgetItemId,
            onWidgetItemHandled = onWidgetItemHandled,
            refreshing = refreshing,
            error = error,
            onRefresh = refresh,
            chooseStorage = { itemId, downloadAfterSelection ->
                pendingStorageDownload = itemId.takeIf { downloadAfterSelection }
                storagePicker.launch(null)
            },
            onMessage = { scope.launch { snackbar.showSnackbar(it) } },
        )
        panel?.let { open ->
            com.sblock.cloudshelf.ui.chrome.BarScrim({ panel = null }, Modifier.fillMaxSize().background(Color.Black.copy(alpha = .32f)))
            Box(Modifier.align(Alignment.BottomCenter)) {
                when (open) {
                    AppPanel.MORE -> com.sblock.cloudshelf.ui.chrome.BarPanel("More") { AppMorePanel(refreshing) { panel = null; refresh() } }
                }
            }
        }
        }
    }
}

@Composable
private fun CloudShelfNavHost(
    nav: NavHostController,
    modifier: Modifier,
    queueRequests: Int,
    libraries: List<com.sblock.cloudshelf.core.model.Library>,
    allItems: List<com.sblock.cloudshelf.core.model.MediaItem>,
    musicState: MusicState,
    musicStateRepository: MusicStateRepository,
    videoState: List<com.sblock.cloudshelf.data.local.VideoWatchStateEntity>,
    activitySessions: List<ActivitySessionEntity>,
    widgetItemId: String?,
    onWidgetItemHandled: (String) -> Unit,
    refreshing: Boolean,
    error: String?,
    onRefresh: () -> Unit,
    chooseStorage: (String, Boolean) -> Unit,
    onMessage: (String) -> Unit,
) {
    val context = LocalContext.current
    val musicScope = rememberCoroutineScope()
    fun updateMusic(block: suspend MusicStateRepository.() -> Unit) {
        musicScope.launch { runCatching { musicStateRepository.block() }.onFailure { onMessage(it.message ?: "Music state could not be updated") } }
    }
    val gameActions = remember { GameActions(context.applicationContext) }
    val playGame = com.sblock.cloudshelf.feature.games.rememberGamePlay(onMessage)
    fun downloadFromShelf(item: com.sblock.cloudshelf.core.model.MediaItem) {
        if (item.kind != MediaKind.GAME || item.isCached) return
        if (GameStorage(context).treeUri == null) chooseStorage(item.id, true)
        else gameActions.download(item.id)
    }
    fun openFromShelf(item: com.sblock.cloudshelf.core.model.MediaItem) {
        if (!immersiveShelfCanOpen(item)) {
            onMessage("Open More details for available actions")
            return
        }
        when (item.kind) {
            MediaKind.GAME -> playGame(item)
            // Comics and books, EPUB or PDF, all open through the one reader launcher.
            MediaKind.COMIC, MediaKind.BOOK, MediaKind.UNKNOWN -> {
                if (!com.sblock.cloudshelf.feature.reader.ReaderLauncher.open(context, item)) onMessage("This format cannot be read here yet")
            }
            MediaKind.MUSIC -> {
                val albumId = (item.details as? com.sblock.cloudshelf.core.model.MediaDetails.Music)?.albumId
                val tracks = orderedAlbumTracks(allItems.filter {
                    it.libraryId == item.libraryId &&
                        (it.details as? com.sblock.cloudshelf.core.model.MediaDetails.Music)?.albumId == albumId
                })
                tracks.firstOrNull()?.let { (context.applicationContext as CloudShelfApplication).musicPlayer.play(tracks, item.id) }
            }
            MediaKind.ANIME -> {
                val seriesId = (item.details as? com.sblock.cloudshelf.core.model.MediaDetails.Anime)?.seriesId
                val episodes = allItems.filter {
                    it.libraryId == item.libraryId &&
                        (it.details as? com.sblock.cloudshelf.core.model.MediaDetails.Anime)?.seriesId == seriesId
                }.sortedWith(compareBy(
                    { (it.details as? com.sblock.cloudshelf.core.model.MediaDetails.Anime)?.season ?: Int.MAX_VALUE },
                    { (it.details as? com.sblock.cloudshelf.core.model.MediaDetails.Anime)?.episode ?: Int.MAX_VALUE },
                    { it.sortTitle },
                ))
                episodes.firstOrNull()?.let {
                    RecentlyOpenedStore.record(context, item)
                    context.startActivity(VideoPlayerActivity.intent(context, item, episodes))
                }
            }
            MediaKind.NOTEBOOK -> {
                RecentlyOpenedStore.record(context, item)
                context.startActivity(NotebookActivity.intent(context, item.id))
            }
            MediaKind.MOVIE -> onMessage("Playback is not available for this item")
        }
    }
    LaunchedEffect(widgetItemId, allItems) {
        val itemId = widgetItemId ?: return@LaunchedEffect
        allItems.firstOrNull { it.id == itemId }?.let { item ->
            openFromShelf(item)
            if (item.kind == MediaKind.MUSIC) nav.navigate("now-playing") { launchSingleTop = true }
            onWidgetItemHandled(itemId)
        }
    }
    @Composable
    fun MusicHome(title: String, tracks: List<com.sblock.cloudshelf.core.model.MediaItem>) {
        val musicPlayer = (context.applicationContext as CloudShelfApplication).musicPlayer
        MusicHomeScreen(
            title = title,
            tracks = tracks,
            state = musicState,
            onBack = { nav.popBackStack() },
            onAlbum = { nav.navigate("item/${it.id}") },
            onArtist = { nav.navigate("artist/${it.libraryId}/${it.id}") },
            onPlaylist = { nav.navigate("playlist/$it") },
            onCreatePlaylist = { name -> updateMusic { createPlaylist(name) } },
            onPlayAll = { items, shuffle -> musicPlayer.setShuffle(shuffle); musicPlayer.play(items, if (shuffle) items.randomOrNull()?.id else null) },
        )
    }
    // Every shelf and cover grid starts an item the same way the main shelf does.
    val latestOpen = androidx.compose.runtime.rememberUpdatedState<(com.sblock.cloudshelf.core.model.MediaItem) -> Unit> { openFromShelf(it) }
    val latestDownload = androidx.compose.runtime.rememberUpdatedState<(com.sblock.cloudshelf.core.model.MediaItem) -> Unit> { downloadFromShelf(it) }
    val shelfActions = remember { com.sblock.cloudshelf.ui.collection.ShelfItemActions({ latestOpen.value(it) }, { latestDownload.value(it) }) }
    androidx.compose.runtime.CompositionLocalProvider(com.sblock.cloudshelf.ui.collection.LocalShelfItemActions provides shelfActions) {
    NavHost(navController = nav, startDestination = "shelf", modifier = modifier) {
        composable("search") {
            com.sblock.cloudshelf.ui.collection.SearchScreen(allItems) { nav.navigate("item/${it.id}") }
        }
        composable("shelf") {
            ImmersiveShelfScreen(
                libraries = libraries,
                allItems = allItems,
                refreshing = refreshing,
                activitySessions = activitySessions,
                onOpen = ::openFromShelf,
                onDetails = { nav.navigate("item/${it.id}") },
                onDownload = ::downloadFromShelf,
            )
        }
        composable(TopLevelDestination.COLLECTIONS.route) {
            CollectionsScreen(libraries, allItems, activitySessions, refreshing, error, onRefresh,
                onLibrary = { nav.navigate("library/${it.id}") }, onItem = { nav.navigate("item/${it.id}") })
        }
        composable(TopLevelDestination.ACTIVITY.route) {
            ActivityOverviewScreen(
                sessions = activitySessions,
                onAdd = { nav.navigate("activity/add/_") },
                onItem = { nav.navigate("activity/item/$it") },
                onEdit = { nav.navigate("activity/edit/$it") },
            )
        }
        composable("activity/item/{id}", arguments = listOf(navArgument("id") { type = NavType.StringType })) { entry ->
            val id = entry.arguments?.getString("id").orEmpty()
            val selected = allItems.firstOrNull { it.id == id }
            val grouped = when (val details = selected?.details) {
                is com.sblock.cloudshelf.core.model.MediaDetails.Music -> allItems.filter {
                    it.libraryId == selected?.libraryId && (it.details as? com.sblock.cloudshelf.core.model.MediaDetails.Music)?.albumId == details.albumId
                }
                is com.sblock.cloudshelf.core.model.MediaDetails.Anime -> allItems.filter {
                    it.libraryId == selected?.libraryId && (it.details as? com.sblock.cloudshelf.core.model.MediaDetails.Anime)?.seriesId == details.seriesId
                }
                else -> listOfNotNull(selected)
            }.ifEmpty { emptyList() }
            val display = albumFirstItems(grouped).firstOrNull() ?: selected
            ItemActivityScreen(
                grouped.mapTo(mutableSetOf()) { it.id }.ifEmpty { setOf(id) },
                display?.title,
                display?.coverUrl,
                activitySessions,
                { nav.popBackStack() },
                { nav.navigate("activity/add/$it") },
                { nav.navigate("activity/edit/$it") },
            )
        }
        composable("activity/add/{id}", arguments = listOf(navArgument("id") { type = NavType.StringType })) { entry ->
            ActivityEditorScreen(entry.arguments?.getString("id")?.takeUnless { it == "_" }, null, allItems) { nav.popBackStack() }
        }
        composable("activity/edit/{id}", arguments = listOf(navArgument("id") { type = NavType.StringType })) { entry ->
            val session = activitySessions.firstOrNull { it.id == entry.arguments?.getString("id") }
            if (session != null) ActivityEditorScreen(session.itemId, session, allItems) { nav.popBackStack() }
            else MissingDestination("Session unavailable", "This activity may have been removed on another device.") { nav.popBackStack() }
        }
        composable("library/{id}", arguments = listOf(navArgument("id") { type = NavType.StringType })) { entry ->
            val id = entry.arguments?.getString("id").orEmpty()
            val library = libraries.firstOrNull { it.id == id }
            if (library != null && library.kind == MediaKind.MUSIC) {
                MusicHome(library.name, allItems.filter { it.libraryId == id && it.kind == MediaKind.MUSIC })
            } else if (library != null) LibraryScreen(library, allItems.filter { it.libraryId == id }, { nav.popBackStack() }, { nav.navigate("item/${it.id}") })
            else MissingDestination("Collection unavailable", "This collection may have been moved or removed.") { nav.popBackStack() }
        }
        composable("item/{id}", arguments = listOf(navArgument("id") { type = NavType.StringType })) { entry ->
            val id = entry.arguments?.getString("id").orEmpty()
            val item = allItems.firstOrNull { it.id == id }
            if (item != null) {
                val related = relatedItems(item, allItems)
                val openRelated: (com.sblock.cloudshelf.core.model.MediaItem) -> Unit = { nav.navigate("item/${it.id}") }
                when (item.kind) {
                    MediaKind.GAME -> GameDetailScreen(item, { nav.popBackStack() }, { chooseStorage(item.id, it) }, onMessage, related, openRelated) { nav.navigate("activity/item/${item.id}") }
                    MediaKind.COMIC -> ComicDetailScreen(item, { nav.popBackStack() }, related, openRelated) { nav.navigate("activity/item/${item.id}") }
                    MediaKind.MOVIE -> MovieDetailScreen(item, { nav.popBackStack() }, related, openRelated) { nav.navigate("activity/item/${item.id}") }
                    MediaKind.ANIME -> {
                        val seriesId = (item.details as? com.sblock.cloudshelf.core.model.MediaDetails.Anime)?.seriesId
                        val episodes = allItems.filter { (it.details as? com.sblock.cloudshelf.core.model.MediaDetails.Anime)?.seriesId == seriesId && it.libraryId == item.libraryId }
                        val series = albumFirstItems(episodes).firstOrNull() ?: item
                        AnimeDetailScreen(
                            series,
                            episodes,
                            videoState,
                            { nav.popBackStack() },
                            onPlay = { selected, queue ->
                                RecentlyOpenedStore.record(context, selected)
                                context.startActivity(VideoPlayerActivity.intent(context, selected, queue))
                            },
                            onActivity = { nav.navigate("activity/item/${item.id}") },
                        )
                    }
                    MediaKind.MUSIC -> {
                        val albumId = (item.details as? com.sblock.cloudshelf.core.model.MediaDetails.Music)?.albumId
                        val albumTracks = allItems.filter {
                            it.libraryId == item.libraryId &&
                                (it.details as? com.sblock.cloudshelf.core.model.MediaDetails.Music)?.albumId == albumId
                        }
                        val album = albumFirstItems(albumTracks).firstOrNull() ?: item
                        MusicDetailScreen(
                            album,
                            albumTracks,
                            musicState.favorites,
                            musicState.playlists,
                            onFavorite = { trackId, favorite -> updateMusic { setFavorite(trackId, favorite) } },
                            onAddToPlaylist = { playlist, trackIds -> updateMusic { replacePlaylistTracks(playlist.id, (playlist.trackIds + trackIds).distinct()) } },
                            onCreatePlaylistWith = { name, trackIds -> updateMusic { replacePlaylistTracks(createPlaylist(name).id, trackIds) } },
                            onMusicState = { nav.navigate("music-state") },
                            onArtist = {
                                (albumTracks.firstOrNull()?.details as? com.sblock.cloudshelf.core.model.MediaDetails.Music)?.let { nav.navigate("artist/${item.libraryId}/${it.artistId}") }
                            },
                            onBack = { nav.popBackStack() },
                            onActivity = { nav.navigate("activity/item/${item.id}") },
                        )
                    }
                    MediaKind.NOTEBOOK -> NotebookDetailScreen(item, { nav.popBackStack() }, {
                        RecentlyOpenedStore.record(context, item)
                        context.startActivity(NotebookActivity.intent(context, item.id))
                    }, related, openRelated) { nav.navigate("activity/item/${item.id}") }
                    MediaKind.BOOK, MediaKind.UNKNOWN -> BookDetailScreen(item, { nav.popBackStack() }, related, openRelated) { nav.navigate("activity/item/${item.id}") }
                }
            } else MissingDestination("Item unavailable", "This edition may have been moved or removed.") { nav.popBackStack() }
        }
        composable("music-state") { MusicHome("Music", allItems.filter { it.kind == MediaKind.MUSIC }) }
        composable("artist/{libraryId}/{artistId}", arguments = listOf(navArgument("libraryId") { type = NavType.StringType }, navArgument("artistId") { type = NavType.StringType })) { entry ->
            val libraryId = entry.arguments?.getString("libraryId").orEmpty()
            val artistId = entry.arguments?.getString("artistId").orEmpty()
            val tracks = allItems.filter { it.libraryId == libraryId && (it.details as? com.sblock.cloudshelf.core.model.MediaDetails.Music)?.artistId == artistId }
            val artist = musicArtists(tracks).firstOrNull()
            val musicPlayer = (context.applicationContext as CloudShelfApplication).musicPlayer
            if (artist != null) ArtistScreen(
                name = artist.name,
                albums = albumFirstItems(tracks),
                tracks = tracks,
                backdropUrl = tracks.firstNotNullOfOrNull { it.backdropUrl },
                onBack = { nav.popBackStack() },
                onAlbum = { nav.navigate("item/${it.id}") },
                onPlayAll = { shuffle -> musicPlayer.setShuffle(shuffle); musicPlayer.play(tracks, if (shuffle) tracks.random().id else null) },
                onPlayNext = { musicPlayer.playNext(tracks) },
                onAddToQueue = { musicPlayer.addToQueue(tracks) },
            ) else MissingDestination("Artist unavailable", "This artist has no tracks in the catalog.") { nav.popBackStack() }
        }
        composable("playlist/{id}", arguments = listOf(navArgument("id") { type = NavType.StringType })) { entry ->
            val id = entry.arguments?.getString("id").orEmpty()
            val favorites = id == FAVORITES_PLAYLIST_ID
            val playlist = musicState.playlists.firstOrNull { it.id == id }
            val byId = allItems.associateBy { it.id }
            val trackIds = if (favorites) musicState.favorites.toList() else playlist?.trackIds.orEmpty()
            val tracks = trackIds.mapNotNull(byId::get)
            val musicPlayer = (context.applicationContext as CloudShelfApplication).musicPlayer
            val playerState by musicPlayer.state.collectAsStateWithLifecycle()
            if (favorites || playlist != null) PlaylistScreen(
                name = if (favorites) "Favorites" else playlist!!.name,
                tracks = tracks,
                editable = !favorites,
                synced = favorites || playlist?.isLocal == false,
                playerState = playerState,
                onBack = { nav.popBackStack() },
                onPlay = { startId -> musicPlayer.play(tracks, startId) },
                onShuffle = { musicPlayer.setShuffle(true); musicPlayer.play(tracks, tracks.randomOrNull()?.id) },
                onPlayNext = { musicPlayer.playNext(tracks) },
                onAddToQueue = { musicPlayer.addToQueue(tracks) },
                onRename = { name -> updateMusic { renamePlaylist(id, name) } },
                onDelete = { updateMusic { deletePlaylist(id) }; nav.popBackStack() },
                onMove = { from, to -> playlist?.let { updateMusic { moveTrack(it.id, it.trackIds, from, to) } } },
                onRemove = { track -> if (favorites) updateMusic { setFavorite(track.id, false) } else playlist?.let { updateMusic { removeTrack(it.id, it.trackIds, track.id) } } },
                onOpenTrack = { nav.navigate("item/${it.id}") },
            ) else MissingDestination("Playlist unavailable", "This playlist may have been deleted on another device.") { nav.popBackStack() }
        }
        composable("now-playing") {
            NowPlayingScreen(
                player = (context.applicationContext as CloudShelfApplication).musicPlayer,
                favorites = musicState.favorites,
                playlists = musicState.playlists,
                onFavorite = { trackId, favorite -> updateMusic { setFavorite(trackId, favorite) } },
                onAddToPlaylist = { playlist, trackIds -> updateMusic { replacePlaylistTracks(playlist.id, (playlist.trackIds + trackIds).distinct()) } },
                onCreatePlaylistWith = { name, trackIds -> updateMusic { replacePlaylistTracks(createPlaylist(name).id, trackIds) } },
                onOpenAlbum = { trackId -> nav.navigate("item/$trackId") },
                onOpenArtist = { libraryId, artistId -> nav.navigate("artist/$libraryId/$artistId") },
                onSavePlaylist = { name, ids -> updateMusic { replacePlaylistTracks(createPlaylist(name).id, ids) } },
                onEqualizer = { nav.navigate("equalizer") },
                queueRequests = queueRequests,
                onBack = { nav.popBackStack() },
            )
        }
        composable("equalizer") { com.sblock.cloudshelf.feature.music.EqualizerScreen { nav.popBackStack() } }
    }
    }
}

/** What can be open above the bar on the browse screens. */
private enum class AppPanel { MORE }

/** The few things that hold for the whole app: its theme, cloud sync, screen rotation, and refreshing the library. */
@Composable
private fun AppMorePanel(refreshing: Boolean, onRefresh: () -> Unit) {
    val activity = androidx.activity.compose.LocalActivity.current
    val sync = (LocalContext.current.applicationContext as CloudShelfApplication).progressSync
    var syncEnabled by remember { mutableStateOf(sync.enabled()) }
    val syncMessage by sync.message.collectAsStateWithLifecycle()
    var rotation by remember(activity) {
        mutableStateOf(activity?.let(DisplayRotationPreferences::read) ?: DisplayRotationPreference.FOLLOW_ANDROID)
    }
    // The same theme choice as a reader's Display panel. It recolours every screen at once.
    val theme by AppThemeStore.setting.collectAsStateWithLifecycle()
    val context = LocalContext.current
    // Like Screen rotation below, a tap on the row steps to the next choice. The chips pick one directly.
    com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.Outlined.Palette, "Theme", theme.label) {
        AppThemeStore.write(context, AppThemeSetting.entries[(theme.ordinal + 1) % AppThemeSetting.entries.size])
    }
    AppThemePicker(Modifier.padding(start = 58.dp, end = 20.dp, bottom = 6.dp))
    // Over plain HTTP the server offers no sync, so the row only says so.
    val syncAvailable = remember { sync.available() }
    com.sblock.cloudshelf.ui.chrome.BarPanelRow(
        Icons.Outlined.CloudDownload, "Cloud sync", if (!syncAvailable) "Unavailable" else if (syncEnabled) "On" else "Off", selected = syncEnabled,
    ) {
        if (syncAvailable) {
            sync.setEnabled(!syncEnabled)
            syncEnabled = !syncEnabled
        }
    }
    Text(
        syncMessage ?: if (!syncAvailable) com.sblock.cloudshelf.feature.sync.ProgressSync.UNAVAILABLE_MESSAGE else "Reading places, notebooks, playback progress and game saves",
        style = MaterialTheme.typography.bodySmall,
        color = if (syncMessage != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(start = 58.dp, end = 20.dp, bottom = 6.dp),
    )
    // One tap steps to the next choice; there are only three.
    com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.Outlined.ScreenRotation, "Screen rotation", rotation.label) {
        val next = DisplayRotationPreference.entries[(rotation.ordinal + 1) % DisplayRotationPreference.entries.size]
        activity?.let { DisplayRotationPreferences.writeAndApply(it, next) }
        rotation = next
    }
    com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.Outlined.Dns, "Server", remember { android.net.Uri.parse(savedServerUrl(context)).host }) {
        context.startActivity(ServerSetupActivity.intent(context))
    }
    com.sblock.cloudshelf.ui.chrome.BarPanelRow(Icons.Outlined.Refresh, "Refresh the library", if (refreshing) "Refreshing…" else null, onClick = onRefresh)
}

private fun NavHostController.navigateTopLevel(destination: TopLevelDestination) {
    navigate(destination.route) {
        launchSingleTop = true
        restoreState = true
        popUpTo(graph.findStartDestination().id) { saveState = true }
    }
}

@Composable
private fun MissingDestination(title: String, message: String, onBack: () -> Unit) {
    Column(
        Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).padding(32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Icon(Icons.Outlined.SearchOff, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(title, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(top = 16.dp))
        Text(message, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 8.dp, bottom = 20.dp).widthIn(max = 360.dp))
        Button(onClick = onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, null); Text("Back") }
    }
}
