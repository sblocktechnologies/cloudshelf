import Foundation
import WebKit

/// The reader engine shared with Android, `clients/reader/cloudshelf-reader.js`, bundled as a resource.
/// It is installed as a user script in the app's isolated content world, so publication scripts stay
/// disabled and every call below runs in that same world.
enum ReaderEngine {
    static let library: String = {
        guard let url = Bundle.main.url(forResource: "cloudshelf-reader", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("cloudshelf-reader.js is missing from the app bundle")
            return ""
        }
        return text
    }()

    static var userScript: WKUserScript {
        WKUserScript(source: library, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
    }

    /// Adds the engine to a web view's scripts. Every reader web view installs it through here.
    static func install(in controller: WKUserContentController) {
        #if !os(macOS)
        // A page with no viewport tag is laid out 980 points wide on iOS and shrunk to fit. Books
        // have none, so the page is told to use the view's own width before anything is measured.
        let viewport = """
        (() => { const m = document.createElement('meta'); m.name = 'viewport';
        m.content = 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no';
        document.documentElement.appendChild(m); })();
        """
        controller.addUserScript(WKUserScript(source: viewport, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        #endif
        controller.addUserScript(userScript)
    }

    /// Evaluates one `CloudShelfReader` call and returns its value, or nil when the page is not ready.
    @discardableResult
    static func call(_ expression: String, in webView: WKWebView?) async -> Any? {
        guard let webView else { return nil }
        let script = "window.CloudShelfReader ? (\(expression)) : null"
        return try? await webView.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient)
    }

    static func callString(_ expression: String, in webView: WKWebView?) async -> String? {
        await call(expression, in: webView) as? String
    }

    static func callInt(_ expression: String, in webView: WKWebView?) async -> Int? {
        (await call(expression, in: webView) as? NSNumber)?.intValue
    }
}
