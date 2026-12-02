import SwiftUI
import UIKit

/// Material 3 colour roles, as Android's schemes name them.
nonisolated enum ColorRole: String, CaseIterable, Sendable {
    case primary, onPrimary, primaryContainer, onPrimaryContainer, inversePrimary,
         secondary, onSecondary, secondaryContainer, onSecondaryContainer,
         tertiary, onTertiary, tertiaryContainer, onTertiaryContainer,
         background, onBackground, surface, onSurface, surfaceVariant, onSurfaceVariant,
         surfaceTint, inverseSurface, inverseOnSurface, surfaceDim, surfaceBright,
         surfaceContainerLowest, surfaceContainerLow, surfaceContainer, surfaceContainerHigh, surfaceContainerHighest,
         outline, outlineVariant, error, onError, errorContainer, onErrorContainer, scrim
}

/// One theme's full colour scheme: the same five schemes as Android (`ui/theme/AppTheme.kt` and
/// `CloudShelfTheme.kt`). The reading page is `background` and its ink is `onBackground`, so they match
/// `ReaderTheme.pageHex` and `inkHex`.
nonisolated struct AppColors: Equatable, Sendable {
    let theme: ReaderTheme

    init(_ theme: ReaderTheme) { self.theme = theme }

    /// 0xRRGGBB
    func hex(_ role: ColorRole) -> UInt32 {
        let row = Self.row(role)
        switch theme {
        case .daylight: return row.0
        case .midnight: return row.1
        case .paper: return row.2
        case .eink: return row.3
        case .night: return row.4
        }
    }

    func color(_ role: ColorRole) -> Color {
        let value = hex(role)
        return Color(
            .sRGB,
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255,
            opacity: 1
        )
    }

    var isDark: Bool { theme.isDark }

    /// E-ink screens ghost when a page slides, so this theme always turns pages without animation.
    var staticTurns: Bool { theme == .eink }

    var primary: Color { color(.primary) }
    var onPrimary: Color { color(.onPrimary) }
    var primaryContainer: Color { color(.primaryContainer) }
    var onPrimaryContainer: Color { color(.onPrimaryContainer) }
    var inversePrimary: Color { color(.inversePrimary) }
    var secondary: Color { color(.secondary) }
    var onSecondary: Color { color(.onSecondary) }
    var secondaryContainer: Color { color(.secondaryContainer) }
    var onSecondaryContainer: Color { color(.onSecondaryContainer) }
    var tertiary: Color { color(.tertiary) }
    var onTertiary: Color { color(.onTertiary) }
    var tertiaryContainer: Color { color(.tertiaryContainer) }
    var onTertiaryContainer: Color { color(.onTertiaryContainer) }
    var background: Color { color(.background) }
    var onBackground: Color { color(.onBackground) }
    var surface: Color { color(.surface) }
    var onSurface: Color { color(.onSurface) }
    var surfaceVariant: Color { color(.surfaceVariant) }
    var onSurfaceVariant: Color { color(.onSurfaceVariant) }
    var surfaceTint: Color { color(.surfaceTint) }
    var inverseSurface: Color { color(.inverseSurface) }
    var inverseOnSurface: Color { color(.inverseOnSurface) }
    var surfaceDim: Color { color(.surfaceDim) }
    var surfaceBright: Color { color(.surfaceBright) }
    var surfaceContainerLowest: Color { color(.surfaceContainerLowest) }
    var surfaceContainerLow: Color { color(.surfaceContainerLow) }
    var surfaceContainer: Color { color(.surfaceContainer) }
    var surfaceContainerHigh: Color { color(.surfaceContainerHigh) }
    var surfaceContainerHighest: Color { color(.surfaceContainerHighest) }
    var outline: Color { color(.outline) }
    var outlineVariant: Color { color(.outlineVariant) }
    var error: Color { color(.error) }
    var onError: Color { color(.onError) }
    var errorContainer: Color { color(.errorContainer) }
    var onErrorContainer: Color { color(.onErrorContainer) }
    var scrim: Color { color(.scrim) }

    /// WCAG contrast ratio between two roles.
    func contrast(_ a: ColorRole, _ b: ColorRole) -> Double {
        Self.contrast(hex(a), hex(b))
    }

    /// WCAG contrast ratio between two 0xRRGGBB colours, from 1 to 21.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let first = luminance(a)
        let second = luminance(b)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private static func luminance(_ hex: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let value = Double(channel & 0xff) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(hex >> 16) + 0.7152 * linear(hex >> 8) + 0.0722 * linear(hex)
    }

    /// One role in every theme, in the order Daylight, Midnight, Paper, E-ink, Night.
    ///
    /// Android's Daylight and Midnight schemes leave eight roles unset. Those take the Material 3
    /// baseline values of `lightColorScheme()` and `darkColorScheme()` in Compose Material3 1.3.1
    /// (compose-bom 2024.12.01), and are marked "Material default" below. `surfaceTint` defaults to
    /// the scheme's own `primary`.
    private static func row(_ role: ColorRole) -> (UInt32, UInt32, UInt32, UInt32, UInt32) {
        switch role {
        case .primary: (0x0B57D0, 0x8AB4FF, 0x6B5030, 0x20201E, 0xD8B67C)
        case .onPrimary: (0xFFFFFF, 0x002D67, 0xFFFFFF, 0xF2F2EF, 0x33260F)
        case .primaryContainer: (0xD9E7FF, 0x0B3D91, 0xEBD9B8, 0xD0D0CB, 0x5C4722)
        case .onPrimaryContainer: (0x071B3E, 0xD9E7FF, 0x2E2110, 0x1A1A18, 0xF3DFB8)
        // Material default in Daylight and Midnight.
        case .inversePrimary: (0xD0BCFF, 0x6750A4, 0xD8B67C, 0xE6E6E2, 0x6B5030)
        case .secondary: (0x35658C, 0x91C9F2, 0x65573F, 0x3A3A36, 0xCDBE9F)
        case .onSecondary: (0xFFFFFF, 0x12354E, 0xFFFFFF, 0xF2F2EF, 0x352D1C)
        case .secondaryContainer: (0xD5E9F8, 0x244B68, 0xDCC59A, 0x2E2E2B, 0x6E5A34)
        case .onSecondaryContainer: (0x102B40, 0xD5E9F8, 0x2B2212, 0xF2F2EF, 0xF7EACB)
        case .tertiary: (0x246B4F, 0x71D3A7, 0x2A6344, 0x2C4A3A, 0x8FD0AA)
        case .onTertiary: (0xFFFFFF, 0x08271B, 0xFFFFFF, 0xFFFFFF, 0x0B2A1B)
        // Material default in Daylight and Midnight.
        case .tertiaryContainer: (0xFFD8E4, 0x633B48, 0xCFE3CF, 0xD0D0CB, 0x28483A)
        // Material default in Daylight and Midnight.
        case .onTertiaryContainer: (0x31111D, 0xFFD8E4, 0x0F2A1B, 0x1A1A18, 0xC9EBD6)
        case .background: (0xF7F9FD, 0x07111F, 0xF6F0E4, 0xF2F2EF, 0x2B2926)
        case .onBackground: (0x101828, 0xEAF1FA, 0x332F29, 0x20201E, 0xE7DDC9)
        case .surface: (0xFCFDFF, 0x0D1828, 0xF9F4EA, 0xF5F5F2, 0x2F2C29)
        case .onSurface: (0x101828, 0xEAF1FA, 0x332F29, 0x20201E, 0xE7DDC9)
        case .surfaceVariant: (0xE5EAF2, 0x243247, 0xE0D4BD, 0xD8D8D3, 0x4D4740)
        case .onSurfaceVariant: (0x505A68, 0xBAC5D4, 0x5C5346, 0x454541, 0xCFC4B0)
        // Material default in Daylight and Midnight: the scheme's primary.
        case .surfaceTint: (0x0B57D0, 0x8AB4FF, 0x6B5030, 0x20201E, 0xD8B67C)
        // Material default in Daylight and Midnight.
        case .inverseSurface: (0x322F35, 0xE6E0E9, 0x37332F, 0x2E2E2B, 0xE7DDC9)
        // Material default in Daylight and Midnight.
        case .inverseOnSurface: (0xF5EFF7, 0x322F35, 0xF6F0E4, 0xF2F2EF, 0x2B2926)
        // Material default in Daylight and Midnight.
        case .surfaceDim: (0xDED8E1, 0x141218, 0xDCCFB7, 0xD5D5D0, 0x211F1D)
        // Material default in Daylight and Midnight.
        case .surfaceBright: (0xFEF7FF, 0x3B383E, 0xFFFBF3, 0xFFFFFF, 0x4A443E)
        case .surfaceContainerLowest: (0xFFFFFF, 0x050C16, 0xFFFBF3, 0xFFFFFF, 0x211F1D)
        case .surfaceContainerLow: (0xF1F5FA, 0x091422, 0xF0E8D8, 0xE9E9E5, 0x33302C)
        case .surfaceContainer: (0xEBF0F7, 0x0D1929, 0xEBE1CE, 0xE4E4E0, 0x37332F)
        case .surfaceContainerHigh: (0xE3E9F2, 0x152237, 0xE4D9C3, 0xDDDDD9, 0x403B36)
        case .surfaceContainerHighest: (0xDAE2ED, 0x1C2B42, 0xDCCFB7, 0xD5D5D0, 0x4A443E)
        case .outline: (0x6E7887, 0x8793A5, 0x7D715F, 0x5E5E59, 0x9C917F)
        case .outlineVariant: (0xC5CEDA, 0x34445A, 0xCFC2AA, 0xB9B9B4, 0x5A534B)
        case .error: (0xB3261E, 0xFFB4AB, 0xA8281E, 0x7A1F17, 0xFFB4AB)
        // Material default in Daylight and Midnight.
        case .onError: (0xFFFFFF, 0x601410, 0xFFFFFF, 0xFFFFFF, 0x561E19)
        case .errorContainer: (0xF9DEDC, 0x68201D, 0xF3D9D2, 0xE2D3D0, 0x68201D)
        case .onErrorContainer: (0x410E0B, 0xFFDAD5, 0x410E0B, 0x3B0B07, 0xFFDAD5)
        case .scrim: (0x000000, 0x000000, 0x000000, 0x000000, 0x000000)
        }
    }
}

