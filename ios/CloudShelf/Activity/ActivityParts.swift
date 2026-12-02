import SwiftUI

/// Pieces the activity screens share (`ActivityScreens.kt`): the kind colours, cards, the cover, a
/// session row, the two bar charts, the heat map and the empty state. Sizes are Android's, in points.
enum ActivityPalette {
    /// The five kind colours. They are the same in every theme.
    static func color(_ kind: ActivityKind) -> Color {
        switch kind {
        case .read: Color(red: 0x70 / 255, green: 0xB7 / 255, blue: 0xFF / 255)
        case .play: Color(red: 0xA7 / 255, green: 0x8B / 255, blue: 0xFA / 255)
        case .watch: Color(red: 0x55 / 255, green: 0xC8 / 255, blue: 0xBD / 255)
        case .listen: Color(red: 0xF2 / 255, green: 0xB7 / 255, blue: 0x63 / 255)
        case .create: Color(red: 0x71 / 255, green: 0xD3 / 255, blue: 0xA7 / 255)
        }
    }
}

extension View {
    /// Names a screen or a card for the UI tests with an element of its own behind it. An identifier
    /// on the container itself would replace the identifiers of everything inside.
    func activityMarker(_ identifier: String) -> some View {
        background { Color.clear.accessibilityElement().accessibilityIdentifier(identifier) }
    }

    /// A filled card with a hairline border, as Android's `Surface` with a `BorderStroke`.
    func activityCard(_ colors: AppColors, radius: CGFloat, border: Color? = nil, bordered: Bool = true) -> some View {
        background(colors.surfaceContainerLow, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                if bordered { RoundedRectangle(cornerRadius: radius).strokeBorder(border ?? colors.outlineVariant) }
            }
    }
}

/// A cover cropped to a fixed box. A session keeps its cover's address, so an item that left the
/// catalog still shows one.
struct ActivityCover: View {
    var url: URL?
    var title: String
    var width: CGFloat
    var height: CGFloat
    var radius: CGFloat

    var body: some View {
        RemoteImage(url: url, maxPixel: 256, contentMode: .fill) { GeneratedCover(title: title) }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .accessibilityHidden(true)
    }

    static func url(_ text: String?) -> URL? {
        guard let text, !text.isEmpty else { return nil }
        return URL(string: text)
    }
}

struct ActivitySectionTitle: View {
    var text: String

    var body: some View {
        Text(text).shelfText(.headlineSmall)
            .padding(.top, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The top bar of the item and editor screens: Back, a title, and one action at the right.
struct ActivityTopBar<Title: View, Trailing: View>: View {
    @ViewBuilder var title: () -> Title
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.shellRouter) private var router

    var body: some View {
        ShellTopBar(onBack: { router?.pop() }) {
            title().frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
    }
}

/// A round icon button of the top bars, 48 points to the touch.
struct ActivityIconButton: View {
    var symbol: String
    var label: String
    var identifier: String
    var tint: Color?
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.foreground))
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(cornerRadius: 24, action: action)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// One session: the day, the title, where it came from and when, its whole time, and a pencil.
struct ActivitySessionRow: View {
    var session: ActivitySession
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        let calendar = ActivityRules.calendar()
        Button(action: action) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(ActivityRules.format(session.startedAt, "EEE", calendar: calendar).uppercased())
                        .shelfText(.labelSmall).foregroundStyle(colors.primary)
                    Text(ActivityRules.format(session.startedAt, "MMM d", calendar: calendar)).shelfText(.labelMedium)
                }
                .frame(width: 58, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    Text(session.itemTitle).shelfText(.titleMedium).lineLimit(1)
                    Text("\(ActivityRules.sourceLabel(session.source)) · \(ActivityRules.format(session.startedAt, "h:mm a", calendar: calendar))")
                        .shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(ActivityRules.duration(session.activeSeconds)).shelfText(.titleMedium)
                Image(systemName: "pencil").font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(width: 17, height: 17).padding(.leading, 9)
            }
            .padding(11)
            .foregroundStyle(colors.onSurface)
            .activityCard(colors, radius: 11, bordered: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(action: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("activity-session-\(session.id)")
    }
}

/// "Daily rhythm": one stacked bar per bucket of the period. A tap on a bar filters the session list.
struct ActivityChart: View {
    var buckets: [ActivityRules.Bucket]
    var onBucket: (ActivityRules.Bucket) -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        let maximum = max(buckets.map(\.seconds).max() ?? 1, 1)
        VStack(spacing: 0) {
            HStack {
                Text("Daily rhythm").shelfText(.titleMedium)
                Spacer(minLength: 8)
                Text("Tap totals below for detail").shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1)
            }
            HStack(alignment: .bottom, spacing: buckets.count > 12 ? 2 : 7) {
                ForEach(Array(buckets.enumerated()), id: \.offset) { index, bucket in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        bar(bucket, maximum: maximum)
                        ActivityBarLabel(text: bucket.label)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 138)
                    .contentShape(Rectangle())
                    .onTapGesture { onBucket(bucket) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(bucket.label): \(ActivityRules.duration(bucket.seconds))")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("activity-bar-\(index)")
                }
            }
            .frame(height: 138)
            .padding(.top, 12)
        }
        .padding(14)
        .activityCard(colors, radius: 15)
        .activityMarker("activity-chart")
    }

