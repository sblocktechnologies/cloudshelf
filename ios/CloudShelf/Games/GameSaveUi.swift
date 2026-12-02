import SwiftUI

// The shared pieces of the Saves screens, from Android's `GameSaveUi.kt`.

/// What a saved version means to the player. The first match wins.
nonisolated enum SaveStatus: Equatable, Sendable {
    case needsChoice, onServer, backedUp, onDevice, waiting

    var label: String {
        switch self {
        case .needsChoice: "Needs a choice"
        case .onServer: "On server"
        case .backedUp: "Backed up"
        case .onDevice: "On this \(Platform.device)"
        case .waiting: "Waiting to upload"
        }
    }

    var tone: SaveTone {
        switch self {
        case .needsChoice: .warn
        case .backedUp: .good
        case .onServer: .active
        case .onDevice, .waiting: .neutral
        }
    }

    static func of(needsAttention: Bool, local: Bool, acknowledged: Bool, syncEnabled: Bool) -> SaveStatus {
        if needsAttention { return .needsChoice }
        if !local { return .onServer }
        if acknowledged { return .backedUp }
        return syncEnabled ? .waiting : .onDevice
    }
}

/// One row of a game's versions, read once for display (`SaveVersionRow`).
nonisolated struct SaveVersionRow: Identifiable, Hashable, Sendable {
    let source: GameVersionRow
    let status: SaveStatus

    init(_ source: GameVersionRow, syncEnabled: Bool) {
        self.source = source
        status = SaveStatus.of(needsAttention: source.needsAttention, local: source.local, acknowledged: source.acknowledged, syncEnabled: syncEnabled)
    }

    var id: String { source.record.operation }
    var record: SyncRecord { source.record }
    var operation: String { record.operation }
    var slot: String { record.slot }
    var needsAttention: Bool { source.needsAttention }
    var revision: Int64? { source.revision.flatMap { $0 > 0 ? $0 : nil } }
    var roles: [String] { (record.files ?? []).map(\.role) }

    /// The server's time when known, else when this device queued it.
    var time: Date? {
        if let created = source.created, !created.isEmpty,
           let date = ISO8601DateFormatter.fractional.date(from: created) ?? ISO8601DateFormatter().date(from: created) { return date }
        return source.queuedAt
    }

    var fileName: String? {
        (record.files ?? []).first { $0.role != SaveRole.thumbnail.rawValue }.map { ($0.mapping as NSString).lastPathComponent }
    }

    var slotTitle: String { SaveLabels.slot(slot, roles: roles) }
}

nonisolated enum SaveLabels {
    /// The slot without its per-name prefix of 16 hex digits and a dash.
    static func localSlot(_ slot: String) -> String {
        let prefix = slot.prefix(17)
        guard prefix.count == 17, prefix.last == "-", prefix.dropLast().allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return slot }
        return String(slot.dropFirst(17))
    }

    static func slot(_ slot: String, roles: [String] = []) -> String {
        if roles.contains(SaveRole.memoryCard.rawValue) { return "Memory card" }
        let local = localSlot(slot)
        if local == "auto" { return "Auto save state" }
        if local == "manual" { return "Save state" }
        if local.hasPrefix("number-") { return "Save state \(local.dropFirst(7))" }
        if local.hasPrefix("battery-") { return "In-game save" }
        if local == "rtc" { return "Clock data" }
        if local.hasPrefix("memory-card-") { return "Memory card" }
        return local
    }

    static func role(_ role: SaveRole) -> String {
        switch role {
        case .state: "Save state"
        case .battery: "In-game save"
        case .memoryCard: "Memory card"
        case .rtc: "Clock data"
        case .thumbnail: "Screenshot"
        }
    }

    /// Where a version came from, from its record's device ID.
    static func device(_ device: String, own: String?, thisDevice: String = Platform.device) -> String {
        if device == own { return "this \(thisDevice)" }
        if device.hasPrefix("mac-") { return "a Mac" }
        if device.hasPrefix("ipad-") { return "an iPad" }
        if device.hasPrefix("iphone-") || device.hasPrefix("ios-") { return "an iPhone" }
        return "another device"
    }

    static func size(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return "\((bytes + 512) / 1024) KB" }
        return String(format: "%.1f MB", locale: Locale(identifier: "en_US_POSIX"), Double(bytes) / (1024 * 1024))
    }

    /// Relative for a week, to the minute, then the date. "Time unknown" without a time.
    static func time(_ date: Date?, now: Date = Date(), locale: Locale = .current, calendar: Calendar = .current) -> String {
        guard let date else { return "Time unknown" }
        let clock = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let age = now.timeIntervalSince(date)
        if age < 60, age > -60 { return "Just now, \(date.formatted(clock))" }
        if abs(age) < 7 * 86_400 {
            let relative = RelativeDateTimeFormatter()
            relative.unitsStyle = .abbreviated
            relative.locale = locale
            relative.calendar = calendar
            return "\(relative.localizedString(for: date, relativeTo: now)), \(date.formatted(clock))"
        }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    static func versions(_ count: Int) -> String { "\(count) \(count == 1 ? "version" : "versions")" }
}

