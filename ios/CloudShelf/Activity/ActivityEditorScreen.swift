import SwiftUI

/// What the editor holds, and the session it makes (`ActivityEditorScreen` in `ActivityScreens.kt`).
nonisolated struct ActivityDraft: Equatable, Sendable {
    var minutes: Int
    /// The start of the chosen local day.
    var day: Date
    var endMinuteOfDay: Int
    var note: String

    /// A new session: an hour ending now.
    init(now: Date, calendar: Calendar) {
        minutes = 60
        day = calendar.startOfDay(for: now)
        endMinuteOfDay = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        note = ""
    }

    /// An edit starts from the session's start day and its end time, as on Android. The day is then
    /// applied to the end, so a session that crossed midnight moves a day back when saved again.
    init(editing session: ActivitySession, calendar: Calendar) {
        minutes = max(session.activeSeconds / 60, 1)
        day = calendar.startOfDay(for: session.startedAt)
        endMinuteOfDay = calendar.component(.hour, from: session.endedAt) * 60 + calendar.component(.minute, from: session.endedAt)
        note = session.note ?? ""
    }

    mutating func step(_ delta: Int) { minutes = min(max(minutes + delta, 1), 1440) }

    var activeSeconds: Int { minutes * 60 }

    func end(calendar: Calendar) -> Date {
        calendar.date(bySettingHour: endMinuteOfDay / 60, minute: endMinuteOfDay % 60, second: 0, of: day) ?? day
    }

    func start(calendar: Calendar) -> Date { end(calendar: calendar).addingTimeInterval(TimeInterval(-minutes * 60)) }

    /// "Today" or "Sep 19, 2026".
    func dayLabel(today: Date, calendar: Calendar) -> String {
        calendar.isDate(day, inSameDayAs: today) ? "Today" : ActivityRules.format(day, "MMM d, yyyy", calendar: calendar)
    }

    /// The catalog items the picker lists: titles that hold the text, any case, the first 30.
    static func pickerItems(_ items: [MediaItem], query: String) -> [MediaItem] {
        let blank = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Array(items.filter { blank || $0.title.range(of: query, options: .caseInsensitive) != nil }.prefix(30))
    }

    /// "Book", "Game": the kind's name with a capital.
    static func kindName(_ type: MediaType) -> String { type.rawValue.prefix(1).uppercased() + type.rawValue.dropFirst() }
}

/// `activity/add/{id}` and `activity/edit/{id}`: add time by hand, or change or delete a session.
struct ActivityEditorScreen: View {
    /// The session being edited, or nil to add one.
    let editing: ActivitySession?

    @Environment(AppModel.self) private var app
    @Environment(\.shellRouter) private var router
    @Environment(\.appColors) private var colors
    @State private var selectedID: String
    @State private var draft: ActivityDraft
    @State private var choosesItem = false
    @State private var choosesDate = false
    @State private var choosesTime = false
    @State private var confirmsDelete = false
    @FocusState private var noteFocused: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(itemID: String?, editing: ActivitySession?) {
        self.editing = editing
        let calendar = ActivityRules.calendar()
        _selectedID = State(initialValue: editing?.itemId ?? itemID ?? "")
        _draft = State(initialValue: editing.map { ActivityDraft(editing: $0, calendar: calendar) } ?? ActivityDraft(now: Date(), calendar: calendar))
    }

