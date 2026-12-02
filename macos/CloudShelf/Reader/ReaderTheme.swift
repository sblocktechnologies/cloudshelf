import Observation
import SwiftUI

/// The reading page's look, the same five themes as Android's app theme (`ui/theme/AppTheme.kt`), with
/// the same names and the same page, ink and accent colours. On the Mac only the reading page wears it:
/// the window chrome and the shelf keep following macOS, as Mac apps do. One setting serves every
/// reader (EPUB, a PDF's pages and its text, the space around comic pages).
nonisolated enum ReaderTheme: String, CaseIterable, Identifiable, Sendable {
    case daylight, midnight, paper, eink, night
    var id: String { rawValue }

    var label: String {
        switch self {
        case .daylight: "Daylight"
        case .midnight: "Midnight"
        case .paper: "Paper"
        case .eink: "E-ink"
        case .night: "Night"
        }
    }

    var isDark: Bool { self == .midnight || self == .night }

    /// The page: Android's scheme `background`.
    var pageHex: String {
        switch self {
        case .daylight: "#F7F9FD"
        case .midnight: "#07111F"
        case .paper: "#F6F0E4"
        case .eink: "#F2F2EF"
        case .night: "#2B2926"
        }
    }

    /// Body text on the page: Android's scheme `onBackground`.
    var inkHex: String {
        switch self {
        case .daylight: "#101828"
        case .midnight: "#EAF1FA"
        case .paper: "#332F29"
        case .eink: "#20201E"
        case .night: "#E7DDC9"
        }
    }

    /// Links, the spoken word and the selection on the page.
    var accentHex: String {
        switch self {
        case .daylight: "#0B57D0"
        case .midnight: "#8AB4FF"
        case .paper: "#765A36"
        case .eink: "#3A3A36"
        case .night: "#C9A66B"
        }
    }

    @MainActor var page: Color { Color(hex: pageHex) }
    @MainActor var ink: Color { Color(hex: inkHex) }
    @MainActor var accent: Color { Color(hex: accentHex) }

    /// The page and ink as 0...1 components, for recolouring PDF pages.
    var pageRGB: RGB { RGB(hex: pageHex) }
    var inkRGB: RGB { RGB(hex: inkHex) }

    /// Search marks on the page, as Android paints them: E-ink uses solid greys, the rest amber.
    var searchColorsJSON: String {
        self == .eink
            ? ##"{"match":"rgba(0,0,0,.16)","current":"#2b2b28","ink":"#ffffff"}"##
            : ##"{"match":"rgba(255,201,77,.42)","current":"rgba(255,138,61,.78)","ink":"#1d1b16"}"##
    }
}

nonisolated struct RGB: Equatable, Sendable {
    var r: Double, g: Double, b: Double

    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    init(hex: String) {
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        r = Double((value >> 16) & 0xff) / 255
        g = Double((value >> 8) & 0xff) / 255
        b = Double(value & 0xff) / 255
    }
}

/// What the person picked: one theme, or Daylight and Midnight with macOS.
nonisolated enum ReaderThemeSetting: String, CaseIterable, Identifiable, Sendable {
    case followSystem = "follow_system"
    case daylight, midnight, paper, eink, night
    var id: String { rawValue }

    static let key = "reader.theme"
    /// The Mac readers' own theme before this one: Dark, Sepia or Light.
    static let legacyKey = "book.theme"

    var theme: ReaderTheme? { ReaderTheme(rawValue: rawValue) }
    var label: String { theme?.label ?? "Follow System" }

    func resolve(systemDark: Bool) -> ReaderTheme { theme ?? (systemDark ? .midnight : .daylight) }

    /// The old Mac reader theme's nearest match. Dark (#18181A page, #DCDAD5 ink) is closer to Night
    /// (#2B2926, #E7DDC9) than to Midnight (#07111F, #EAF1FA): near-neutral grey with warm off-white ink,
    /// against navy with blue-white ink. Sepia is Paper and Light is Daylight.
    static func carriedOver(legacy: String?) -> ReaderThemeSetting? {
        switch legacy {
        case "Dark": .night
        case "Sepia": .paper
        case "Light": .daylight
        default: nil
        }
    }

    /// The setting to start with: the saved one, else the old reader theme, else follow macOS.
    static func initial(stored: String?, legacy: String?) -> ReaderThemeSetting {
        stored.flatMap(ReaderThemeSetting.init(rawValue:)) ?? carriedOver(legacy: legacy) ?? .followSystem
    }

    /// Saves the carried-over choice once, so the readers' `@AppStorage` sees it. The old key is left.
    static func migrate(_ defaults: UserDefaults = .standard) {
        let stored = defaults.string(forKey: key)
        guard stored.flatMap(ReaderThemeSetting.init(rawValue:)) == nil else { return }
        let initial = initial(stored: nil, legacy: defaults.string(forKey: legacyKey))
        if initial != .followSystem { defaults.set(initial.rawValue, forKey: key) }
    }
}

/// Whether macOS is in dark mode, for Follow System. The app's windows pin their own appearance, so this
/// reads the application's, which follows System Settings.
@Observable
final class SystemAppearance {
    static let shared = SystemAppearance()
    private(set) var isDark: Bool
    private var observation: NSObject?

    private init() {
        isDark = Self.read()
        #if os(macOS)
        observation = NSApplication.shared.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.isDark = Self.read() }
        }
        #else
        // The setting can only change while the app is in the background.
        observation = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.isDark = Self.read() }
        } as? NSObject
        #endif
    }

    private static func read() -> Bool {
        #if os(macOS)
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        #else
        UIScreen.main.traitCollection.userInterfaceStyle == .dark
        #endif
    }
}

/// The theme choice for a reader's display menu. The same control, with the same names, in every reader.
struct ReaderThemePicker: View {
    @AppStorage(ReaderThemeSetting.key) private var setting = ReaderThemeSetting.followSystem

    var body: some View {
        Picker("Theme", selection: $setting) {
            ForEach(ReaderThemeSetting.allCases) { Text($0.label).tag($0) }
        }
    }
}

/// Reads the one theme setting and resolves Follow System against macOS.
@propertyWrapper
struct CurrentReaderTheme: DynamicProperty {
    @AppStorage(ReaderThemeSetting.key) private var setting = ReaderThemeSetting.followSystem

    var wrappedValue: ReaderTheme { setting.resolve(systemDark: SystemAppearance.shared.isDark) }
}
