import SwiftUI

/// Search across every collection: titles, series and creators (`SearchScreen` in
/// `CollectionScreens.kt`). It opens from the bar's Search place on any browse screen. An album or a
/// series appears once, as on the shelves. Results recompute on every change of the text.
struct SearchScreen: View {
    @Environment(\.shelfStore) private var store
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    @State private var search = ""
    @State private var results: [ShelfItem] = []
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { proxy in
            let margin: CGFloat = proxy.size.width < 600 ? 16 : 28
            VStack(alignment: .leading, spacing: 0) {
                ShelfSearchField(text: $search, placeholder: "Search your library", focused: $focused)
                    .padding(.horizontal, margin).padding(.vertical, 12)
                if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Search titles, series and creators in every collection.")
                        .shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
                        .padding(32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("search-hint")
                } else if results.isEmpty {
                    NoResults(hasFilters: true) { search = "" }.frame(maxHeight: .infinity)
                } else {
                    Text("\(results.count) found").shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, margin).padding(.bottom, 6)
                        .accessibilityIdentifier("search-count")
                    ScrollView {
                        LazyVStack(spacing: 7) {
                            ForEach(results) { item in
                                MediaDetailRow(item: item) { router?.push(.item(item.id)) }
                            }
                        }
                        .padding(.horizontal, margin).padding(.top, 4).padding(.bottom, 24)
                        .frame(maxWidth: ShelfTokens.maxContentWidth)
                    }
                    .scrollDismissesKeyboard(.immediately)
                }
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: search) { rebuild() }
        .onChange(of: store.allItems) { rebuild() }
        // The field takes the keyboard when the screen opens with nothing typed.
        .task { if search.isEmpty { focused = true } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search-screen")
    }

    private func rebuild() {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        results = query.isEmpty ? [] : ShelfRules.albumFirstItems(store.allItems, query: query)
    }
}
