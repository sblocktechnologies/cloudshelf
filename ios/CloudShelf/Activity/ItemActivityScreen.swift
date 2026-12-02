import SwiftUI

/// `activity/item/{id}`: one item's time (`ItemActivityScreen` in `ActivityScreens.kt`). An album
/// covers every one of its tracks and a series every episode. An item that has left the catalog
/// still shows, from what its sessions kept.
struct ItemActivityScreen: View {
    let itemID: String

    @Environment(AppModel.self) private var app
    @Environment(\.shelfStore) private var store
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors

    var body: some View {
        let calendar = ActivityRules.calendar()
        let today = Date()
        let object = store.shelfObject(itemID)
        let ids = Self.itemIDs(itemID, object: object, members: object.map(store.members(of:)) ?? [])
        let sessions = app.activity.visible.filter { ids.contains($0.itemId) }.sorted { ($0.startedAt, $1.id) > ($1.startedAt, $0.id) }
        let sample = sessions.first
        let title = object?.title ?? sample?.itemTitle ?? "Activity"
        let month = ActivityRules.total(sessions, in: ActivityRules.range(.month, anchor: today, calendar: calendar))
        let all = sessions.reduce(0) { $0 + $1.activeSeconds }
        let average = sessions.isEmpty ? 0 : all / sessions.count
        // Time is added to the item the screen was opened for, which for an album is one of its tracks.
        let addID = itemID
        VStack(spacing: 0) {
            ActivityTopBar {
                VStack(alignment: .leading, spacing: 0) {
                    Text("ITEM ACTIVITY").shelfText(.labelSmall).foregroundStyle(colors.primary)
                    Text(title).shelfText(.titleMedium).lineLimit(1).accessibilityIdentifier("item-activity-title")
                }
            } trailing: {
                ActivityIconButton(symbol: "plus", label: "Add time", identifier: "item-activity-add") { router?.push(.activityAdd(addID)) }
            }
            ScrollView {
                LazyVStack(spacing: 12) {
                    HStack(spacing: 0) {
                        ActivityCover(url: object?.coverURL ?? ActivityCover.url(sample?.itemCoverUrl), title: title, width: 92, height: 116, radius: 7)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("THIS MONTH").shelfText(.labelSmall).foregroundStyle(colors.primary)
                            Text(ActivityRules.duration(month)).shelfText(.headlineLarge).accessibilityIdentifier("item-activity-month")
                            Text("\(ActivityRules.duration(all)) all time").shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant)
                                .accessibilityIdentifier("item-activity-all")
                        }
                        .padding(.leading, 18)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 8) {
                        metric("\(sessions.count)", "SESSIONS")
                        metric(ActivityRules.duration(average), "AVERAGE")
                        metric("\(ActivityRules.streak(sessions, today: today, calendar: calendar)) days", "STREAK")
                    }
                    ActivityTrendChart(totals: ActivityRules.weeklyTrend(sessions, today: today, calendar: calendar))
                    if sessions.count >= 3 { ActivityHeatMap(values: ActivityRules.heatMap(sessions, calendar: calendar)) }
                    ActivitySectionTitle(text: "Recent sessions")
                    ForEach(sessions) { session in
                        ActivitySessionRow(session: session) { router?.push(.activityEdit(session.id)) }
                    }
                    if sessions.isEmpty { ActivityEmpty { router?.push(.activityAdd(addID)) } }
                }
                .padding(16)
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .activityMarker("item-activity-screen")
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(spacing: 0) {
            Text(value).shelfText(.titleMedium).lineLimit(1)
            Text(label).shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant)
        }
        .padding(.vertical, 11).padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .activityCard(colors, radius: 11)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("item-activity-\(label.lowercased())")
    }

    /// The ids whose sessions count here: an album's tracks, a series' episodes, else the one item.
    /// An id the catalog no longer has stands for itself.
    static func itemIDs(_ id: String, object: ShelfItem?, members: [ShelfItem]) -> Set<String> {
        let ids = Set(members.map(\.id))
        return ids.isEmpty ? [id] : ids
    }
}
