// Loads one local HTML file in WKWebView (the Mac app's engine) at a fixed size, waits for its
// script to set document.title, and prints the title. Used by test-vertical-ruby-grid.py --webkit.
// Usage: swift tools/webkit-title.swift FILE.html [WIDTH HEIGHT [SHOT.png]]
import AppKit
import WebKit

let args = CommandLine.arguments
let file = URL(fileURLWithPath: args[1])
let width = args.count > 3 ? Double(args[2])! : 700
let height = args.count > 3 ? Double(args[3])! : 800

final class Runner: NSObject, WKNavigationDelegate {
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    var polls = 0
    func start() {
        window.contentView = view
        window.orderBack(nil)
        view.navigationDelegate = self
        view.loadFileURL(file, allowingReadAccessTo: URL(fileURLWithPath: "/"))
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { poll() }
    func poll() {
        view.evaluateJavaScript("document.title") { value, _ in
            let title = value as? String ?? ""
            if title.hasPrefix("RESULT"), args.count > 4 {
                self.view.takeSnapshot(with: nil) { image, _ in
                    if let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                       let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: args[4]))
                    }
                    print(title)
                    exit(0)
                }
                return
            }
            if title.hasPrefix("RESULT") || self.polls > 200 {
                print(title)
                exit(title.hasPrefix("RESULT") ? 0 : 1)
            }
            self.polls += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.poll() }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let runner = Runner()
runner.start()
app.run()
