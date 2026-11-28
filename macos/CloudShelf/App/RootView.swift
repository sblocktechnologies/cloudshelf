import SwiftUI

enum SidebarSelection: Hashable {
    case home
    case activity
    case downloads
    case library(String)
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: SidebarSelection? = .home
    @State private var path = NavigationPath()
    @State private var query = ""
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Home", systemImage: "house").tag(SidebarSelection.home)
                Label("Activity", systemImage: "chart.bar").tag(SidebarSelection.activity)
                Label("Downloads", systemImage: "arrow.down.circle").tag(SidebarSelection.downloads)
                Section("Collections") {
                    ForEach(app.libraries) { lib in
                        Label(lib.name, systemImage: lib.type.symbol).tag(SidebarSelection.library(lib.id))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            NavigationStack(path: $path) {
                content
                    .navigationDestination(for: MediaItem.self) { ItemDetailView(item: $0) }
                    .navigationDestination(for: AlbumRef.self) { AlbumView(album: $0) }
                    .navigationDestination(for: ArtistRef.self) { ArtistView(artist: $0) }
                    .navigationDestination(for: SeriesRef.self) { SeriesView(series: $0) }
                    .navigationDestination(for: PlaylistRef.self) { PlaylistView(ref: $0) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if app.music.current != nil { MiniPlayerBar() }
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search everything")
        .onChange(of: selection) { path = NavigationPath() }
        .toolbar {
            ToolbarItem {
                Button { Task { await app.refresh() } } label: {
                    if app.isLoading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .help("Refresh the library")
            }
        }
        .task {
            // The cached catalog shows at once; this brings it up to date when the server is reachable.
            if app.isConfigured { await app.refresh() }
            // `-openItem ID` on the command line opens one item at launch, for testing readers.
            if let id = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["openItem"] as? String,
               let item = app.item(id) {
                app.open(item, openWindow: openWindow)
                #if DEBUG
                NSLog("openItem %@ type %@ queue %d error %@", id, item.type.rawValue, app.music.queue.count, app.music.lastError ?? "none")
                #endif
            }
        }
        .background(Theme.background)
        .onOpenURL { url in
            // Widget links: cloudshelf://open/<item> opens the item, cloudshelf://library the shelf.
            if let id = WidgetSnapshot.itemID(from: url), let item = app.item(id) {
                app.open(item, openWindow: openWindow)
            } else if url.host == "library" {
                selection = .home
            }
        }
        .sheet(item: Binding(get: { app.games.pendingLaunch }, set: { app.games.pendingLaunch = $0 })) { pending in
            SaveChoiceSheet(pending: pending)
        }
    }

    @ViewBuilder private var content: some View {
        if !app.isConfigured {
            SetupView()
        } else if !query.isEmpty {
            SearchResultsView(query: query)
        } else {
            switch selection ?? .home {
            case .home: HomeView()
            case .activity: ActivityView()
            case .downloads: DownloadsView()
            case .library(let id):
                if let lib = app.libraries.first(where: { $0.id == id }) {
                    LibraryView(library: lib)
                }
            }
        }
    }
}

struct LibraryView: View {
    let library: Library

    var body: some View {
        switch library.type {
        case .music: MusicLibraryView(library: library)
        case .anime: VideoLibraryView(library: library)
        default: CoverGridScreen(library: library)
        }
    }
}

struct SearchResultsView: View {
    let query: String
    @Environment(AppModel.self) private var app

    var body: some View {
        let results = app.search(query)
        if results.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            ScrollView {
                CoverGrid(items: results)
                    .padding(24)
            }
            .navigationTitle("Search")
        }
    }
}

struct SetupView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Connect to CloudShelf", systemImage: "server.rack")
        } description: {
            Text("Add the server address and token to see your library.")
        } actions: {
            SettingsLink { Text("Open Settings") }
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var url = ServerConfig.defaultURL.absoluteString
    @State private var token = ""
    @State private var message: String?

    var body: some View {
        Form {
            TextField("Server", text: $url)
            SecureField("Token", text: $token)
            HStack {
                if let message { Text(message).foregroundStyle(.secondary) }
                Spacer()
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            if let config = app.config {
                url = config.baseURL.absoluteString
                token = config.token
            }
        }
    }

    private func save() {
        guard let base = URL(string: url.trimmingCharacters(in: .whitespaces)), base.scheme != nil else {
            message = "That server address is not valid."
            return
        }
        do {
            try app.updateConfig(ServerConfig(baseURL: base, token: token.trimmingCharacters(in: .whitespacesAndNewlines)))
            message = "Saved."
        } catch {
            message = error.localizedDescription
        }
    }
}
