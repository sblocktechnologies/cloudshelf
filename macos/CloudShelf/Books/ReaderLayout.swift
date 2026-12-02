import Foundation

// The text reader's layout rules, a port of Android's `feature/books/ReaderLayout.kt` and
// `ReaderSettings.kt`. Both Apple apps resolve a book's writing mode and page direction with them,
// so a book reads the same way on every device.

nonisolated enum EpubWritingMode: String, Sendable {
    case horizontalTB = "horizontal_tb"
    case verticalRL = "vertical_rl"
}

/// The way pages advance. Right to left for vertical Japanese and for books that declare it.
nonisolated enum PageProgression: String, Sendable {
    case ltr, rtl
}

/// What a publication says about its own layout (`EpubLayoutHints`).
nonisolated struct EpubLayoutHints: Equatable, Sendable {
    var language: String? = nil
    var writingMode: EpubWritingMode? = nil
    var pageProgression: PageProgression? = nil
}

/// The per-book Page layout choice, stored under Android's values.
nonisolated enum ReaderLayoutSelection: String, CaseIterable, Identifiable, Sendable {
    case bookDefault = "book"
    case horizontal = "horizontal"
    case verticalJapanese = "vertical-ja"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bookDefault: "Book default"
        case .horizontal: "Horizontal"
        case .verticalJapanese: "Vertical Japanese"
        }
    }

    /// The line under the chips in Display.
    var caption: String {
        switch self {
        case .bookDefault: "Uses the publication's language, writing mode, and page direction."
        case .horizontal: "Uses horizontal lines and keeps the book's page direction when declared."
        case .verticalJapanese: "Japanese lines run top to bottom and pages advance right to left."
        }
    }

    static func fromStored(_ value: String?) -> ReaderLayoutSelection {
        value.flatMap(ReaderLayoutSelection.init(rawValue:)) ?? .bookDefault
    }

    /// The key of a book's choice (`ReaderLayoutPreferences.key`).
    static func key(itemID: String) -> String { "readerLayout.\(itemID)" }
}

