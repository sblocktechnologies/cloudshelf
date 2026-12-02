import SwiftUI

/// The Activity place of the bar (`ActivityOverviewScreen` in `ActivityScreens.kt`): a period, its
/// total, the stacked bars, time by kind, the top items and the sessions. Everything is worked out
/// on the device from the saved sessions, so it shows with no connection.
struct ActivityOverviewScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    /// The period and the anchor day last while the screen does. They are not saved.
    @State private var period = ActivityPeriod.week
    @State private var anchor = Date()
    /// The day of the bar that filters the session list.
    @State private var selectedDay: Date?

    var body: some View {
        let calendar = ActivityRules.calendar()
        let today = Date()
        // Newest first, as Android's list is read.
        let sessions = app.activity.visible.sorted { ($0.startedAt, $1.id) > ($1.startedAt, $0.id) }
        let range = ActivityRules.range(period, anchor: anchor, calendar: calendar)
        let slices = ActivityRules.slices(sessions, in: range)
        let total = slices.reduce(0) { $0 + $1.seconds }
        let previous = ActivityRules.total(sessions, in: ActivityRules.range(period, anchor: ActivityRules.shiftAnchor(period, anchor: anchor, by: -1, calendar: calendar), calendar: calendar))
        var byKind: [ActivityKind: Int] = [:]
        for slice in slices { byKind[slice.session.kind, default: 0] += slice.seconds }
        let kinds = ActivityKind.allCases.filter { (byKind[$0] ?? 0) > 0 }
        let top = ActivityRules.topItems(slices)
        let listed = slices.map(\.session).filter { selectedDay == nil || calendar.startOfDay(for: $0.startedAt) == selectedDay }
        return VStack(spacing: 0) {
            topBar
            ScrollView {
                LazyVStack(spacing: 12) {
                    chooser(range: range, today: today, calendar: calendar)
                    VStack(spacing: 0) {
                        Text("TIME WITH YOUR COLLECTION").shelfText(.labelSmall).foregroundStyle(colors.primary)
                        Text(ActivityRules.duration(total)).shelfText(.displaySmall).padding(.top, 5)
                            .accessibilityIdentifier("activity-total")
                        Text(ActivityRules.headerLine(total: total, previous: previous, sliceCount: slices.count, period: period))
                            .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                            .accessibilityIdentifier("activity-comparison")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    ActivityChart(buckets: ActivityRules.buckets(sessions, period: period, anchor: anchor, calendar: calendar)) { bucket in
                        selectedDay = selectedDay == bucket.date ? nil : bucket.date
                    }
                    if !kinds.isEmpty {
                        VStack(spacing: 9) {
                            ForEach(Array(stride(from: 0, to: kinds.count, by: 2)), id: \.self) { first in
                                HStack(spacing: 9) {
                                    ForEach(kinds[first..<min(first + 2, kinds.count)], id: \.self) { kind in
                                        ActivityKindCard(kind: kind, seconds: byKind[kind] ?? 0)
                                    }
                                }
                            }
                        }
                    }
                    if !top.isEmpty {
                        ActivitySectionTitle(text: "Top \(period.rawValue.lowercased())")
                        ForEach(top.prefix(8), id: \.itemID) { row in
                            ActivityItemRow(total: row, periodTotal: total) { router?.push(.activityItem(row.itemID)) }
                        }
                    }
                    if !listed.isEmpty {
                        ActivitySectionTitle(text: selectedDay.map { "Sessions · \(ActivityRules.format($0, "MMM d", calendar: calendar))" } ?? "Recent sessions")
                            .accessibilityIdentifier("activity-sessions-title")
                        ForEach(listed) { session in
                            ActivitySessionRow(session: session) { router?.push(.activityEdit(session.id)) }
                        }
                    }
                    if sessions.isEmpty { ActivityEmpty { router?.push(.activityAdd(nil)) } }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
            .modifier(KeptScroll(route: .activity))
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: period) { selectedDay = nil }
        .onChange(of: anchor) { selectedDay = nil }
        .task { await app.activity.sync() }
        .activityMarker("activity-screen")
    }

    /// Activity is a place of the bar, so its top bar has no Back.
    private var topBar: some View {
        HStack(spacing: 0) {
            Text("Activity").shelfText(.headlineMedium)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("activity-title")
            Spacer(minLength: 0)
            ActivityIconButton(symbol: "plus", label: "Add time", identifier: "activity-add") { router?.push(.activityAdd(nil)) }
        }
        .padding(.leading, 16).padding(.trailing, 4)
        .frame(minHeight: 64)
        .foregroundStyle(colors.onSurface)
        .background(colors.surfaceContainerLow.ignoresSafeArea(edges: [.top, .horizontal]))
    }

    /// The arrows step the period; the four parts pick its length.
    private func chooser(range: ActivityRules.Range, today: Date, calendar: Calendar) -> some View {
        let isNow = calendar.isDate(anchor, inSameDayAs: today)
        return VStack(spacing: 10) {
            HStack(spacing: 0) {
                stepButton("‹", label: "Previous \(period.rawValue.lowercased())", identifier: "activity-previous") {
                    anchor = ActivityRules.shiftAnchor(period, anchor: anchor, by: -1, calendar: calendar)
                }
                VStack(spacing: 0) {
                    Text(isNow ? "This \(period.rawValue.lowercased())" : period.rawValue).shelfText(.titleMedium)
                        .accessibilityIdentifier("activity-period-name")
                    Text(range.label).shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant)
                        .accessibilityIdentifier("activity-range")
                }
                .frame(maxWidth: .infinity)
                stepButton("›", label: "Next \(period.rawValue.lowercased())", identifier: "activity-next") {
                    anchor = ActivityRules.shiftAnchor(period, anchor: anchor, by: 1, calendar: calendar)
                }
                .disabled(!ActivityRules.canShiftForward(period, anchor: anchor, today: today, calendar: calendar))
            }
            HStack(spacing: 0) {
                ForEach(ActivityPeriod.allCases) { value in
                    Button { period = value } label: {
                        Text(value.rawValue).shelfText(.labelLarge)
                            .padding(.vertical, 9)
                            .frame(maxWidth: .infinity)
                            .background(period == value ? colors.primaryContainer : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(period == value ? colors.onPrimaryContainer : colors.onSurface)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(period == value ? [.isSelected] : [])
                    .accessibilityIdentifier("activity-period-\(value.rawValue.lowercased())")
                }
            }
            .padding(3)
            .background(colors.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.top, 10)
    }

    private func stepButton(_ glyph: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph).shelfText(.headlineMedium)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(ActivityStepStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// Dims a step arrow while it is off.
private struct ActivityStepStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.38)
    }
}