/// Android's type scale (`shelfTypography`), plus the Material defaults the app uses. Sizes are Android's
/// sp as points. Display and headline styles are serif (New York), the rest are the system sans-serif.
nonisolated struct ShelfTextStyle: Sendable, Equatable {
    let size: CGFloat
    let lineHeight: CGFloat
    let weight: Font.Weight
    let tracking: CGFloat
    let serif: Bool
    /// The system text style whose Dynamic Type curve this style follows.
    let relativeTo: Font.TextStyle

    static let displaySmall = ShelfTextStyle(size: 36, lineHeight: 39, weight: .regular, tracking: -0.3, serif: true, relativeTo: .largeTitle)
    static let headlineLarge = ShelfTextStyle(size: 27, lineHeight: 31, weight: .semibold, tracking: -0.15, serif: true, relativeTo: .title)
    static let headlineMedium = ShelfTextStyle(size: 22, lineHeight: 27, weight: .medium, tracking: 0, serif: true, relativeTo: .title2)
    static let headlineSmall = ShelfTextStyle(size: 19, lineHeight: 23, weight: .medium, tracking: 0, serif: true, relativeTo: .title3)
    static let titleLarge = ShelfTextStyle(size: 17, lineHeight: 22, weight: .semibold, tracking: 0, serif: false, relativeTo: .headline)
    static let titleMedium = ShelfTextStyle(size: 15, lineHeight: 20, weight: .semibold, tracking: 0, serif: false, relativeTo: .subheadline)
    /// Material 3 default: Android's scale does not set it.
    static let titleSmall = ShelfTextStyle(size: 14, lineHeight: 20, weight: .medium, tracking: 0.1, serif: false, relativeTo: .subheadline)
    static let bodyLarge = ShelfTextStyle(size: 15, lineHeight: 21, weight: .regular, tracking: 0, serif: false, relativeTo: .body)
    static let bodyMedium = ShelfTextStyle(size: 13, lineHeight: 18, weight: .regular, tracking: 0, serif: false, relativeTo: .footnote)
    /// Material 3 default: Android's scale does not set it.
    static let bodySmall = ShelfTextStyle(size: 12, lineHeight: 16, weight: .regular, tracking: 0.4, serif: false, relativeTo: .caption)
    static let labelLarge = ShelfTextStyle(size: 13, lineHeight: 18, weight: .medium, tracking: 0, serif: false, relativeTo: .footnote)
    static let labelMedium = ShelfTextStyle(size: 11, lineHeight: 15, weight: .medium, tracking: 0.55, serif: false, relativeTo: .caption2)
    static let labelSmall = ShelfTextStyle(size: 10, lineHeight: 13, weight: .medium, tracking: 1.5, serif: false, relativeTo: .caption2)

    /// The font at the current Dynamic Type size. It is read when the view is built, so prefer
    /// `shelfText(_:)` on a view, which follows a size change while the view is on screen.
    var font: Font { font(size: UIFontMetrics(forTextStyle: uiTextStyle).scaledValue(for: size)) }

    /// The font at a size that is already scaled.
    func font(size: CGFloat) -> Font {
        .system(size: size, weight: weight, design: serif ? .serif : .default)
    }

    /// Space to add between lines so they sit `lineHeight` apart. A system font's own line is about
    /// 1.2 times its size.
    var lineSpacing: CGFloat { max(0, lineHeight - size * 1.2) }

    private var uiTextStyle: UIFont.TextStyle {
        switch relativeTo {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}

/// Draws its content in one style of the scale, scaled with Dynamic Type.
private struct ShelfTextModifier: ViewModifier {
    let style: ShelfTextStyle
    @ScaledMetric private var scale: CGFloat

    init(style: ShelfTextStyle) {
        self.style = style
        // A metric of 1 becomes the Dynamic Type factor for the style's text style.
        _scale = ScaledMetric(wrappedValue: 1, relativeTo: style.relativeTo)
    }

    func body(content: Content) -> some View {
        content
            .font(style.font(size: style.size * scale))
            .tracking(style.tracking * scale)
            .lineSpacing(style.lineSpacing * scale)
    }
}

extension View {
    /// Applies font, tracking and line spacing (line height less the font's own line, never negative).
    func shelfText(_ style: ShelfTextStyle) -> some View {
        modifier(ShelfTextModifier(style: style))
    }
}

extension Text {
    /// Font and tracking only, for places that need a `Text` back. Called on a `Text`, this one wins
    /// over the view version, so it adds no line spacing.
    func shelfText(_ style: ShelfTextStyle) -> Text {
        font(style.font).tracking(style.tracking)
    }
}

/// Corner radii: Android's `shelfShapes`, and the card and panel tokens.
nonisolated enum ShelfShape {
    static let extraSmall: CGFloat = 6
    static let small: CGFloat = 8
    static let medium: CGFloat = 10
    static let large: CGFloat = 14
    static let extraLarge: CGFloat = 18
    static let card: CGFloat = 6
    static let panel: CGFloat = 14
}

/// Shared geometry, with Android's `CloudShelfTokens` names and values (dp as points).
nonisolated enum ShelfTokens {
    static let space1: CGFloat = 4
    static let space2: CGFloat = 8
    static let space3: CGFloat = 12
    static let space4: CGFloat = 16
    static let space5: CGFloat = 20
    static let space6: CGFloat = 24
    static let space8: CGFloat = 32
    static let compactMargin: CGFloat = 16
    static let mediumMargin: CGFloat = 24
    static let expandedMargin: CGFloat = 32
    static let controlHeight: CGFloat = 44
    static let cardRadius: CGFloat = 6
    static let panelRadius: CGFloat = 14
    static let maxContentWidth: CGFloat = 1200

    /// 16 under 600, 24 under 840, else 32.
    static func margin(width: CGFloat) -> CGFloat {
        width < 600 ? compactMargin : width < 840 ? mediumMargin : expandedMargin
    }

    static func isCompact(width: CGFloat) -> Bool { width < 600 }
}
