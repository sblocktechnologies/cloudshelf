import Observation
import SwiftUI
import WidgetKit

/// The one theme of the whole app, as on Android (`AppThemeStore` in `ui/theme/AppTheme.kt`): the shelf,
/// the browse screens, the bar, the panels and the readers all wear it. The setting is the readers'
/// own (`ReaderThemeSetting.key`), so a pick in a reader's Display panel recolours the shelf too.
@Observable
final class AppThemeStore {
    static let shared = AppThemeStore()

    private(set) var setting: ReaderThemeSetting
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    private init() {
        setting = Self.read()
        publishLaunchTheme()
        // A reader writes the setting through `@AppStorage`. This picks that up.
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let stored = Self.read()
                if stored != self.setting {
                    self.setting = stored
                    self.publishLaunchTheme()
                }
            }
        }
    }

    private static func read() -> ReaderThemeSetting {
        UserDefaults.standard.string(forKey: ReaderThemeSetting.key).flatMap(ReaderThemeSetting.init(rawValue:)) ?? .followSystem
    }

    func write(_ next: ReaderThemeSetting) {
        setting = next
        UserDefaults.standard.set(next.rawValue, forKey: ReaderThemeSetting.key)
        publishLaunchTheme()
    }

    /// Tells the widgets the saved theme, so their links start the app on that theme's launch
    /// screen. See `LaunchTheme`.
    private func publishLaunchTheme() {
        let name = setting.theme?.rawValue
        guard LaunchTheme.saved != name else { return }
        LaunchTheme.saved = name
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The next setting in Android's order, wrapping. The More panel's Theme row steps with it.
    static func next(after setting: ReaderThemeSetting) -> ReaderThemeSetting {
        let all = ReaderThemeSetting.allCases
        return all[((all.firstIndex(of: setting) ?? 0) + 1) % all.count]
    }

    /// Follow System is Midnight when the system is dark, else Daylight.
    var theme: ReaderTheme { setting.resolve(systemDark: SystemAppearance.shared.isDark) }
    var colors: AppColors { AppColors(theme) }
}

extension EnvironmentValues {
    /// The current theme's colours. The root view sets it.
    @Entry var appColors = AppColors(.midnight)
}

extension View {
    /// Wears the app theme: colours in the environment, the tint, and light or dark system controls.
    func appThemed() -> some View {
        let colors = AppThemeStore.shared.colors
        return environment(\.appColors, colors)
            .tint(colors.primary)
            .foregroundStyle(colors.onSurface)
            .preferredColorScheme(colors.isDark ? .dark : .light)
    }
}

/// The filter chips under the More panel's Theme row, and in a reader's Display panel
/// (`AppThemePicker` in `AppTheme.kt`): one sideways-scrolling line, one chip per setting.
struct AppThemeChips: View {
    @Environment(\.appColors) private var colors

    var body: some View {
        let store = AppThemeStore.shared
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ReaderThemeSetting.allCases) { setting in
                    let selected = setting == store.setting
                    Button { store.write(setting) } label: {
                        // A label only, as Android's chip here: the fill alone marks the choice.
                        Text(setting.label).shelfText(.labelLarge)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .foregroundStyle(selected ? colors.onSecondaryContainer : colors.onSurfaceVariant)
                            .background(selected ? colors.secondaryContainer : .clear, in: RoundedRectangle(cornerRadius: ShelfShape.small))
                            .overlay {
                                if !selected { RoundedRectangle(cornerRadius: ShelfShape.small).strokeBorder(colors.outlineVariant) }
                            }
                    }
                    .buttonStyle(.plain)
                    .inputFocus { store.write(setting) }
                    .accessibilityLabel(setting.label)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("theme-\(setting.rawValue)")
                }
            }
        }
    }
}
