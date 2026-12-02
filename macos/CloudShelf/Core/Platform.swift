// The seam between the Mac and iOS apps. Shared code uses these names instead of AppKit or
// UIKit ones, so most files need no `#if`. Importing the platform's kit here covers the module.
#if os(macOS)
@_exported import AppKit
#else
@_exported import UIKit
import UIKit.UIGestureRecognizerSubclass
#endif
import AVFoundation
import SwiftUI
import WebKit

#if os(macOS)
typealias PlatformImage = NSImage
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
typealias PlatformView = NSView
typealias PlatformWindow = NSWindow
#else
typealias PlatformImage = UIImage
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
typealias PlatformView = UIView
typealias PlatformWindow = UIWindow
#endif

// MARK: Images

nonisolated extension PlatformImage {
    /// An image one point per pixel, so `size` is the pixel size on both platforms.
    convenience init(pixels cg: CGImage) {
        #if os(macOS)
        self.init(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        #else
        self.init(cgImage: cg, scale: 1, orientation: .up)
        #endif
    }

    var platformCGImage: CGImage? {
        #if os(macOS)
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        cgImage
        #endif
    }

    var pngRepresentation: Data? {
        #if os(macOS)
        platformCGImage.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        #else
        pngData()
        #endif
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

// MARK: Colours

#if !os(macOS)
/// AppKit's names for what UIColor spells differently, so shared code reads the same.
extension UIColor {
    convenience init(srgbRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }

    func blended(withFraction fraction: CGFloat, of other: UIColor) -> UIColor? {
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        guard getRed(&r1, green: &g1, blue: &b1, alpha: &a1), other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else { return nil }
        let f = min(max(fraction, 0), 1)
        return UIColor(red: r1 + (r2 - r1) * f, green: g1 + (g2 - g1) * f, blue: b1 + (b2 - b1) * f, alpha: a1 + (a2 - a1) * f)
    }
}
#endif

// MARK: Drawing

/// Drawing into an image with AppKit's conventions on both platforms: one point per pixel,
/// the origin at the bottom left, and the current fill colour set with `setFill()`.
enum Drawing {
    static func image(size: CGSize, _ draw: @escaping (CGRect) -> Void) -> PlatformImage {
        #if os(macOS)
        return NSImage(size: size, flipped: false) { rect in
            draw(rect)
            return true
        }
        #else
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            renderer.cgContext.translateBy(x: 0, y: size.height)
            renderer.cgContext.scaleBy(x: 1, y: -1)
            draw(CGRect(origin: .zero, size: size))
        }
        #endif
    }

    static var context: CGContext? {
        #if os(macOS)
        NSGraphicsContext.current?.cgContext
        #else
        UIGraphicsGetCurrentContext()
        #endif
    }

    static func fill(_ rect: CGRect) {
        #if os(macOS)
        rect.fill()
        #else
        UIRectFill(rect)
        #endif
    }

    /// Evenly spaced colours across `rect`. The angle is in degrees, counterclockwise from the x axis.
    static func gradient(_ colors: [PlatformColor], in rect: CGRect, angle: CGFloat) {
        #if os(macOS)
        NSGradient(colors: colors)?.draw(in: rect, angle: angle)
        #else
        guard let context, let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                                     colors: colors.map(\.cgColor) as CFArray, locations: nil) else { return }
        let radians = angle * .pi / 180
        let (dx, dy) = (cos(radians), sin(radians))
        let reach = (abs(dx) * rect.width + abs(dy) * rect.height) / 2
        context.saveGState()
        context.clip(to: rect)
        context.drawLinearGradient(gradient, start: CGPoint(x: rect.midX - dx * reach, y: rect.midY - dy * reach),
                                   end: CGPoint(x: rect.midX + dx * reach, y: rect.midY + dy * reach), options: [])
        context.restoreGState()
        #endif
    }

    /// Wrapped text from the top of `rect`.
    static func text(_ text: NSAttributedString, in rect: CGRect) {
        #if os(macOS)
        text.draw(with: rect, options: [.usesLineFragmentOrigin])
        #else
        // UIKit lays text out downward, so the rect is turned back over for the draw.
        guard let context else { return }
        context.saveGState()
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        text.draw(with: rect, options: [.usesLineFragmentOrigin], context: nil)
        context.restoreGState()
        #endif
    }

    /// One line with its bottom left corner at `point`.
    static func text(_ text: NSAttributedString, at point: CGPoint) {
        #if os(macOS)
        text.draw(at: point)
        #else
        guard let context else { return }
        context.saveGState()
        context.translateBy(x: 0, y: point.y + text.size().height)
        context.scaleBy(x: 1, y: -1)
        text.draw(at: CGPoint(x: point.x, y: 0))
        context.restoreGState()
        #endif
    }
}

extension ImageRenderer {
    var platformImage: PlatformImage? {
        #if os(macOS)
        nsImage
        #else
        uiImage
        #endif
    }
}

// MARK: Views

/// One representable for both kits. A conforming view writes `makePlatformView` and
/// `updatePlatformView`; the extensions below hand them to SwiftUI under each kit's names.
#if os(macOS)
protocol PlatformViewRepresentable: NSViewRepresentable where NSViewType == ViewType {
    associatedtype ViewType: NSView
    func makePlatformView(context: Context) -> ViewType
    func updatePlatformView(_ view: ViewType, context: Context)
}

extension PlatformViewRepresentable {
    func makeNSView(context: Context) -> ViewType { makePlatformView(context: context) }
    func updateNSView(_ nsView: ViewType, context: Context) { updatePlatformView(nsView, context: context) }
}
#else
protocol PlatformViewRepresentable: UIViewRepresentable where UIViewType == ViewType {
    associatedtype ViewType: UIView
    func makePlatformView(context: Context) -> ViewType
    func updatePlatformView(_ view: ViewType, context: Context)
}

extension PlatformViewRepresentable {
    func makeUIView(context: Context) -> ViewType { makePlatformView(context: context) }
    func updateUIView(_ uiView: ViewType, context: Context) { updatePlatformView(uiView, context: context) }
}
#endif

extension WKWebView {
    /// Lets the SwiftUI view behind the page show through, so the reader theme is the page colour.
    func clearBackground() {
        #if os(macOS)
        setValue(false, forKey: "drawsBackground")
        #else
        isOpaque = false
        backgroundColor = .clear
        scrollView.backgroundColor = .clear
        #endif
    }

    /// Sets what `prefers-color-scheme` is for the page, whatever the system setting.
    func setAppearance(dark: Bool) {
        #if os(macOS)
        let name: NSAppearance.Name = dark ? .darkAqua : .aqua
        if appearance?.name != name { appearance = NSAppearance(named: name) }
        #else
        overrideUserInterfaceStyle = dark ? .dark : .light
        #endif
    }
}

extension PlatformView {
    func setPlatformAccessibilityLabel(_ label: String) {
        #if os(macOS)
        setAccessibilityLabel(label)
        #else
        isAccessibilityElement = true
        accessibilityLabel = label
        #endif
    }
}

// MARK: System services

#if !os(macOS)
private final class BackgroundWork {
    var id = UIBackgroundTaskIdentifier.invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Sees every touch of a window begin and takes none: it fails at once, cancels nothing and
/// neither blocks nor waits for another recognizer.
final class InteractionWatch: UIGestureRecognizer {
    static var action: () -> Void = {}

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        Self.action()
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
#endif

enum Platform {
    /// What interface text calls the device the app runs on, as in "On this Mac".
    nonisolated static let device: String = {
        #if os(macOS)
        "Mac"
        #else
        isPad ? "iPad" : "iPhone"
        #endif
    }()

    #if !os(macOS)
    /// From the hardware model name, so it can be read off the main actor. The simulator names
    /// its model in the environment.
    nonisolated static let isPad: Bool = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated.hasPrefix("iPad") }
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return machine.hasPrefix("iPad")
    }()
    #endif

    /// Starts a new device ID. Other devices read the prefix to name the kind of device.
    nonisolated static let deviceIDPrefix: String = {
        #if os(macOS)
        "mac-"
        #else
        // Android writes a plain UUID. The prefix lets the Mac and other iPhones and iPads name the device.
        isPad ? "ipad-" : "iphone-"
        #endif
    }()

    /// This device's ID under one defaults key: `sync.device` for progress, game saves and
    /// annotations, `activity.device` for activity sessions. Android keeps two IDs the same way.
    ///
    /// A stored ID is never replaced, whatever its prefix, as on Android. The prefix is only a
    /// label for other devices, and a new ID would cut this device off from the game states it
    /// made. Only a value the server would refuse is thrown away.
    nonisolated static func deviceID(defaultsKey: String, defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: defaultsKey), isDeviceID(id) { return id }
        let id = deviceIDPrefix + UUID().uuidString.lowercased()
        defaults.set(id, forKey: defaultsKey)
        return id
    }

    /// The server's rule for a sync device ID: 1 to 128 of ASCII letters, digits, `_` and `-`.
    /// Its activity rule (any 1 to 128 bytes) is wider.
    nonisolated static func isDeviceID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 95 || byte == 45
        }
    }

    /// Asks the system for time to finish `name` after the app leaves the screen. Call the result
    /// when the work ends. The Mac needs no such time.
    static func beginBackgroundWork(_ name: String) -> () -> Void {
        #if os(macOS)
        return {}
        #else
        let work = BackgroundWork()
        work.id = UIApplication.shared.beginBackgroundTask(withName: name) { work.end() }
        return { work.end() }
        #endif
    }

    /// Calls `action` when a touch begins anywhere in the app's windows, whichever view takes it.
    /// Android's `onUserInteraction` for the activity trackers. The Mac's readers call their tracker themselves.
    static func watchInteractions(_ action: @escaping () -> Void) {
        #if !os(macOS)
        InteractionWatch.action = action
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] where window.gestureRecognizers?.contains(where: { $0 is InteractionWatch }) != true {
                window.addGestureRecognizer(InteractionWatch())
            }
        }
        #endif
    }

    /// iOS plays audio with the silent switch on, and in the background, only in the playback category.
    static func prepareAudioPlayback() {
        #if !os(macOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        #endif
    }

    /// The pixel height of the tallest screen, so a page is never decoded larger than it can show.
    static var tallestScreenPixels: CGFloat {
        #if os(macOS)
        NSScreen.screens.map { $0.frame.height * $0.backingScaleFactor }.max() ?? 2000
        #else
        max(UIScreen.main.nativeBounds.width, UIScreen.main.nativeBounds.height)
        #endif
    }

    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    static func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    /// Whether Option is held, which makes a notebook drag erase.
    static var optionKeyDown: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }

    /// The pressure of the stylus stroke being drawn, when a tablet reports one.
    /// The iOS notebook editor reads Apple Pencil pressure in its own ink view, not here.
    static var stylusPressure: Double? {
        #if os(macOS)
        if let event = NSApp.currentEvent, event.subtype == .tabletPoint, event.pressure > 0 { return Double(event.pressure) }
        #endif
        return nil
    }

    static var reduceMotion: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }
}

