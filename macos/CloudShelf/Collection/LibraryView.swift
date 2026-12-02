import SwiftUI

/// One collection, in the layout its medium has.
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