    /// The segments stack from the top in the order read, play, watch, listen, create.
    private func bar(_ bucket: ActivityRules.Bucket, maximum: Int) -> some View {
        let height = ActivityRules.barHeight(seconds: bucket.seconds, maximum: maximum, full: 112)
        let kinds = ActivityKind.allCases.filter { (bucket.byKind[$0] ?? 0) > 0 }
        return VStack(spacing: 0) {
            ForEach(kinds, id: \.self) { kind in
                ActivityPalette.color(kind)
                    .frame(height: height * Double(bucket.byKind[kind] ?? 0) / Double(max(bucket.seconds, 1)))
            }
        }
        .frame(minWidth: 3, maxWidth: 28)
        .frame(height: height)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5))
    }
}

/// A bar's label on one line. It may be wider than its bar, as a month's day numbers are.
struct ActivityBarLabel: View {
    var text: String

    @Environment(\.appColors) private var colors

    var body: some View {
        Text(" ").shelfText(.labelSmall)
            .frame(maxWidth: .infinity)
            .overlay { Text(text).shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1).fixedSize() }
    }
}

/// One kind's time in the period.
struct ActivityKindCard: View {
    var kind: ActivityKind
    var seconds: Int

    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle().fill(ActivityPalette.color(kind)).frame(width: 8, height: 8)
                Text(kind.label).shelfText(.labelLarge).foregroundStyle(colors.onSurfaceVariant)
            }
            Text(ActivityRules.duration(seconds)).shelfText(.headlineSmall)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
        .activityCard(colors, radius: 13)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("activity-kind-\(kind.rawValue)")
    }
}

/// A row of "Top week": cover, title, kind, time and its share of the period.
struct ActivityItemRow: View {
    var total: ActivityRules.ItemTotal
    var periodTotal: Int
    var action: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                ActivityCover(url: ActivityCover.url(total.sample.itemCoverUrl), title: total.sample.itemTitle, width: 46, height: 58, radius: 4)
                VStack(alignment: .leading, spacing: 0) {
                    Text(total.sample.itemTitle).shelfText(.titleMedium).lineLimit(1)
                    Text(total.sample.kind.label).shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
                }
                .padding(.horizontal, 11)
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(ActivityRules.duration(total.seconds)).shelfText(.titleMedium)
                    if periodTotal > 0 {
                        Text("\(total.seconds * 100 / periodTotal)%").shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant)
                    }
                }
            }
            .padding(10)
            .foregroundStyle(colors.onSurface)
            .activityCard(colors, radius: 12, bordered: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .inputFocus(cornerRadius: 12, action: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("activity-top-\(total.itemID)")
    }
}

/// "Last 8 weeks": one bar per Monday week, this week last.
struct ActivityTrendChart: View {
    var totals: [Int]

    @Environment(\.appColors) private var colors

    var body: some View {
        let maximum = max(totals.max() ?? 1, 1)
        VStack(spacing: 0) {
            HStack {
                Text("Last 8 weeks").shelfText(.titleMedium)
                Spacer(minLength: 8)
                Text(ActivityRules.duration(totals.reduce(0, +))).shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant)
            }
            HStack(alignment: .bottom, spacing: 12) {
                ForEach(Array(totals.enumerated()), id: \.offset) { index, seconds in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        colors.primary
                            .frame(height: ActivityRules.barHeight(seconds: seconds, maximum: maximum, full: 96))
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 5, topTrailingRadius: 5))
                        ActivityBarLabel(text: index == 7 ? "Now" : "-\(7 - index)")
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Week \(index + 1): \(ActivityRules.duration(seconds))")
                }
            }
            .frame(height: 114)
            .padding(.top, 12)
        }
        .padding(14)
        .activityCard(colors, radius: 15)
        .activityMarker("activity-trend")
    }
}

/// "When you spend time": four parts of the day by the seven days of the week.
struct ActivityHeatMap: View {
    var values: [[Int]]

    @Environment(\.appColors) private var colors

    var body: some View {
        let maximum = max(values.flatMap { $0 }.max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 6) {
            Text("When you spend time").shelfText(.titleMedium)
            ForEach(Array(ActivityRules.heatMapRows.enumerated()), id: \.offset) { row, label in
                HStack(spacing: 5) {
                    Text(label).shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: 58, alignment: .leading)
                    ForEach(0..<7, id: \.self) { column in
                        let seconds = values[row][column]
                        RoundedRectangle(cornerRadius: 4)
                            .fill(colors.primary.opacity(ActivityRules.heatAlpha(seconds: seconds, maximum: maximum)))
                            .frame(maxWidth: .infinity).frame(height: 17)
                            .accessibilityLabel("\(label): \(ActivityRules.duration(seconds))")
                    }
                }
            }
            HStack(spacing: 5) {
                ForEach(Array(["M", "T", "W", "T", "F", "S", "S"].enumerated()), id: \.offset) { _, day in
                    Text(day).shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant).frame(maxWidth: .infinity)
                }
            }
            .padding(.leading, 63)
            .accessibilityHidden(true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .activityCard(colors, radius: 15)
        .activityMarker("activity-heat-map")
    }
}

/// Shown when there are no sessions at all.
struct ActivityEmpty: View {
    var onAdd: () -> Void

    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "chart.bar").font(.system(size: 22)).foregroundStyle(colors.primary)
            Text("No activity yet").shelfText(.headlineSmall)
            Text("Open something from your shelf or add time manually.").shelfText(.bodyLarge)
                .foregroundStyle(colors.onSurfaceVariant).multilineTextAlignment(.center)
            Button(action: onAdd) {
                Label("Add time", systemImage: "plus").shelfText(.labelLarge)
                    .padding(.horizontal, 24).frame(height: 40)
                    .foregroundStyle(colors.onPrimary)
                    .background(colors.primary, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("activity-empty-add")
        }
        .padding(38)
        .frame(maxWidth: .infinity)
        .activityMarker("activity-empty")
    }
}
