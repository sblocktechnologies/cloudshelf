import SwiftUI

/// The first screen: server setup until the app has a server, then the shelf.
struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let colors = AppThemeStore.shared.colors
        Group {
            // Setup shows until there is an address and a token, as Android's `needsServerSetup`.
            if app.needsServerSetup {
                ServerSetupView()
            } else {
                ShellView()
            }
        }
        .background(colors.background.ignoresSafeArea())
        .appThemed()
        .onChange(of: colors.background, initial: true) { ShellWindow.paint(colors) }
    }
}

/// The window behind the views takes the page colour, so a turn of the screen or the edge of a
/// sheet never shows another colour.
enum ShellWindow {
    static func paint(_ colors: AppColors) {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows where isContent(window) { window.backgroundColor = UIColor(colors.background) }
        }
    }

    /// Once a keyboard has shown, the scene also lists the system's windows for it. They lie over
    /// the app's and must stay clear: painted, one hides every screen of the app.
    static func isContent(_ window: UIWindow) -> Bool {
        let name = NSStringFromClass(type(of: window))
        return window.windowLevel == .normal && !name.contains("TextEffects") && !name.contains("Keyboard")
    }
}

/// The browse shell, laid out as Android's `CloudShelfApp`: one stack of screens with the shelf at its
/// root, and at the foot the activity timer strip, the music mini player and the five-place bar.
/// iPhone and iPad use the same layout. Readers and players cover the whole screen.
struct ShellView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appColors) private var colors
    @State private var router = ShellRouter()
    @State private var collections = CollectionsModel()
    @State private var store = ShelfStore()
    @State private var showsServer = false
    /// An item a widget link or `-openItem` asked for, opened once the catalog holds it.
    @State private var pendingOpenID = LaunchArguments.openItemID
    @State private var pendingDetailsID = LaunchArguments.detailsItemID
    /// An item a `cloudshelf://open/<id>` link asked for. It opens by the widgets' rules. See `LinkOpening`.
    @State private var pendingLinkID: String?
    /// The bar place a controller or keyboard is on, or nil while the screen above has the focus.
    @State private var barFocus: Int?
    @State private var startedAt = Date()

    var body: some View {
        @Bindable var app = app
        @Bindable var router = router
        let actions = app.shelfActions(store: store, openWindow: openWindow)
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                NavigationStack(path: $router.path) {
                    ShelfRootScreen()
                        .toolbar(.hidden, for: .navigationBar)
                        // Every screen is a route. The Mac's pages are not reachable here.
                        .navigationDestination(for: Route.self) { destination($0) }
                }
                if let message = ShelfMessages.shared.text {
                    ToastView(text: message).transition(.opacity)
                }
                if router.panel != nil {
                    BarScrim { router.panel = nil }
                        .ignoresSafeArea(edges: [.top, .horizontal])
                        .transition(.opacity)
                    BarPanel(title: "More", scrollsWhenTall: true) {
                        MorePanel(onServer: { router.panel = nil; showsServer = true },
                                  onRefresh: { router.panel = nil; refresh() })
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.18), value: router.panel)
            .animation(.easeOut(duration: 0.2), value: ShelfMessages.shared.text)
            foot
        }
        .ignoresSafeArea(.keyboard)
        .background(colors.background.ignoresSafeArea())
        .background { KeyboardCommands() }
        .environment(\.shellRouter, router)
        .environment(\.shelfActions, actions)
        .environment(\.shelfStore, store)
        .gameLaunchPrompts()
        .environment(collections)
        .onChange(of: router.path.count) { router.pathChanged() }
        .onChange(of: router.panel, initial: true) { ShellGestures.panelOpen = router.panel != nil }
        .onChange(of: router.stack) {
            barFocus = nil
            collections.keep(router.liveRoutes)
        }
        .onInputCommand(handle)
        .simultaneousGesture(TapGesture().onEnded { InputCommands.shared.touchUsed(); barFocus = nil })
        .task {
            store.attach(app)
            ActivityTimer.shared.attach(app)
            InputCommands.shared.start()
            DisplayRotationController.apply()
            if let tab = LaunchArguments.tab { open(tab: tab) }
            if let route = LaunchArguments.route { router.push(route) }
            // The cached catalog shows at once; this brings it up to date when the server is reachable.
            await app.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            // Every return to the app refreshes, as Android's `onResume` does. The first one is the task above.
            // It is silent there: no spinner, and a failure leaves the last error alone.
            if phase == .active, Date().timeIntervalSince(startedAt) > 2 { Task { await app.refresh(silent: true) } }
        }
        .onChange(of: app.itemsByID.count, initial: true) { openPending() }
        .onChange(of: pendingOpenID) { openPending() }
        .onChange(of: pendingLinkID) { openPending() }
        .modifier(OpenItemRestoration())
        .onChange(of: app.showsNowPlaying) { _, shows in
            // Shared code asks for Now Playing with this flag. Here it is a route, as on Android.
            guard shows else { return }
            app.showsNowPlaying = false
            if router.current != .nowPlaying { router.push(.nowPlaying) }
        }
        .onOpenURL { url in
            // Widget links: cloudshelf://open/<item> opens the item, cloudshelf://library the shelf.
            if let id = WidgetSnapshot.itemID(from: url) {
                pendingLinkID = id
            } else if url.host == "library" {
                app.presentedReaderID = nil
                router.showShelf()
            }
        }
        .fullScreenCover(item: readerItem) { item in
            ReaderScreen(item: item)
                .environment(app)
                .environment(\.shellRouter, router)
                .environment(\.appColors, colors)
        }
        .fullScreenCover(isPresented: $showsServer) {
            ServerSetupView(onClose: { showsServer = false })
                .environment(app)
                .appThemed()
        }
    }

    // MARK: The foot: timer strip, mini player, bar

    private var foot: some View {
        VStack(spacing: 0) {
            ActivityTimerStripSlot()
            if router.current != .nowPlaying, app.music.current != nil {
                MusicMiniPlayer { if router.current != .nowPlaying { router.push(.nowPlaying) } }
            }
            // The same bar on every screen. Its second place is the screen's own list.
            ShelfBar(
                onShelf: { router.showShelf() },
                onShelfScreen: router.shelfLit,
                place: router.current == .nowPlaying
                    ? BarAction(label: "Queue", icon: "music.note.list") { router.requestQueue() }
                    : BarAction(label: "Collections", icon: "books.vertical", selected: router.collectionsLit) { router.openTopLevel(.collections) },
                onSearch: { router.openSearch() },
                searchSelected: router.searchLit,
                // While browsing, the fourth place is Activity: these screens have almost nothing to set.
                fourth: BarAction(label: "Activity", icon: "chart.line.uptrend.xyaxis", selected: router.activityLit) { router.openTopLevel(.activity) },
                onMore: { router.togglePanel(.more) },
                moreSelected: router.panel == .more,
                focusedPlace: InputCommands.shared.isActive ? barFocus : nil
            )
        }
    }

    // MARK: Routes

    @ViewBuilder private func destination(_ route: Route) -> some View {
        switch route {
        case .collections: CollectionsScreen()
        case .search: SearchScreen()
        case .library(let id): LibraryRoute(id: id)
        case .item(let id): ItemRoute(id: id)
        case .activity: ActivityOverviewScreen()
        case .activityItem(let id): ItemActivityScreen(itemID: id)
        case .activityAdd(let id): ActivityEditorScreen(itemID: id, editing: nil)
        case .activityEdit(let id): ActivityEditRoute(sessionID: id)
        case .musicState: MusicHomeScreen(title: "Music", libraryID: nil)
        case .artist(let libraryID, let artistID): ArtistScreen(libraryID: libraryID, artistID: artistID)
        case .playlist(let id): PlaylistScreen(playlistID: id)
        case .nowPlaying: NowPlayingScreen()
        case .equalizer: EqualizerScreen()
        case .other: EmptyView()
        }
    }

    // MARK: Actions

    private func refresh() { Task { await app.refresh() } }

    /// `-tab NAME` starts on a place of the bar.
    private func open(tab: String) {
        switch tab {
        case "collections", "library": router.openTopLevel(.collections)
        case "activity": router.openTopLevel(.activity)
        case "search": router.openSearch()
        case "more": router.togglePanel(.more)
        default: break
        }
    }

    /// Opens what a widget link or a launch argument asked for, once the catalog list holds the item.
    /// A music item also shows Now Playing.
    private func openPending() {
        if let id = pendingOpenID, let item = app.item(id) {
            pendingOpenID = nil
            app.open(item, openWindow: openWindow)
            if item.type == .music, router.current != .nowPlaying { router.push(.nowPlaying) }
        }
        if let id = pendingLinkID, let item = app.item(id) {
            pendingLinkID = nil
            app.openFromLink(item, store: store, openWindow: openWindow)
            if item.type == .music, router.current != .nowPlaying { router.push(.nowPlaying) }
        }
        if let id = pendingDetailsID, app.item(id) != nil {
            pendingDetailsID = nil
            router.push(.item(id))
        }
    }

    /// The item `AppModel.showReader` asked for, once the catalog has it.
    private var readerItem: Binding<MediaItem?> {
        Binding(get: { app.presentedReaderID.flatMap(app.item) }, set: { if $0 == nil { app.presentedReaderID = nil } })
    }

    /// A controller's or keyboard's command that no screen took. Down from a screen lands on the
    /// bar, left and right walk its places, confirm opens one, up or Back leaves it.
    private func handle(_ command: InputCommand) -> Bool {
        if command == .back {
            if barFocus != nil { barFocus = nil; return true }
            return router.back()
        }
        if command == .menu { router.togglePanel(.more); return true }
        // A screen's own controls come before the bar. See `InputFocus`.
        if barFocus == nil, InputFocus.shared.handleOnScreen(command) { return true }
        guard let place = barFocus else {
            if command == .down { barFocus = 0; return true }
            return false
        }
        switch command {
        case .left: barFocus = max(place - 1, 0)
        case .right: barFocus = min(place + 1, 4)
        case .up:
            // Up leaves the bar for the screen's controls, where it has any.
            barFocus = nil
            _ = InputFocus.shared.handleOnScreen(.up)
        case .confirm:
            switch place {
            case 0: router.showShelf()
            case 1: if router.current == .nowPlaying { router.requestQueue() } else { router.openTopLevel(.collections) }
            case 2: router.openSearch()
            case 3: router.openTopLevel(.activity)
            default: router.togglePanel(.more)
            }
        default: break
        }
        return true
    }
}

/// The shelf, the root of the stack. The shelf's own work replaces the view inside.
struct ShelfRootScreen: View {
    var body: some View {
        ImmersiveShelfScreen()
    }
}

/// `library/{id}`: a music library opens the music home, any other its own screen.
struct LibraryRoute: View {
    let id: String
    @Environment(AppModel.self) private var app

    var body: some View {
        if let library = app.libraries.first(where: { $0.id == id }) {
            if library.type == .music {
                MusicHomeScreen(title: library.name, libraryID: library.id)
            } else {
                LibraryScreen(library: library)
            }
        } else {
            MissingDestination(title: "Collection unavailable", message: "This collection may have been moved or removed.")
        }
    }
}

/// `item/{id}`: the details screen for the item's kind. A track shows its album and an episode its series.
struct ItemRoute: View {
    let id: String
    @Environment(AppModel.self) private var app

    var body: some View {
        // The details page resolves a track to its album and an episode to its series itself.
        ItemDetailScreen(itemID: id)
    }
}

/// Where the activity timer strip goes, above the mini player, while a timer runs.
struct ActivityTimerStripSlot: View {
    var body: some View { ActivityTimerStrip() }
}
