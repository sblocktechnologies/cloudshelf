import SwiftUI

/// The few things that hold for the whole app: its theme, cloud sync, screen rotation, the server
/// and refreshing the library (`AppMorePanel` in `MainActivity.kt`). There is no other settings screen.
struct MorePanel: View {
    var onServer: () -> Void
    var onRefresh: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @AppStorage(DisplayRotation.key) private var rotationValue = DisplayRotation.followSystem.rawValue

    var body: some View {
        let store = AppThemeStore.shared
        let sync = app.progress
        let rotation = DisplayRotation.from(stored: rotationValue)
        // Like Screen rotation below, a tap on the row steps to the next choice. The chips pick one directly.
        BarPanelRow(icon: "paintpalette", label: "Theme", value: store.setting.label) {
            store.write(AppThemeStore.next(after: store.setting))
        }
        AppThemeChips()
            .padding(.leading, 58).padding(.trailing, 20).padding(.bottom, 6)
        // Over plain HTTP the server offers no sync, so the row only says so.
        BarPanelRow(icon: "icloud.and.arrow.down", label: "Cloud sync",
                    value: !sync.available ? "Unavailable" : sync.enabled ? "On" : "Off", selected: sync.enabled) {
            if sync.available { try? sync.setEnabled(!sync.enabled) }
        }
        Text(sync.message ?? (sync.available ? MorePanel.syncCaption : ProgressSync.unavailableMessage))
            .shelfText(.bodySmall)
            .foregroundStyle(sync.message != nil ? colors.error : colors.onSurfaceVariant)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 58).padding(.trailing, 20).padding(.bottom, 6)
            .accessibilityIdentifier("sync-caption")
        // One tap steps to the next choice.
        BarPanelRow(icon: "rectangle.portrait.rotate", label: "Screen rotation", value: rotation.label) {
            rotationValue = rotation.next.rawValue
            DisplayRotationController.writeAndApply(rotation.next)
        }
        BarPanelRow(icon: "server.rack", label: "Server", value: app.config?.baseURL.host, action: onServer)
        BarPanelRow(icon: "arrow.clockwise", label: "Refresh the library", value: app.isLoading ? "Refreshing…" : nil, action: onRefresh)
    }

    static let syncCaption = "Reading places, notebooks, playback progress and game saves"
}