/// Colour roles for status surfaces, so each state reads the same everywhere.
nonisolated enum SaveTone: Sendable { case good, active, warn, neutral }

extension SaveTone {
    func container(_ colors: AppColors) -> Color {
        switch self {
        case .good: colors.tertiaryContainer
        case .active: colors.primaryContainer
        case .warn: colors.errorContainer
        case .neutral: colors.surfaceContainerHighest
        }
    }

    func content(_ colors: AppColors) -> Color {
        switch self {
        case .good: colors.onTertiaryContainer
        case .active: colors.onPrimaryContainer
        case .warn: colors.onErrorContainer
        case .neutral: colors.onSurfaceVariant
        }
    }
}

struct SaveIconBadge: View {
    let symbol: String
    let tone: SaveTone
    var size: CGFloat = 44
    @Environment(\.appColors) private var colors

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(tone.content(colors))
            .frame(width: size, height: size)
            .background(tone.container(colors), in: Circle())
            .accessibilityHidden(true)
    }
}

struct SaveStatusPill: View {
    let status: SaveStatus
    @Environment(\.appColors) private var colors

    var body: some View {
        Text(status.label)
            .shelfText(.labelMedium)
            .foregroundStyle(status.tone.content(colors))
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(status.tone.container(colors), in: Capsule())
            .fixedSize()
    }
}

/// A grouped block on the Saves screen.
struct SaveSection<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(colors.surfaceContainer, in: RoundedRectangle(cornerRadius: 20))
    }
}

struct SaveSectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    @Environment(\.appColors) private var colors

    var body: some View {
        Text(text).shelfText(.titleMedium).foregroundStyle(colors.onSurface).accessibilityAddTraits(.isHeader)
    }
}

