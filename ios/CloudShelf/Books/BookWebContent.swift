import Foundation
import WebKit

/// Serves a book's files to the reader's web view under a synthetic origin, as Android's
/// `publicationClient` does. Chapters are rewritten with the reader's own style block
/// (`ReaderHtml.readable`) and always served as HTML. Nothing reaches a network: any other request
/// is refused, and the content security policy blocks publication scripts, frames and forms.
final class BookSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = EpubSchemeHandler.scheme
    static let host = "book"
    /// Android's policy, with the book's own origin written out where it says 'self'.
    static let contentSecurityPolicy = "default-src 'none'; img-src \(scheme): data:; style-src \(scheme): 'unsafe-inline'; "
        + "font-src \(scheme):; base-uri 'none'; form-action 'none'; frame-src 'none'"

    let book: EpubBook
    /// The typography, layout and pages to write into a chapter, read at the moment it is served.
    let style: () -> (settings: ReaderSettings, layout: ResolvedReaderLayout, columns: Int)

    init(book: EpubBook, style: @escaping () -> (settings: ReaderSettings, layout: ResolvedReaderLayout, columns: Int)) {
        self.book = book
        self.style = style
    }

    /// A chapter's address. Every load has its own `readerNavigation` number, so the answer to an
    /// earlier load of the same chapter can never be taken for this one. The query never leaves the device.
    static func url(path: String, navigation: Int, fragment: String? = nil, transcript: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/" + path
        components.queryItems = [transcript.map { URLQueryItem(name: "illustrationTranscript", value: $0) }
            ?? URLQueryItem(name: "readerNavigation", value: String(navigation))]
        components.fragment = fragment
        return components.url!
    }

    static func isPublication(_ url: URL) -> Bool {
        url.scheme == scheme && url.host == host && url.port == nil && url.user == nil
    }

    /// The archive path a publication address names.
    static func path(of url: URL) -> String {
        String((URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? url.path).dropFirst())
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, Self.isPublication(url), (task.request.httpMethod ?? "GET") == "GET" else {
            return deny(task)
        }
        let path = Self.path(of: url)
        do {
            let type = book.mediaType(path)
            var data = try book.read(path)
            let html = type == "text/html" || type == "application/xhtml+xml"
            if html {
                let style = style()
                data = Data(ReaderHtml.readable(String(decoding: data, as: UTF8.self), settings: style.settings, layout: style.layout,
                                                columns: style.columns, zoomInCSS: true).utf8)
            }
            let headers = [
                "Content-Type": html ? "text/html; charset=utf-8" : type,
                "Content-Length": String(data.count),
                "Content-Security-Policy": Self.contentSecurityPolicy,
                "X-Content-Type-Options": "nosniff",
            ]
            task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
            task.didReceive(data)
            task.didFinish()
        } catch {
            deny(task)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private func deny(_ task: any WKURLSchemeTask) {
        guard let url = task.request.url,
              let response = HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"]) else {
            return task.didFailWithError(URLError(.resourceUnavailable))
        }
        task.didReceive(response)
        task.didReceive(Data("Resource unavailable".utf8))
        task.didFinish()
    }
}

enum BookWebContent {
    /// A sandboxed configuration for one book. Publication scripts never run. The shared reader
    /// engine and the small iOS helper below run in the app's own content world.
    static func configuration(book: EpubBook, style: @escaping () -> (settings: ReaderSettings, layout: ResolvedReaderLayout, columns: Int)) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(BookSchemeHandler(book: book, style: style), forURLScheme: BookSchemeHandler.scheme)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        // An iPad asks for pages as a desktop does, and then shrinks one that is wider than the
        // view. A chapter in columns is, so its text came out at two thirds of its size.
        if UIDevice.current.userInterfaceIdiom == .pad { configuration.defaultWebpagePreferences.preferredContentMode = .mobile }
        configuration.websiteDataStore = .nonPersistent()
        ReaderEngine.install(in: configuration.userContentController)
        configuration.userContentController.addUserScript(helper)
        return configuration
    }

    /// What iOS must ask the page itself, because WKWebView has no hit-test API: the link under a
    /// tap, the highlight under it, and the words of the paragraph a long press picked.
    static let helper = WKUserScript(source: """
        (function() {
          if (window.CSR) return;
          window.CSR = {
            // The link and the highlight at a viewport point, as JSON.
            hit: function(x, y, annotations) {
              const element = document.elementFromPoint(x, y);
              const link = element && element.closest ? element.closest('a[href]') : null;
              let annotation = '';
              if (annotations && window.CloudShelfReader) {
                const word = CloudShelfReader.wordAtPoint(x, y);
                const ids = word >= 0 ? CloudShelfReader.annotationsAt(word) : [];
                if (ids && ids.length) annotation = String(ids[0]);
              }
              return JSON.stringify({ href: link ? link.href : '', annotation: annotation });
            },
            // The word ordinals of the paragraph marked by paragraphAt, with each word's text.
            markedWords: function() {
              const marked = window.CSS && CSS.highlights ? CSS.highlights.get('cs-paragraph') : null;
              if (!marked) return '';
              const words = [];
              marked.forEach(function(range) {
                const node = range.commonAncestorContainer;
                const root = node.nodeType === 1 ? node : node.parentElement;
                if (!root) return;
                const spans = root.matches && root.matches('[data-cs-word]') ? [root] : root.querySelectorAll('[data-cs-word]');
                spans.forEach(function(span) {
                  if (range.intersectsNode(span)) words.push([parseInt(span.getAttribute('data-cs-word'), 10), span.textContent]);
                });
              });
              return JSON.stringify(words);
            },
            // The page holding an anchor a link pointed at, or -1.
            pageOfAnchor: function(id) {
              const target = document.getElementById(id) || document.getElementsByName(id)[0];
              return target && window.CloudShelfReader ? CloudShelfReader.pageOf(target) : -1;
            },
          };
        })();
        """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
}

/// Passes the web view's navigation events to the reader.
final class BookNavigationDelegate: NSObject, WKNavigationDelegate {
    var onFinished: ((URL) -> Void)?
    var onFailed: ((URL?) -> Void)?

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // The reader loads chapters itself. Nothing else may navigate the page.
        guard let url = action.request.url, BookSchemeHandler.isPublication(url), action.navigationType == .other else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = webView.url { onFinished?(url) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        onFailed?(webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        onFailed?(webView.url)
    }
}