    var body: some View {
        let calendar = ActivityRules.calendar()
        let selected = app.item(selectedID)
        VStack(spacing: 0) {
            ActivityTopBar {
                Text(editing == nil ? "Add time" : "Edit session").shelfText(.titleLarge)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("activity-editor-title")
            } trailing: {
                if editing != nil {
                    ActivityIconButton(symbol: "trash", label: "Delete session", identifier: "activity-delete", tint: colors.error) { confirmsDelete = true }
                }
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        itemSection(selected)
                        durationSection
                        whenSection(calendar)
                        noteSection.id("note")
                        saveSection(selected, calendar)
                    }
                    .padding(16)
                }
                // The note takes Return as a new line, so a scroll is what puts its keyboard away.
                .scrollDismissesKeyboard(.immediately)
                // A turn of the phone moves the keyboard over the note being written. Bring it back above.
                .onChange(of: verticalSizeClass) {
                    guard noteFocused else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        withAnimation { scroll.scrollTo("note", anchor: .bottom) }
                    }
                }
            }
        }
        .foregroundStyle(colors.onSurface)
        .background(colors.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $choosesItem) {
            ActivityItemPicker(items: app.itemsByID.values.sorted { $0.sortKey < $1.sortKey }) { selectedID = $0.id }
                .appThemed()
        }
        .sheet(isPresented: $choosesDate) {
            ActivityDateSheet(title: "Date", components: .date, calendar: calendar, value: draft.day) { draft.day = calendar.startOfDay(for: $0) }
                .appThemed()
        }
        .sheet(isPresented: $choosesTime) {
            ActivityDateSheet(title: "End time", components: .hourAndMinute, calendar: calendar, value: draft.end(calendar: calendar)) {
                draft.endMinuteOfDay = calendar.component(.hour, from: $0) * 60 + calendar.component(.minute, from: $0)
            }
            .appThemed()
        }
        .alert("Delete this session?", isPresented: $confirmsDelete) {
            Button("Delete", role: .destructive) {
                if let editing { app.activity.delete(editing) }
                router?.pop()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The session will be removed from activity totals on every synced device.")
        }
        .activityMarker("activity-editor")
    }

    // MARK: Sections

    private func label(_ text: String) -> some View {
        Text(text).shelfText(.labelSmall).foregroundStyle(colors.primary).padding(.bottom, 8)
    }

    /// The item. A new session can change it; an edit cannot.
    private func itemSection(_ selected: MediaItem?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            label("ITEM")
            Button { if editing == nil { choosesItem = true } } label: {
                HStack(spacing: 0) {
                    let title = selected?.title ?? editing?.itemTitle ?? "Choose an item"
                    if selected == nil, editing == nil {
                        // Nothing chosen yet: the cover's place stays empty, as on Android, not a cover made from the prompt.
                        Color.clear.frame(width: 54, height: 68)
                    } else {
                        ActivityCover(url: selected?.cover ?? ActivityCover.url(editing?.itemCoverUrl), title: title, width: 54, height: 68, radius: 4)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).shelfText(.titleMedium).multilineTextAlignment(.leading)
                            .accessibilityIdentifier("activity-editor-item")
                        Text(selected.map { ActivityDraft.kindName($0.type) } ?? "Search your collection")
                            .shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant)
                    }
                    .padding(.horizontal, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if editing == nil { Text("Change").shelfText(.labelLarge).foregroundStyle(colors.primary) }
                }
                .padding(11)
                .foregroundStyle(colors.onSurface)
                .activityCard(colors, radius: 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("activity-editor-choose")
        }
    }

    private var durationSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            label("DURATION")
            HStack(spacing: 7) {
                ForEach([15, 30, 45, 60], id: \.self) { value in
                    Button { draft.minutes = value } label: {
                        Text(value == 60 ? "1h" : "\(value)m").shelfText(.labelLarge)
                            .frame(maxWidth: .infinity).frame(height: 40)
                            .foregroundStyle(colors.primary)
                            .overlay { Capsule().strokeBorder(colors.outline) }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("activity-quick-\(value)")
                }
            }
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                stepper("−", label: "5 minutes less", identifier: "activity-minus") { draft.step(-5) }
                Spacer(minLength: 0)
                Text(ActivityRules.duration(draft.activeSeconds)).shelfText(.headlineLarge)
                    .accessibilityIdentifier("activity-duration")
                Spacer(minLength: 0)
                stepper("+", label: "5 minutes more", identifier: "activity-plus") { draft.step(5) }
                Spacer(minLength: 0)
            }
            .padding(18)
            .activityCard(colors, radius: 15, border: colors.primary.opacity(0.45))
            .padding(.top, 10)
        }
    }

    private func stepper(_ glyph: String, label: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph).shelfText(.titleLarge)
                .frame(width: 40, height: 40)
                .overlay { Circle().strokeBorder(colors.outlineVariant) }
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    /// The day and the end time. The start is the end less the duration, and cannot be set.
    private func whenSection(_ calendar: Calendar) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            label("WHEN")
            Button { choosesDate = true } label: {
                whenRow("Date", draft.dayLabel(today: Date(), calendar: calendar), identifier: "activity-date-value")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("activity-date")
            HStack(spacing: 8) {
                whenRow("Start", ActivityRules.format(draft.start(calendar: calendar), "h:mm a", calendar: calendar), identifier: "activity-start-value")
                Button { choosesTime = true } label: {
                    whenRow("End", ActivityRules.format(draft.end(calendar: calendar), "h:mm a", calendar: calendar), identifier: "activity-end-value")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("activity-end")
            }
            .padding(.top, 8)
        }
    }

    private func whenRow(_ name: String, _ value: String, identifier: String) -> some View {
        HStack(spacing: 8) {
            Text(name).shelfText(.bodyLarge).foregroundStyle(colors.onSurfaceVariant)
            Spacer(minLength: 0)
            Text(value).shelfText(.bodyLarge).fontWeight(.semibold).lineLimit(1).accessibilityIdentifier(identifier)
        }
        .padding(15)
        .foregroundStyle(colors.onSurface)
        .activityCard(colors, radius: 11, bordered: false)
        .contentShape(Rectangle())
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            label("NOTE · OPTIONAL")
            TextField("", text: $draft.note, prompt: Text("What did you do?").foregroundStyle(colors.onSurfaceVariant), axis: .vertical)
                .font(ShelfTextStyle.bodyLarge.font)
                .lineLimit(3...)
                .focused($noteFocused)
                .padding(14)
                .frame(minHeight: 92, alignment: .topLeading)
                .overlay { RoundedRectangle(cornerRadius: ShelfShape.extraSmall).strokeBorder(colors.outline) }
                .onChange(of: draft.note) { old, new in
                    // Typing past 1000 characters is refused.
                    if new.utf16.count > ActivityLimits.maximumNote { draft.note = old }
                }
                .accessibilityIdentifier("activity-note")
        }
    }

    private func saveSection(_ selected: MediaItem?, _ calendar: Calendar) -> some View {
        VStack(spacing: 8) {
            let canSave = selected != nil && draft.minutes > 0
            Button { if let selected { save(selected, calendar) } } label: {
                Text(editing == nil ? "Save \(ActivityRules.duration(draft.activeSeconds))" : "Save changes").shelfText(.labelLarge)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .foregroundStyle(canSave ? colors.onPrimary : colors.onSurface.opacity(0.38))
                    .background(canSave ? colors.primary : colors.onSurface.opacity(0.12), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
            .accessibilityIdentifier("activity-save")
            if editing == nil {
                Button {
                    guard let selected else { return }
                    ActivityTimer.shared.start(itemID: selected.id, title: selected.title, kind: ActivityKind(selected.type), endsOnReturn: false)
                    router?.pop()
                } label: {
                    Label("Start a live timer instead", systemImage: "play").shelfText(.labelLarge)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .foregroundStyle(selected != nil ? colors.primary : colors.onSurface.opacity(0.38))
                        .overlay { Capsule().strokeBorder(selected != nil ? colors.outline : colors.onSurface.opacity(0.12)) }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(selected == nil)
                .accessibilityIdentifier("activity-start-timer")
            }
        }
    }

    private func save(_ item: MediaItem, _ calendar: Calendar) {
        let end = draft.end(calendar: calendar), start = draft.start(calendar: calendar)
        if let editing {
            app.activity.update(editing, start: start, end: end, activeSeconds: draft.activeSeconds, note: draft.note)
        } else {
            app.activity.add(item: item, start: start, end: end, activeSeconds: draft.activeSeconds, source: .manual, note: draft.note)
        }
        router?.pop()
    }
}

/// `activity/edit/{id}`: the editor, or a notice when the session is gone.
struct ActivityEditRoute: View {
    let sessionID: String
    @Environment(AppModel.self) private var app
    /// Kept from the first look, so a save that changes the stored row does not rebuild the screen.
    @State private var opened: ActivitySession?
    @State private var looked = false

    var body: some View {
        Group {
            if let session = opened ?? (looked ? nil : app.activity.visible.first { $0.id == sessionID }) {
                ActivityEditorScreen(itemID: nil, editing: session)
            } else {
                MissingDestination(title: "Session unavailable", message: "This activity may have been removed on another device.")
            }
        }
        .onAppear {
            if !looked {
                opened = app.activity.visible.first { $0.id == sessionID }
                looked = true
            }
        }
    }
}

/// "Choose an item": a search field over the catalog. Tracks and episodes are listed one by one.
struct ActivityItemPicker: View {
    var items: [MediaItem]
    var choose: (MediaItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appColors) private var colors
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Choose an item").shelfText(.headlineSmall).padding(.bottom, 16)
            ShelfSearchField(text: $query, placeholder: "Search your collection", focused: $focused)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(ActivityDraft.pickerItems(items, query: query)) { item in
                        Button {
                            choose(item)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                ActivityCover(url: item.cover, title: item.title, width: 36, height: 46, radius: 3)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(item.title).shelfText(.bodyLarge).lineLimit(1)
                                    Text(ActivityDraft.kindName(item.type)).shelfText(.labelSmall).foregroundStyle(colors.onSurfaceVariant)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 8)
                            .foregroundStyle(colors.onSurface)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("activity-pick-\(item.id)")
                    }
                }
            }
            .padding(.top, 8)
            .scrollDismissesKeyboard(.immediately)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .font(ShelfTextStyle.labelLarge.font).foregroundStyle(colors.primary)
                    .accessibilityIdentifier("activity-pick-cancel")
            }
            .padding(.top, 12)
        }
        .padding(24)
        .foregroundStyle(colors.onSurface)
        .background(colors.surfaceContainerHigh.ignoresSafeArea())
        .activityMarker("activity-item-picker")
    }
}