/// A collapsed block for detail most players never need.
struct SaveExpandable<Content: View>: View {
    let title: String
    var subtitle: String?
    let symbol: String
    @ViewBuilder var content: () -> Content
    @State private var open = false
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } label: {
                HStack(spacing: 14) {
                    Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(colors.onSurfaceVariant).frame(width: 24)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).shelfText(.titleMedium).foregroundStyle(colors.onSurface)
                        if let subtitle { Text(subtitle).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down").font(.system(size: 15, weight: .medium)).foregroundStyle(colors.onSurfaceVariant)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .padding(16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(open ? "Collapse" : "Expand")
            .accessibilityIdentifier("saves-expand-\(title)")
            if open {
                VStack(alignment: .leading, spacing: 12, content: content)
                    .padding([.horizontal, .bottom], 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.surfaceContainer, in: RoundedRectangle(cornerRadius: 20))
    }
}

/// The result of the last action: success in green, failure in red, never both.
nonisolated struct SaveNotice: Equatable, Sendable {
    let text: String
    let error: Bool
}

struct SaveNoticeBanner: View {
    let notice: SaveNotice?
    let onDismiss: () -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        if let notice {
            let tone: SaveTone = notice.error ? .warn : .good
            HStack(spacing: 12) {
                Image(systemName: notice.error ? "exclamationmark.circle" : "checkmark.circle").font(.system(size: 20))
                Text(notice.text).shelfText(.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("saves-notice")
                Button("OK", action: onDismiss).font(.system(size: 14, weight: .semibold)).buttonStyle(.plain)
                    .padding(.horizontal, 12).frame(minHeight: 40)
                    .accessibilityIdentifier("saves-notice-ok")
            }
            .foregroundStyle(tone.content(colors))
            .padding(.leading, 16).padding(.vertical, 12).padding(.trailing, 4)
            .background(tone.container(colors), in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

/// A question asked before an action.
struct SavePrompt: Identifiable {
    let id = UUID()
    let title: String
    let body: String
    let confirm: String
    var destructive = false
    let onConfirm: () -> Void

    /// The "is the emulator closed" question the save engine requires before it reads or writes.
    static func closed(_ action: String, onConfirm: @escaping () -> Void) -> SavePrompt {
        SavePrompt(title: "Is RetroArch closed?",
                   body: "In RetroArch, close the content and quit the app. Switching apps or pressing Home isn't enough. \(action) while a game is running can damage saves.",
                   confirm: "It's closed", onConfirm: onConfirm)
    }
}

extension View {
    func savePrompt(_ prompt: Binding<SavePrompt?>) -> some View {
        alert(prompt.wrappedValue?.title ?? "", isPresented: Binding(get: { prompt.wrappedValue != nil }, set: { if !$0 { prompt.wrappedValue = nil } }),
              presenting: prompt.wrappedValue) { value in
            Button(value.confirm, role: value.destructive ? .destructive : nil) { value.onConfirm() }
            Button("Cancel", role: .cancel) {}
        } message: { value in
            Text(value.body)
        }
    }
}

/// A label over its value, for technical detail.
struct SaveDetailLine: View {
    let label: String
    let value: String
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
            Text(value).font(.system(size: 12, design: .monospaced)).foregroundStyle(colors.onSurface).textSelection(.enabled)
        }
    }
}

/// The filled, tonal, outlined and text buttons of the Saves screens.
struct SaveButton: View {
    enum Kind { case filled, tonal, outlined, text, destructiveText }
    let label: String
    var symbol: String?
    var kind: Kind = .filled
    var enabled = true
    var fill = true
    let action: () -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.system(size: 16, weight: .medium)) }
                Text(label).shelfText(.labelLarge)
            }
            .padding(.horizontal, kind == .text || kind == .destructiveText ? 12 : 24)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: kind == .text || kind == .destructiveText ? 40 : 48)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
            .overlay { if kind == .outlined { Capsule().strokeBorder(colors.outline, lineWidth: 1) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .inputFocus(enabled: enabled, cornerRadius: 24, action: action)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }

    private var foreground: Color {
        switch kind {
        case .filled: colors.onPrimary
        case .tonal: colors.onSecondaryContainer
        case .outlined, .text: colors.primary
        case .destructiveText: colors.error
        }
    }

    private var background: Color {
        switch kind {
        case .filled: colors.primary
        case .tonal: colors.secondaryContainer
        case .outlined, .text, .destructiveText: .clear
        }
    }
}

/// Runs one save action at a time and reports how it went. Every action reloads the screen after it.
@Observable
final class SaveActionRunner {
    private(set) var busy = false
    var notice: SaveNotice?
    @ObservationIgnored var refresh: () async -> Void = {}

    func run(_ success: String? = nil, _ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        notice = nil
        Task {
            do {
                try await action()
                await refresh()
                if let success { notice = SaveNotice(text: success, error: false) }
            } catch is CancellationError {
            } catch {
                let text = (error as? SaveSafetyError)?.message ?? error.localizedDescription
                notice = SaveNotice(text: text.isEmpty ? SaveSafetyError.fallback : text, error: true)
                await refresh()
            }
            busy = false
        }
    }
}
