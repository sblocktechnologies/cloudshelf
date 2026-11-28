import SwiftUI
import WebKit

/// The timed illustration for the narration: the whole image aspect-fit over a blurred fill, a bar
/// counting down to the next image, and a scrolling transcript of the chapter with the spoken word lit.
struct IllustrationOverlay: View {
    let book: EpubBook
    let narration: NarrationController
    let manifest: IllustrationManifest
    @Environment(AppModel.self) private var app

    var body: some View {
        let position = narration.positionMs
        let (current, next) = NarrationMath.illustration(at: position, images: manifest.images)
        let timing = NarrationMath.chapter(at: position, chapters: narration.manifest.chapters)
        ZStack(alignment: .top) {
            Color.black
            if let current {
                RemoteImage(url: current.url, maxPixel: 400, contentMode: .fill)
                    .blur(radius: 40).opacity(0.5).clipped()
                RemoteImage(url: current.url, maxPixel: 2400)
                    .accessibilityLabel(current.alt ?? "Illustration")
                    .padding(.bottom, 180)
            }
            if let current, let next, next.timeMs > current.timeMs {
                ProgressView(value: Double(position - current.timeMs), total: Double(next.timeMs - current.timeMs))
                    .tint(Theme.gold).padding(.horizontal, 16).padding(.top, 8)
            }
            VStack {
                Spacer()
                if let timing, let spine = book.chapterIndex(forNarrationHref: timing.href) {
                    TranscriptWebView(book: book, path: book.spine[spine], timing: timing, positionMs: position)
                        .frame(height: 220)
                }
            }
        }
        .task(id: next?.id) {
            // Prefetch the next image so it appears without a gap.
            if let next, let loader = app.images { _ = try? await loader.image(next.url, maxPixel: 2400) }
        }
    }
}

/// A second sandboxed view of the chapter in the shared engine's transcript mode.
struct TranscriptWebView: NSViewRepresentable {
    let book: EpubBook
    let path: String
    let timing: NarrationChapter
    let positionMs: Int64

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: EpubWebView.configuration(book: book))
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.path != path {
            coordinator.path = path
            coordinator.ready = false
            coordinator.expectedWords = timing.wordStartsMs.count
            coordinator.lastWord = nil
            view.load(URLRequest(url: EpubSchemeHandler.url(for: path)))
        }
        guard coordinator.ready, let word = NarrationMath.word(at: positionMs, starts: timing.wordStartsMs),
              word != coordinator.lastWord else { return }
        coordinator.lastWord = word
        Task { _ = await ReaderEngine.call("CloudShelfReader.highlight(\(word))", in: view) }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var path: String?
        var ready = false
        var expectedWords = 0
        var lastWord: Int?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task {
                let count = await ReaderEngine.callInt("CloudShelfReader.installNarration(true)", in: webView)
                ready = count == expectedWords
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url?.scheme == EpubSchemeHandler.scheme ? .allow : .cancel
        }
    }
}
