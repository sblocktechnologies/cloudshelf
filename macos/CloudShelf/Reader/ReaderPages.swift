import Foundation
import SwiftUI

/// How pages flow in the page readers. Page turns pages; Scroll runs them top to bottom. How many pages
/// share the window is a separate choice, `PageSpread`, as on Android since its Spread layout went.
nonisolated enum PageLayout: String, CaseIterable, Identifiable, Sendable {
    case page = "Page", scroll = "Scroll"
    var id: String { rawValue }
}

/// How many pages share the window in Page layout: Android's `PageSpread`, stored under its names.
nonisolated enum PageSpread: String, CaseIterable, Identifiable, Sendable {
    case auto = "AUTO", one = "ONE", two = "TWO"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "Auto"
        case .one: "One"
        case .two: "Two"
        }
    }

    /// Books (EPUB and book PDFs, in both views) share one choice; comics keep their own, as on Android.
    static let bookKey = "reader.pages.book"
    static let comicKey = "reader.pages.comic"
}

/// Android's `ReaderLayoutPolicy` for one window without a hinge: Two needs room for two panes of 240
/// points, and Auto shows two when two facing pages each keep at least 95 percent of the size a single
/// page would have. Text has no page shape of its own, so it is treated as a page 0.6 as wide as tall.
nonisolated enum ReaderPagesRule {
    static let minimumPane = 240.0
    static let facingShare = 0.95
    static let textPageAspect = 0.6

    struct Result: Equatable {
        /// Two pages are shown.
        let showsTwo: Bool
        /// The window has room for two, so the Pages choice changes something here.
        let canShowTwo: Bool
    }

    static func calculate(width: Double, height: Double, pageAspect: Double?, pages: PageSpread) -> Result {
        guard width > 0, height > 0 else { return Result(showsTwo: false, canShowTwo: false) }
        let room = width >= minimumPane * 2
        let fits: Bool
        if let aspect = pageAspect, aspect.isFinite, aspect > 0 {
            fits = min(width / 2 / aspect, height) >= min(width / aspect, height) * facingShare
        } else {
            fits = false
        }
        let want = switch pages {
        case .one: false
        case .two: true
        case .auto: fits
        }
        return Result(showsTwo: room && want, canShowTwo: room)
    }

    /// Text columns on screen for the text reader.
    static func textColumns(width: Double, height: Double, pages: PageSpread) -> Int {
        calculate(width: width, height: height, pageAspect: textPageAspect, pages: pages).showsTwo ? 2 : 1
    }
}

/// Facing pages pair from the first page, 1 and 2, then 3 and 4, as on Android (`ReaderReducer.spreadPages`).
nonisolated func comicSpreads(pageCount: Int) -> [[Int]] {
    guard pageCount > 0 else { return [] }
    return stride(from: 0, to: pageCount, by: 2).map { $0 + 1 < pageCount ? [$0, $0 + 1] : [$0] }
}

/// "3–4" for a pair of pages (numbers from 1), "3" for one.
nonisolated func pageLabel(_ pages: [Int]) -> String {
    guard let first = pages.min(), let last = pages.max() else { return "" }
    return first == last ? "\(first + 1)" : "\(first + 1)–\(last + 1)"
}

/// The layout names in sync records. Android reads PAGE, MANGA and SCROLL, and reads the old Mac's
/// SPREAD as Page; the Mac now writes PAGE or SCROLL and keeps the direction in its own field.
nonisolated enum ReaderSyncMode {
    static func write(_ layout: PageLayout) -> String { layout == .scroll ? "SCROLL" : "PAGE" }

    /// The layout a record asks for, or nil when it carries none (a text view's "TEXT", or nothing).
    static func read(_ mode: String?) -> PageLayout? {
        switch mode {
        case "SCROLL": .scroll
        case "PAGE", "SPREAD", "MANGA": .page
        default: nil
        }
    }

    /// Android's Manga layout reads right to left whatever the direction field says.
    static func forcesRightToLeft(_ mode: String?) -> Bool { mode == "MANGA" }
}

/// Carries the Mac's old layout settings over once: Single, Two Pages and Scroll became Page or Scroll
/// plus the Pages choice, and the EPUB reader's "Two Columns in Wide Windows" became Pages.
nonisolated enum ReaderLayoutMigration {
    static let comicLayoutKey = "comic.pageLayout"
    static let pdfLayoutKey = "pdf.pageLayout"

    static func migrate(_ defaults: UserDefaults = .standard) {
        func carry(old: String, layoutKey: String) -> PageSpread? {
            guard defaults.string(forKey: layoutKey) == nil, let legacy = defaults.string(forKey: old) else { return nil }
            defaults.set(legacy == "Scroll" ? PageLayout.scroll.rawValue : PageLayout.page.rawValue, forKey: layoutKey)
            return switch legacy {
            case "Two Pages": .two
            case "Single": .one
            default: nil
            }
        }
        let comic = carry(old: "comic.layout", layoutKey: comicLayoutKey)
        if defaults.string(forKey: PageSpread.comicKey) == nil, let comic { defaults.set(comic.rawValue, forKey: PageSpread.comicKey) }
        let pdf = carry(old: "pdf.layout", layoutKey: pdfLayoutKey)
        if defaults.string(forKey: PageSpread.bookKey) == nil {
            // The EPUB reader's own switch wins: off kept one column in every window.
            if defaults.object(forKey: "book.twoColumns") != nil && !defaults.bool(forKey: "book.twoColumns") {
                defaults.set(PageSpread.one.rawValue, forKey: PageSpread.bookKey)
            } else if let pdf {
                defaults.set(pdf.rawValue, forKey: PageSpread.bookKey)
            }
        }
    }
}

/// The Pages choice for a reader's display menu, shown only where the window has room for two.
struct PagesPicker: View {
    @Binding var pages: PageSpread

    var body: some View {
        Picker("Pages", selection: $pages) {
            ForEach(PageSpread.allCases) { Text($0.label).tag($0) }
        }
    }
}
