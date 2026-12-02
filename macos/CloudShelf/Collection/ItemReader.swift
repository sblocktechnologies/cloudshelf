import SwiftUI

/// The reader or player for an item: what a Mac reader window or the iOS reader screen shows.
struct ItemReader: View {
    let item: MediaItem

    var body: some View {
        #if os(iOS)
        // On iOS one image page reader serves comics and PDF pages, as on Android. An item of
        // unknown kind is read like a book (`engineFor` in `ReaderLauncher.kt`).
        let bookLike = item.type == .book || item.type == .unknown
        if item.type == .comic || (bookLike && item.primaryFile?.isPDF == true) {
            PageReaderHost(item: item)
        } else if item.type == .unknown, item.primaryFile.map(BookFiles.isEpub) == true {
            BookReaderView(item: item)
        } else if item.type == .anime {
            // Android's player screen and its one player, not the Mac's window player.
            VideoPlayerScreen(item: item)
        } else if item.type == .notebook {
            NotebookEditorScreen(item: item)
        } else {
            reader
        }
        #else
        reader
        #endif
    }

    @ViewBuilder private var reader: some View {
        switch item.type {
        // A PDF from either library opens in the PDF reader.
        // (Each pattern needs its own `where`: with one, every comic, CBZ too, went to the PDF reader.)
        case .comic where item.primaryFile?.isPDF == true, .book where item.primaryFile?.isPDF == true: PDFReaderView(item: item)
        case .comic: ComicReaderView(item: item)
        case .book: BookReaderView(item: item)
        case .unknown where item.primaryFile.map { $0.mediaType.lowercased() == "application/epub+zip" || $0.name.lowercased().hasSuffix(".epub") } == true:
            BookReaderView(item: item)
        case .anime: VideoPlayerView(item: item)
        case .notebook: NotebookView(item: item)
        default: ContentUnavailableView("Nothing to open", systemImage: item.type.symbol)
        }
    }
}
