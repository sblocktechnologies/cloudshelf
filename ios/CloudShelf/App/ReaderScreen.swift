import SwiftUI

/// A reader or player over the whole screen, with Close where the Mac has the window's close button.
struct ReaderScreen: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @AppStorage(ReaderThemeSetting.key) private var theme = ReaderThemeSetting.followSystem

    /// The bars float over the page here, so they take the reader theme's light or dark with it.
    /// Video and notebooks have no theme and stay dark.
    private var scheme: ColorScheme {
        guard item.type == .book || item.type == .comic || item.type == .unknown else { return .dark }
        return theme.resolve(systemDark: SystemAppearance.shared.isDark).isDark ? .dark : .light
    }

    var body: some View {
        NavigationStack {
            ItemReader(item: item)
                .navigationTitle(item.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { app.presentedReaderID = nil }
                    }
                }
        }
        .preferredColorScheme(scheme)
    }
}

extension ShellRouter {
    /// A reader's Shelf place (`Context.openShelf()` on Android): save first, then call this. It
    /// closes the reader and shows the shelf itself.
    func returnToShelf(app: AppModel) {
        app.presentedReaderID = nil
        showShelf()
    }
}
