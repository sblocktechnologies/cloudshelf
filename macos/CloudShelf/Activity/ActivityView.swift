import Charts
import SwiftUI

nonisolated enum ActivityPeriod: String, CaseIterable, Identifiable, Sendable {
    case day = "Day", week = "Week", month = "Month", year = "Year"
    var id: String { rawValue }

    var component: Calendar.Component {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }

    /// The bar size inside the period: hours of a day, days of a week or month, months of a year.
    var bucket: Calendar.Component {
        switch self {
        case .day: .hour
        case .week, .month: .day
        case .year: .month
        }
    }
}

nonisolated struct ActivityBar: Hashable, Sendable {
    let start: Date
    let kind: ActivityKind
    let seconds: Double
}

nonisolated enum ActivityAnalytics {
    static func interval(of period: ActivityPeriod, containing date: Date, calendar: Calendar) -> DateInterval {
        calendar.dateInterval(of: period.component, for: date) ?? DateInterval(start: date, duration: 86_400)
    }

    /// Active time a session spent inside an interval. Active seconds are spread evenly over the
    /// session's wall-clock span, so a session crossing midnight counts in both days.
    static func seconds(of session: ActivitySession, in interval: DateInterval) -> Double {
        let span = session.endedAt.timeIntervalSince(session.startedAt)
        guard span > 0 else { return interval.contains(session.startedAt) ? Double(session.activeSeconds) : 0 }
        let overlapStart = max(session.startedAt, interval.start)
        let overlapEnd = min(session.endedAt, interval.end)
        guard overlapEnd > overlapStart else { return 0 }
        return Double(session.activeSeconds) * overlapEnd.timeIntervalSince(overlapStart) / span
    }

    static func bars(_ sessions: [ActivitySession], period: ActivityPeriod, containing date: Date, calendar: Calendar) -> [ActivityBar] {
        let range = interval(of: period, containing: date, calendar: calendar)
        var bars: [ActivityBar] = []
        var cursor = range.start
        while cursor < range.end {
            guard let next = calendar.date(byAdding: period.bucket, value: 1, to: cursor) else { break }
            let bucket = DateInterval(start: cursor, end: min(next, range.end))
            for kind in ActivityKind.allCases {
                let total = sessions.filter { $0.kind == kind }.reduce(0) { $0 + seconds(of: $1, in: bucket) }
                if total > 0 { bars.append(ActivityBar(start: cursor, kind: kind, seconds: total)) }
            }
            cursor = next
        }
        return bars
    }
}

