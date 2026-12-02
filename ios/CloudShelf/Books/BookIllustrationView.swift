import SwiftUI
import WebKit

/// The thin countdown to the next timed illustration, under the top of the screen
/// (`IllustrationCountdownBar`): how far the listening has come between two pictures.
struct IllustrationCountdownBar: View {
    let model: BookReaderModel
    @Environment(\.appColors) private var colors

    var body: some View {
        if let images = model.illustrations?.images,
           let countdown = NarrationMath.illustrationCountdown(positionMs: model.visualTimelinePositionMs, imageTimesMs: images.map(\.timeMs)) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    colors.surfaceVariant
                    colors.primary.frame(width: geo.size.width * countdown.progress)
                }
            }
            .frame(height: 3)
            .frame(height: 6)
            .accessibilityHidden(true)
        }
    }
}

/// The focused listening view (`IllustrationView`): the picture for where the narration stands, whole
/// over a blurred fill of itself, and under it the chapter's text scrolling with the spoken word lit.
/// Before the first picture it shows the book's own cover.
struct BookIllustrationView: View {
    let model: BookReaderModel
    let showTranscript: Bool
    @Environment(\.shelfStore) private var store

    /// The word being spoken, when it is in the chapter on the page. It is lit as soon as a position
    /// is known, playing or not.
    private var spokenWord: Int? {
        guard model.narrationPositionMs > 0, let narration = model.narration, let here = model.currentNarrationChapter(),
              NarrationMath.chapter(at: model.narrationPositionMs, chapters: narration.chapters)?.index == here.index else { return nil }
        return NarrationMath.word(at: model.narrationPositionMs, starts: here.wordStartsMs)
    }

    var body: some View {
        let position = model.visualTimelinePositionMs
        let (current, next) = NarrationMath.currentIllustration(at: position, images: model.illustrations?.images ?? [])
        ZStack(alignment: .bottom) {
            Color.black
            if let current {
                RemoteImage(url: current.url, maxPixel: 600, contentMode: .fill) { Color.clear }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    .blur(radius: 28).opacity(0.32)
                    .accessibilityHidden(true)
                    .id("fill-\(current.id)")
                    .transition(.opacity)
                RemoteImage(url: current.url, maxPixel: 2400) { Color.clear }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(current.alt ?? "Illustration")
                    .accessibilityIdentifier("illustration-image")
                    .id("fit-\(current.id)")
                    .transition(.opacity)
            } else {
                // Before the first picture: the book as an object that turns, as on its details page.
                GeometryReader { geo in
                    RotatablePackageView(item: store.item(model.item.id) ?? ShelfItem(model.item))
                        .frame(width: geo.size.width * 0.62, height: max(geo.size.height - 168, 0) * 0.72)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, 168)
                }
                .accessibilityLabel(model.item.title)
                .accessibilityIdentifier("illustration-cover")
            }
            if showTranscript, let book = model.book, book.chapters.indices.contains(model.chapter) {
                TranscriptView(book: book, chapter: model.chapter, settings: model.settings,
                               words: model.currentNarrationChapter()?.wordStartsMs.count ?? 0,
                               word: spokenWord)
                    .frame(height: 168)
                    .accessibilityIdentifier("illustration-transcript")
            }
        }
        .animation(.easeInOut(duration: 0.3), value: current?.id)
        .clipped()
        .accessibilityIdentifier("illustration-view")
        // The next picture is fetched ahead, so it appears without a gap.
        .task(id: current?.id) { model.prefetch(next) }
    }
}

/// A second restricted view of the chapter, in the shared engine's transcript mode
/// (`installNarration(true)`): its own dark colours, no pictures, vertical scroll. A finger can
/// scroll it; a second after it lets go the text returns to the spoken word.
private struct TranscriptView: UIViewRepresentable {
    let book: EpubBook
    let chapter: Int
    let settings: ReaderSettings
    /// How many words the recording times in this chapter. The lit word is trusted only when the page finds as many.
    let words: Int
    let word: Int?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        let view = WKWebView(frame: .zero, configuration: BookWebContent.configuration(book: book) { [weak coordinator] in
            (coordinator?.settings ?? ReaderSettings(), .horizontal, 1)
        })
        view.clearBackground()
        view.scrollView.showsVerticalScrollIndicator = false
        view.scrollView.showsHorizontalScrollIndicator = false
        view.scrollView.bounces = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.allowsLinkPreview = false
        view.navigationDelegate = coordinator
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.settings = settings
        coordinator.expectedWords = words
        // A change of typography loads the chapter again, as the query makes the address new.
        let key = "\(chapter)-\(abs(settings.noteSignature.hashValue))"
        if coordinator.key != key {
            coordinator.key = key
            coordinator.ready = false
            coordinator.lastWord = nil
            view.load(URLRequest(url: BookSchemeHandler.url(path: book.chapters[chapter].path, navigation: 0, transcript: key)))
        }
        coordinator.pendingWord = word
        coordinator.highlight(in: view)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var settings = ReaderSettings()
        var key: String?
        var ready = false
        var expectedWords = 0
        var lastWord: Int?
        var pendingWord: Int?

        func highlight(in view: WKWebView) {
            guard ready, let word = pendingWord, word != lastWord else { return }
            lastWord = word
            Task { _ = await ReaderEngine.call("CloudShelfReader.highlight(\(word))", in: view) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let loaded = key
            Task {
                let count = await ReaderEngine.callInt("CloudShelfReader.installNarration(true)", in: webView)
                guard loaded == key else { return }
                ready = expectedWords > 0 && count == expectedWords
                lastWord = nil
                highlight(in: webView)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // The transcript shows one chapter. Its links go nowhere.
            guard let url = action.request.url, BookSchemeHandler.isPublication(url), action.navigationType == .other else { return .cancel }
            return .allow
        }
    }
}