// MARK: Windows

extension AppModel {
    /// The Mac opens a reader in its own window. iOS has one window, so its root view
    /// presents the reader over the shelf.
    func showReader(_ itemID: String, openWindow: OpenWindowAction) {
        #if os(macOS)
        openWindow(id: "reader", value: itemID)
        #else
        presentedReaderID = itemID
        #endif
    }

    func showNowPlaying(openWindow: OpenWindowAction) {
        #if os(macOS)
        openWindow(id: "now-playing")
        #else
        showsNowPlaying = true
        #endif
    }

    /// Closes the reader the caller is in, before it opens the next item.
    func closeReader(dismissWindow: DismissWindowAction) {
        #if os(macOS)
        dismissWindow()
        #else
        presentedReaderID = nil
        #endif
    }
}

extension View {
    /// The smallest size of a Mac window's content. An iOS screen has the size it has.
    func windowMinSize(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: width, minHeight: height)
        #else
        self
        #endif
    }

    /// The size of a popover or sheet. Fixed on the Mac; on iOS it is the size the panel asks
    /// for, and a narrow screen may give it less.
    func panelSize(width: CGFloat, height: CGFloat? = nil) -> some View {
        #if os(macOS)
        frame(width: width, height: height)
        #else
        frame(minWidth: 0, idealWidth: width, maxWidth: .infinity, idealHeight: height)
        #endif
    }
}

// MARK: Control styles

extension View {
    /// Every choice visible at once: radio buttons on the Mac, an inline list on iOS.
    func radioPickerStyle() -> some View {
        #if os(macOS)
        pickerStyle(.radioGroup)
        #else
        pickerStyle(.inline)
        #endif
    }
}

/// A button that looks like a link in text. AppKit has the style; iOS gets the accent colour.
struct PlatformLinkButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        #if os(macOS)
        Button(configuration).buttonStyle(.link)
        #else
        Button(configuration).buttonStyle(.plain).foregroundStyle(.tint)
        #endif
    }
}

extension PrimitiveButtonStyle where Self == PlatformLinkButtonStyle {
    static var platformLink: PlatformLinkButtonStyle { PlatformLinkButtonStyle() }
}