struct ActivityView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("activity.period") private var period = ActivityPeriod.week
    @State private var anchor = Date()

    private let calendar = Calendar.current

    var body: some View {
        let sessions = app.activity.visible
        let range = ActivityAnalytics.interval(of: period, containing: anchor, calendar: calendar)
        let inRange = sessions.filter { ActivityAnalytics.seconds(of: $0, in: range) > 0 }
        let total = inRange.reduce(0) { $0 + ActivityAnalytics.seconds(of: $1, in: range) }
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Picker("Period", selection: $period) {
                        ForEach(ActivityPeriod.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 280)
                    Spacer()
                    Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    Text(title(range)).font(.headline).frame(minWidth: 200)
                    Button { step(1) } label: { Image(systemName: "chevron.right") }
                        .disabled(range.end > Date())
                    Button("Today") { anchor = Date() }.fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: 28) {
                    VStack(alignment: .leading) {
                        Text(hours(total)).font(.system(size: 40, weight: .semibold)).monospacedDigit()
                        Text("total").foregroundStyle(.secondary)
                    }
                    ForEach(ActivityKind.allCases, id: \.self) { kind in
                        let seconds = inRange.filter { $0.kind == kind }.reduce(0) { $0 + ActivityAnalytics.seconds(of: $1, in: range) }
                        if seconds > 0 {
                            VStack(alignment: .leading) {
                                Text(hours(seconds)).font(.title3.weight(.medium)).monospacedDigit()
                                Text(kind.label).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Chart(ActivityAnalytics.bars(sessions, period: period, containing: anchor, calendar: calendar), id: \.self) { bar in
                    BarMark(x: .value("Time", bar.start, unit: period.bucket),
                            y: .value("Hours", bar.seconds / 3600))
                        .foregroundStyle(by: .value("Kind", bar.kind.label))
                }
                .chartForegroundStyleScale(domain: ActivityKind.allCases.map(\.label), range: Self.kindColors)
                .chartYAxisLabel("Hours")
                .frame(height: 220)
                if !inRange.isEmpty {
                    Text("Top items").font(.title2.weight(.semibold))
                    topItems(inRange, range: range)
                    Text("Sessions").font(.title2.weight(.semibold))
                    sessionList(inRange)
                } else {
                    ContentUnavailableView("No activity in this period", systemImage: "chart.bar")
                }
            }
            .padding(28)
        }
        .navigationTitle("Activity")
        .task { await app.activity.sync() }
    }

    static let kindColors: [Color] = [Theme.gold, .green, .blue, .pink, .purple]

    private func topItems(_ sessions: [ActivitySession], range: DateInterval) -> some View {
        let grouped = Dictionary(grouping: sessions, by: \.itemId)
            .map { id, list in (id: id, title: list.last?.itemTitle ?? "",
                                cover: list.last?.itemCoverUrl.flatMap { $0.isEmpty ? nil : URL(string: $0) },
                                seconds: list.reduce(0) { $0 + ActivityAnalytics.seconds(of: $1, in: range) }) }
            .sorted { $0.seconds > $1.seconds }
            .prefix(8)
        let longest = grouped.first?.seconds ?? 1
        return VStack(spacing: 8) {
            ForEach(Array(grouped), id: \.id) { row in
                HStack(spacing: 12) {
                    let item = app.item(row.id)
                    // The session keeps its cover so removed editions still show one.
                    RemoteImage(url: item?.cover ?? row.cover, maxPixel: 120) { GeneratedCover(title: row.title) }
                        .frame(width: 34, height: 46).clipShape(RoundedRectangle(cornerRadius: 3))
                    Text(item?.title ?? row.title).lineLimit(1).frame(width: 260, alignment: .leading)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3).fill(Theme.gold.opacity(0.8))
                            .frame(width: geo.size.width * row.seconds / longest)
                    }
                    .frame(height: 10)
                    Text(hours(row.seconds)).monospacedDigit().frame(width: 70, alignment: .trailing)
                }
            }
        }
    }

    private func sessionList(_ sessions: [ActivitySession]) -> some View {
        VStack(spacing: 0) {
            ForEach(sessions.sorted { $0.startedAt > $1.startedAt }) { session in
                HStack {
                    Text(session.startedAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        .frame(width: 170, alignment: .leading)
                    Text(session.kind.label).foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
                    Text(session.itemTitle).lineLimit(1)
                    Spacer()
                    Text(session.deviceId.hasPrefix("mac-") ? "Mac" : "Phone").font(.caption).foregroundStyle(.secondary)
                    Text(hours(Double(session.activeSeconds))).monospacedDigit().frame(width: 70, alignment: .trailing)
                }
                .padding(.vertical, 6)
                .contextMenu {
                    Button("Delete Session", role: .destructive) { app.activity.delete(session) }
                }
                Divider().opacity(0.4)
            }
        }
    }

    private func step(_ delta: Int) {
        anchor = calendar.date(byAdding: period.component, value: delta, to: anchor) ?? anchor
    }

    private func title(_ range: DateInterval) -> String {
        switch period {
        case .day: range.start.formatted(date: .complete, time: .omitted)
        case .week: "\(range.start.formatted(.dateTime.month().day())) – \(range.end.addingTimeInterval(-1).formatted(.dateTime.month().day().year()))"
        case .month: range.start.formatted(.dateTime.month(.wide).year())
        case .year: range.start.formatted(.dateTime.year())
        }
    }

    private func hours(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}
