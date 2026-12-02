import SwiftUI

/// The colours the reader's own controls use, by Android's Material role names, as CSS-style hex
/// strings. The bar and its panels are the app's (`Chrome/ShelfBar.swift`); these are for the controls
/// inside them that only readers have.
nonisolated struct ReaderChromeColors: Equatable, Sendable {
    let primary, onPrimary, secondaryContainer, onSecondaryContainer: String
    let background, onBackground, surface, onSurface, surfaceVariant, onSurfaceVariant: String
    let surfaceContainerLow, outline, error: String

    /// Read from the app's one colour table (`AppColors`), so the two never drift apart.
    static func of(_ theme: ReaderTheme) -> ReaderChromeColors {
        let colors = AppColors(theme)
        func hex(_ role: ColorRole) -> String { String(format: "#%06X", colors.hex(role)) }
        return ReaderChromeColors(primary: hex(.primary), onPrimary: hex(.onPrimary), secondaryContainer: hex(.secondaryContainer),
                                  onSecondaryContainer: hex(.onSecondaryContainer), background: hex(.background), onBackground: hex(.onBackground),
                                  surface: hex(.surface), onSurface: hex(.onSurface), surfaceVariant: hex(.surfaceVariant),
                                  onSurfaceVariant: hex(.onSurfaceVariant), surfaceContainerLow: hex(.surfaceContainerLow),
                                  outline: hex(.outline), error: hex(.error))
    }
}

extension ReaderTheme {
    var chrome: ReaderChromeColors { .of(self) }
}

extension EnvironmentValues {
    /// The theme the reader chrome is drawn in. Readers set it at their root.
    @Entry var readerChromeTheme: ReaderTheme = .daylight
}

/// A titled card that holds one group of controls (`ReaderControlGroup`).
struct ReaderControlGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.readerChromeTheme) private var theme

    var body: some View {
        let colors = theme.chrome
        VStack(alignment: .leading, spacing: 10) {
            Text(title).shelfText(.labelLarge).foregroundStyle(Color(hex: colors.primary))
            content
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: colors.surfaceVariant).opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// A chip that is one of a set of choices (Material's `FilterChip`).
struct ReaderChip: View {
    let label: String
    let selected: Bool
    var fill = false
    var description: String? = nil
    let action: () -> Void
    @Environment(\.readerChromeTheme) private var theme

    var body: some View {
        let colors = theme.chrome
        Button(action: action) {
            HStack(spacing: 6) {
                if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
                Text(label).shelfText(.labelLarge).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: 32)
            .foregroundStyle(Color(hex: selected ? colors.onSecondaryContainer : colors.onSurfaceVariant))
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8).fill(Color(hex: colors.secondaryContainer))
                } else {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: colors.outline), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(action: action)
        .accessibilityLabel(description ?? label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// A labelled value with minus and plus buttons (`SettingStepper`).
struct ReaderStepper: View {
    let label: String
    let value: String
    let decreaseEnabled: Bool
    let increaseEnabled: Bool
    let onDecrease: () -> Void
    let onIncrease: () -> Void
    var decreaseDescription: String? = nil
    var increaseDescription: String? = nil
    @Environment(\.readerChromeTheme) private var theme

    var body: some View {
        let ink = Color(hex: theme.chrome.onSurface)
        HStack(spacing: 0) {
            Text(label).shelfText(.titleSmall).frame(maxWidth: .infinity, alignment: .leading)
            button("−", enabled: decreaseEnabled, description: decreaseDescription ?? "Decrease \(label.lowercased())", action: onDecrease)
            Text(value).shelfText(.labelLarge).frame(minWidth: 64)
                .accessibilityIdentifier("stepper-\(label.lowercased())")
            button("+", enabled: increaseEnabled, description: increaseDescription ?? "Increase \(label.lowercased())", action: onIncrease)
        }
        .frame(minHeight: 52)
        .foregroundStyle(ink)
    }

    private func button(_ glyph: String, enabled: Bool, description: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph).font(.system(size: 22)).frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.38)
        .inputFocus(enabled: enabled, action: action)
        .accessibilityLabel(description)
    }
}

/// A setting that is on or off, with a line saying which. The whole row toggles it (`ReaderSwitchRow`).
struct ReaderSwitchRow: View {
    let title: String
    let checked: Bool
    var subtitle: String? = nil
    var enabled = true
    let onChange: (Bool) -> Void
    @Environment(\.readerChromeTheme) private var theme

    var body: some View {
        let colors = theme.chrome
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).shelfText(.titleSmall).foregroundStyle(Color(hex: colors.onSurface))
                Text(subtitle ?? (checked ? "On" : "Off")).shelfText(.bodySmall).foregroundStyle(Color(hex: colors.onSurfaceVariant))
            }
            .padding(.vertical, 6)
            Spacer()
            Toggle(title, isOn: Binding(get: { checked }, set: onChange)).labelsHidden().tint(Color(hex: colors.primary)).disabled(!enabled)
        }
        .contentShape(Rectangle())
        .onTapGesture { if enabled { onChange(!checked) } }
        .inputFocus(enabled: enabled) { onChange(!checked) }
    }
}

/// The small page number in the page's bottom margin (`ReaderPageNumber`). A tap on it shows the bar.
struct ReaderPageNumberPill: View {
    let text: String
    let description: String
    let action: () -> Void
    @Environment(\.readerChromeTheme) private var theme

    var body: some View {
        Button(action: action) {
            Text(text).shelfText(.labelSmall).lineLimit(1)
                .foregroundStyle(theme.ink.opacity(0.72))
                .padding(.horizontal, 8).padding(.vertical, 1)
                .background(theme.page.opacity(0.78), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(description)
        .accessibilityHint("Show the bar")
        .accessibilityIdentifier("page-number")
    }
}

/// The slider in the place strip, through the whole document, in pages from 0 to `last`
/// (`ReaderPlaceSlider`). While it is dragged `onPreview` gets the page it would land on; the reader
/// moves only on release. It runs the way the pages do: right to left for vertical Japanese and manga.
struct ReaderPlaceSlider: View {
    let value: Int
    let last: Int
    let rightToLeft: Bool
    var enabled = true
    let onPreview: (Int?) -> Void
    let onCommit: (Int) -> Void
    @State private var target: Int?
    @Environment(\.readerChromeTheme) private var theme

    var body: some View {
        if last > 0 {
            Slider(value: Binding(get: { Double(min(max(target ?? value, 0), last)) }, set: { newValue in
                let page = min(max(Int(newValue.rounded()), 0), last)
                target = page
                onPreview(page)
            }), in: 0...Double(last)) { editing in
                guard !editing else { return }
                if let target { onCommit(target) }
                target = nil
                onPreview(nil)
            }
            .tint(Color(hex: theme.chrome.primary))
            .disabled(!enabled)
            .frame(height: 40)
            .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            .accessibilityLabel("Page slider")
            .accessibilityIdentifier("page-slider")
        }
    }
}