nonisolated struct ResolvedReaderLayout: Equatable, Sendable {
    var writingMode: EpubWritingMode
    var pageProgression: PageProgression

    var vertical: Bool { writingMode == .verticalRL }
    /// Part of page-count cache keys and page-note identities, for example `vertical_rl|rtl`.
    var signature: String { "\(writingMode.rawValue)|\(pageProgression.rawValue)" }

    static let horizontal = ResolvedReaderLayout(writingMode: .horizontalTB, pageProgression: .ltr)
    static let verticalJapanese = ResolvedReaderLayout(writingMode: .verticalRL, pageProgression: .rtl)

    /// Android's `resolveReaderLayout`. Book default trusts a declared writing mode; without one,
    /// only Japanese with right-to-left pages reads as vertical. A declared direction always stands.
    static func resolve(_ selection: ReaderLayoutSelection, hints: EpubLayoutHints) -> ResolvedReaderLayout {
        switch selection {
        case .horizontal:
            return ResolvedReaderLayout(writingMode: .horizontalTB, pageProgression: hints.pageProgression ?? .ltr)
        case .verticalJapanese:
            return .verticalJapanese
        case .bookDefault:
            let language = hints.language?.lowercased()
            let japanese = language == "ja" || (language?.hasPrefix("ja-") ?? false)
            let writingMode = hints.writingMode ?? (japanese && hints.pageProgression == .rtl ? .verticalRL : .horizontalTB)
            let progression = hints.pageProgression ?? (writingMode == .verticalRL ? .rtl : .ltr)
            return ResolvedReaderLayout(writingMode: writingMode, pageProgression: progression)
        }
    }

    /// The one writing mode a stylesheet or chapter declares, or nil when it declares none or
    /// more than one (`declaredWritingMode`).
    static func declaredWritingMode(_ source: String) -> EpubWritingMode? {
        let withoutComments = source.replacing(/(?s)\/\*.*?\*\//, with: "")
        let values = Set(withoutComments.matches(of: /(?i)(?:-webkit-|-epub-)?writing-mode\s*:\s*(vertical-rl|horizontal-tb)/).map { $0.output.1.lowercased() })
        guard values.count == 1 else { return nil }
        return values.first == "vertical-rl" ? .verticalRL : .horizontalTB
    }
}

nonisolated enum ReaderFont: String, CaseIterable, Identifiable, Sendable {
    case serif = "serif"
    case sansSerif = "sans"

    var id: String { rawValue }
    var label: String { self == .serif ? "Serif" : "Sans" }
    var cssFamily: String { self == .serif ? "serif" : "sans-serif" }

    static func fromStored(_ value: Any?) -> ReaderFont { (value as? String).flatMap(ReaderFont.init(rawValue:)) ?? .serif }
}

/// How the text reader draws a book (`ReaderSettings`). The theme is the app's, not a reader
/// preference. One profile serves every book.
nonisolated struct ReaderSettings: Equatable, Sendable {
    var theme: ReaderTheme = .paper
    var textZoom = 110
    var lineHeightPercent = 145
    var pageMarginPx = 32
    var font = ReaderFont.serif
    var animationEnabled = true
    var rsvpWordsPerMinute = RsvpMath.defaultWpm
    /// A small page number in the page's bottom margin, in both readers.
    var pageNumber = true

    static let minTextZoom = 70, maxTextZoom = 200
    static let minLineHeight = 120, maxLineHeight = 200
    static let minPageMargin = 16, maxPageMargin = 64
    static let lineHeightChoices = [125, 145, 165, 185]
    static let pageMarginChoices = [20, 26, 32, 40, 48]
    static let bodyFontPx = 20
    /// A bottom margin that holds the page number with a little room above it.
    static let pageNumberMarginPx = 24

    /// E-ink always turns pages without animation, whatever the setting.
    var effectiveAnimationEnabled: Bool { animationEnabled && theme != .eink }
    var lineHeight: Double { Double(lineHeightPercent) / 100 }
    /// What changes a page's picture, for a page note's identity.
    var noteSignature: String { "\(theme.rawValue)|\(textZoom)|\(lineHeightPercent)|\(pageMarginPx)|\(font.rawValue)" }

    /// Vertical line pitch in whole CSS pixels before text zoom (`verticalLinePitchPx`).
    var verticalLinePitchPx: Int { max(Int((Double(Self.bodyFontPx) * lineHeight).rounded()), 1) }

    func normalized() -> ReaderSettings {
        var copy = self
        copy.textZoom = min(max(textZoom, Self.minTextZoom), Self.maxTextZoom)
        copy.lineHeightPercent = min(max(lineHeightPercent, Self.minLineHeight), Self.maxLineHeight)
        copy.pageMarginPx = min(max(pageMarginPx, Self.minPageMargin), Self.maxPageMargin)
        copy.rsvpWordsPerMinute = RsvpMath.normalized(rsvpWordsPerMinute)
        return copy
    }

    /// The next lower or higher of a stepper's choices (`adjacentChoice`).
    static func adjacentChoice(_ choices: [Int], current: Int, direction: Int) -> Int {
        direction < 0 ? (choices.last { $0 < current } ?? choices[0]) : (choices.first { $0 > current } ?? choices[choices.count - 1])
    }

    // Android's keys in its `epub_reader` preferences.
    static let textZoomKey = "textZoom", lineHeightKey = "lineHeightPercent", pageMarginKey = "pageMarginPx"
    static let fontKey = "fontFamily", pageAnimationKey = "pageAnimation", rsvpKey = "rsvpWordsPerMinute", pageNumberKey = "pageNumber"
    static let settingKeys: Set<String> = [textZoomKey, lineHeightKey, pageMarginKey, fontKey, pageAnimationKey, rsvpKey, pageNumberKey]

    var preferenceValues: [String: Any] {
        [Self.textZoomKey: textZoom, Self.lineHeightKey: lineHeightPercent, Self.pageMarginKey: pageMarginPx, Self.fontKey: font.rawValue,
         Self.pageAnimationKey: animationEnabled, Self.rsvpKey: rsvpWordsPerMinute, Self.pageNumberKey: pageNumber]
    }

    /// Missing and mistyped values fall back to the defaults; numbers are clamped.
    static func from(preferenceValues values: [String: Any], theme: ReaderTheme = .paper) -> ReaderSettings {
        // A Bool bridges to NSNumber and would read as an Int, so the types are told apart by hand.
        func int(_ key: String) -> Int? {
            guard let number = values[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number.intValue
        }
        func bool(_ key: String) -> Bool? {
            guard let number = values[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
        return ReaderSettings(theme: theme, textZoom: int(textZoomKey) ?? 110, lineHeightPercent: int(lineHeightKey) ?? 145,
                              pageMarginPx: int(pageMarginKey) ?? 32, font: .fromStored(values[fontKey]),
                              animationEnabled: bool(pageAnimationKey) ?? true, rsvpWordsPerMinute: int(rsvpKey) ?? RsvpMath.defaultWpm,
                              pageNumber: bool(pageNumberKey) ?? true).normalized()
    }
}

/// How many text pages share the screen, and whether the Pages setting can change that here
/// (`textPagesOnScreen`). Sizes are in points, which equal Android's dp.
nonisolated struct TextPagesLayout: Equatable, Sendable {
    var columns: Int
    var canShowTwo: Bool

    static func onScreen(width: Double, height: Double, pages: PageSpread) -> TextPagesLayout {
        let result = ReaderPagesRule.calculate(width: width, height: height, pageAspect: ReaderPagesRule.textPageAspect, pages: pages)
        return TextPagesLayout(columns: result.showsTwo ? 2 : 1, canShowTwo: result.canShowTwo)
    }
}

/// The page label for a screen of the text reader (`textPageLabel`). With two pages up a screen is a
/// pair, so screen 2 reads "3–4". The total is pages, not screens.
nonisolated func textPageLabel(_ screen: Int, columns: Int) -> String {
    columns == 2 ? "\(screen * 2 - 1)–\(screen * 2)" : "\(screen)"
}