/// The date picker and the "End time" picker: a system picker with Cancel and Done.
struct ActivityDateSheet: View {
    var title: String
    var components: DatePickerComponents
    var calendar: Calendar
    var done: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appColors) private var colors
    @State private var value: Date

    init(title: String, components: DatePickerComponents, calendar: Calendar, value: Date, done: @escaping (Date) -> Void) {
        self.title = title
        self.components = components
        self.calendar = calendar
        self.done = done
        _value = State(initialValue: value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).shelfText(.headlineSmall)
            Group {
                if components == .date {
                    DatePicker(title, selection: $value, displayedComponents: components).datePickerStyle(.graphical)
                } else {
                    DatePicker(title, selection: $value, displayedComponents: components).datePickerStyle(.wheel)
                }
            }
            .labelsHidden()
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("activity-picker")
            HStack(spacing: 24) {
                Spacer()
                Button("Cancel") { dismiss() }.accessibilityIdentifier("activity-picker-cancel")
                Button("Done") {
                    done(value)
                    dismiss()
                }
                .accessibilityIdentifier("activity-picker-done")
            }
            .font(ShelfTextStyle.labelLarge.font)
            .foregroundStyle(colors.primary)
        }
        .padding(24)
        .foregroundStyle(colors.onSurface)
        .background(colors.surfaceContainerHigh.ignoresSafeArea())
        .presentationDetents(components == .date ? [.height(520)] : [.height(340)])
    }
}
