import SwiftUI

// The Saves card of a game's page and the full-screen Saves page, from Android's `GameSavesPanel.kt`.

/// Everything the Saves page and the card show, read in one pass.
struct SaveOverview {
    let binding: SaveBinding?
    let rows: [SaveVersionRow]
    let pendingTitle: String?
    let gate: GameSaveCoordinator.RestoreGate
    let syncEnabled: Bool

    var conflicts: Int { Set(rows.filter(\.needsAttention).map(\.slot)).count }
    var latest: Date? { rows.compactMap(\.time).max() }
    var autoCapture: Bool { binding?.autoCapture == true }

    static func load(_ app: AppModel, item: MediaItem, replay: Bool) async throws -> SaveOverview {
        guard let coordinator = app.games.coordinator else { throw SaveSafetyError() }
        if replay { try await coordinator.replayCaptured() }
        let enabled = app.progress.enabled
        return SaveOverview(binding: try coordinator.binding(item.id),
                            rows: await coordinator.versions(item.id).map { SaveVersionRow($0, syncEnabled: enabled) },
                            pendingTitle: try coordinator.pendingContent(),
                            gate: coordinator.restoreGate(item.id),
                            syncEnabled: enabled)
    }
}

private struct SaveHero {
    let symbol: String
    let tone: SaveTone
    let title: String
    let body: String

    /// The one next step. The first match wins.
    static func summary(_ overview: SaveOverview?, cached: Bool, folderReady: Bool) -> SaveHero {
        guard let overview else { return SaveHero(symbol: "cloud", tone: .neutral, title: "Saves", body: "Checking backups…") }
        if overview.gate == .interrupted {
            return SaveHero(symbol: "exclamationmark.triangle", tone: .warn, title: "Finish the restore",
                            body: "A restore isn't finished. Games won't open until you finish or undo it. Nothing has been lost.")
        }
        if let title = overview.pendingTitle {
            return SaveHero(symbol: "hourglass", tone: .warn, title: "Waiting for RetroArch to close",
                            body: "CloudShelf backs up \(title) once you confirm RetroArch closed normally.")
        }
        if overview.binding == nil, !cached {
            return SaveHero(symbol: "icloud.slash", tone: .neutral, title: "Download to back up saves",
                            body: "Saves are backed up once the game is on this \(Platform.device)." + (overview.rows.isEmpty ? "" : " Your saved versions are still here."))
        }
        if overview.binding == nil, !folderReady {
            return SaveHero(symbol: "folder", tone: .active, title: "Back up your saves",
                            body: "Choose the RetroArch folder once. CloudShelf then finds this game's saves and backs them up every time you play.")
        }
        if overview.binding == nil {
            return SaveHero(symbol: "icloud.and.arrow.up", tone: .active, title: "Ready to back up",
                            body: "Backups start the next time you press Play. You can also start now.")
        }
        if !overview.autoCapture {
            return SaveHero(symbol: "pause.circle", tone: .neutral, title: "Backups are paused",
                            body: "Your saved versions are kept, but new saves aren't backed up.")
        }
        if overview.conflicts > 0 {
            return SaveHero(symbol: "arrow.triangle.branch", tone: .warn, title: "A save needs your choice",
                            body: "Two devices saved different versions. Pick which one the server keeps.")
        }
        return SaveHero(symbol: "checkmark.icloud", tone: .good, title: "Backups are on",
                        body: "Saves are backed up when you start a game and when you leave RetroArch. Every version is kept.")
    }
}

/// The game page's entry: one card that says how this game's saves are doing. The page that owns
/// the card holds `open` and presents `GameSavesScreen`: a turn of the device lays the details page
/// out again and makes a new card, and the Saves page must stay open through that.
struct GameSavesCard: View {
    let item: MediaItem
    @Binding var open: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @State private var overview: SaveOverview?

    var body: some View {
        let cached = app.offline.isDownloaded(item)
        let hero = SaveHero.summary(overview, cached: cached, folderReady: RetroArchFolder.remembered() != nil)
        Button { open = true } label: {
            HStack(spacing: 14) {
                SaveIconBadge(symbol: hero.symbol, tone: hero.tone, size: 40)
                VStack(alignment: .leading, spacing: 0) {
                    Text(hero.title == "Backups are on" || overview == nil ? "Saves" : hero.title).shelfText(.titleMedium).foregroundStyle(colors.onSurface)
                    Text(subtitle(hero, cached: cached)).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .accessibilityIdentifier("game-saves-card-subtitle")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 15, weight: .medium)).foregroundStyle(colors.onSurfaceVariant)
                    .accessibilityLabel("Open saves")
            }
            .padding(14)
            .background(colors.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("game-saves-card")
        .task(id: "\(item.id)-\(cached)-\(app.games.changes)-\(app.progress.changes)-\(open)") {
            if !open, let loaded = try? await SaveOverview.load(app, item: item, replay: false) { overview = loaded }
        }
    }

    private func subtitle(_ hero: SaveHero, cached: Bool) -> String {
        guard let overview else { return hero.body }
        if overview.binding != nil, overview.autoCapture, overview.conflicts == 0, overview.gate != .interrupted, overview.pendingTitle == nil {
            return [SaveLabels.versions(overview.rows.count), overview.latest.map { "last \(SaveLabels.time($0))" },
                    overview.syncEnabled ? nil : "upload off"].compactMap { $0 }.joined(separator: " · ")
        }
        if overview.binding == nil, cached, overview.gate == .clear, overview.pendingTitle == nil { return "Backed up automatically when you play" }
        return hero.body
    }
}

private enum SavePage: Equatable {
    case overview
    case version(SaveVersionRow)
    case recovery(GameSaveCoordinator.RecoveryReview)
}

/// Full-screen saves for one game. Its pages share one screen, so the restore's focus guard
/// watches the screen the player confirmed on.
struct GameSavesScreen: View {
    let item: MediaItem
    let close: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @State private var overview: SaveOverview?
    @State private var page = SavePage.overview
    @State private var prompt: SavePrompt?
    @State private var runner = SaveActionRunner()
    @State private var root = RetroArchFolder.remembered()
    @State private var states: SaveFolderRef?
    @State private var saves: SaveFolderRef?
    @State private var names = ""
    @State private var cards = ""
    @State private var expanded = Set<String>()

    private var coordinator: GameSaveCoordinator? { app.games.coordinator }
    private var cached: Bool { app.offline.isDownloaded(item) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if runner.busy {
                ProgressView().progressViewStyle(.linear).tint(colors.primary).frame(height: 4)
            } else {
                Color.clear.frame(height: 4)
            }
            Group {
                switch page {
                case .overview: overviewPage
                case .version(let row):
                    GameSaveVersionPage(item: item, row: row, binding: overview?.binding, runner: runner, ask: { prompt = $0 }, onRecover: openRecovery)
                case .recovery(let review):
                    GameRecoveryPage(review: review, runner: runner, ask: { prompt = $0 }, onDone: { page = .overview })
                }
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(colors.background.ignoresSafeArea())
        .savePrompt($prompt)
        .task {
            names = coordinator?.suggestedBasenames(item).joined(separator: "\n") ?? ""
            runner.refresh = { await refresh() }
            runner.run {}
        }
    }

    private func refresh() async {
        guard let value = try? await SaveOverview.load(app, item: item, replay: true) else { return }
        overview = value
        if let binding = value.binding {
            states = binding.states
            saves = binding.saves
            names = binding.basenames.joined(separator: "\n")
            cards = binding.memoryCards.joined(separator: "\n")
        } else if states == nil || saves == nil, let root {
            // A remembered RetroArch folder already names this game's folders.
            if let folders = try? RetroArchFolder.coreFolders(root: root, suggestedCore: RetroArchFolder.core(for: item)) {
                states = folders.states
                saves = folders.saves
            }
        }
        app.games.noteChanged()
    }

    private func back() {
        if runner.busy { return }
        if page == .overview { close() } else { runner.notice = nil; page = .overview }
    }

    private func openRecovery() {
        runner.run {
            guard let coordinator else { throw SaveSafetyError() }
            page = .recovery(try await coordinator.reviewRecovery(item.id))
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            Button(action: back) {
                Image(systemName: page == .overview ? "xmark" : "arrow.left").font(.system(size: 20, weight: .medium))
                    .frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(runner.busy)
            .accessibilityLabel(page == .overview ? "Close" : "Back to saves")
            .accessibilityIdentifier("saves-back")
            VStack(alignment: .leading, spacing: 0) {
                Text(title).shelfText(.titleLarge).lineLimit(1).accessibilityIdentifier("saves-title")
                Text(item.title).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 64)
        .foregroundStyle(colors.onSurface)
    }

    private var title: String {
        switch page {
        case .overview: "Saves"
        case .version(let row): row.slotTitle
        case .recovery: "Undo restore"
        }
    }

    // MARK: Actions

    private func approved(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func chooseRetroArch() {
        Task {
            guard let url = await FolderPicker.pick() else { return }
            do {
                let ref = try RetroArchFolder.persist(url, bookmarked: !FolderPicker.isStub)
                let folders = try RetroArchFolder.coreFolders(root: ref, suggestedCore: RetroArchFolder.core(for: item))
                root = ref
                states = folders.states
                saves = folders.saves
                runner.notice = SaveNotice(text: "RetroArch folder found. Backups can start.", error: false)
                app.games.noteChanged()
            } catch {
                runner.notice = SaveNotice(text: (error as? SaveSafetyError)?.message ?? "RetroArch folder access was not saved.", error: true)
            }
        }
    }

    private func chooseFolder(_ set: @escaping (SaveFolderRef) -> Void) {
        Task {
            guard let url = await FolderPicker.pick() else { return }
            do { set(FolderPicker.isStub ? SaveFolderRef(plain: url) : try SaveFolderRef(bookmarking: url)) } catch {
                runner.notice = SaveNotice(text: (error as? SaveSafetyError)?.message ?? SaveSafetyError.fallback, error: true)
            }
        }
    }

    private func bind(_ success: String) {
        guard let states, let saves, let coordinator else { return }
        let names = approved(names), cards = approved(cards), root = root
        prompt = .closed("Backing up") {
            runner.run(success) { try await coordinator.bind(item, states: states, saves: saves, root: root, names: names, confirmedClosed: true, memoryCards: cards) }
        }
    }

    private func confirmClosed() {
        prompt = .closed("Backing up") { runner.run("Thanks. Backups can continue.") { try await coordinator?.confirmClosed(true) } }
    }

    private func capture() {
        prompt = .closed("Backing up") {
            runner.run("Backed up. Every slot was saved as a new version if it changed.") {
                try await coordinator?.capture(item, confirmedClosed: true)
                await app.games.syncSaves()
            }
        }
    }

    private func pause() {
        prompt = SavePrompt(title: "Pause backups?", body: "New saves for \(item.title) won't be backed up until you resume. Every saved version is kept.",
                            confirm: "Pause backups") {
            runner.run("Backups paused. Your saved versions are kept.") { try await coordinator?.disable(item.id) }
        }
    }

    private func turnOnSync() {
        runner.run("Cloud sync is on.") {
            try app.progress.setEnabled(true)
            await app.games.syncSaves()
        }
    }

    // MARK: Overview

    private var folderReady: Bool { states != nil && saves != nil }

    private var groups: [(slot: String, rows: [SaveVersionRow])] {
        var order: [String] = []
        var bySlot: [String: [SaveVersionRow]] = [:]
        for row in overview?.rows ?? [] {
            if bySlot[row.slot] == nil { order.append(row.slot) }
            bySlot[row.slot, default: []].append(row)
        }
        return order.map { ($0, bySlot[$0] ?? []) }
    }

    private var overviewPage: some View {
        let busy = runner.busy
        let hero = SaveHero.summary(overview, cached: cached, folderReady: folderReady)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 16) {
                        SaveIconBadge(symbol: hero.symbol, tone: hero.tone, size: 52)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(hero.title).shelfText(.headlineSmall).foregroundStyle(colors.onSurface).accessibilityIdentifier("saves-hero-title")
                            if let overview, overview.binding != nil, !overview.rows.isEmpty {
                                Text(SaveLabels.versions(overview.rows.count) + (overview.latest.map { " · last \(SaveLabels.time($0))" } ?? ""))
                                    .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                            }
                        }
                    }
                    Text(hero.body).shelfText(.bodyMedium).foregroundStyle(colors.onSurface)
                    if let overview { heroAction(overview, busy: busy) }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hero.tone.container(colors).opacity(0.55), in: RoundedRectangle(cornerRadius: 24))

                SaveNoticeBanner(notice: runner.notice) { runner.notice = nil }

                if overview?.gate == .undoAvailable {
                    SaveSection {
                        HStack(spacing: 14) {
                            SaveIconBadge(symbol: "clock.arrow.circlepath", tone: .active, size: 40)
                            VStack(alignment: .leading, spacing: 0) {
                                Text("You restored an older save").shelfText(.titleMedium).foregroundStyle(colors.onSurface)
                                Text("You can undo it any time. Your newer save was kept.").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                            }
                        }
                        SaveButton(label: "Undo restore", symbol: "arrow.uturn.backward", kind: .outlined, enabled: !busy && overview?.pendingTitle == nil, action: openRecovery)
                            .accessibilityIdentifier("saves-undo")
                    }
                }
                if let overview, !overview.syncEnabled {
                    SaveSection {
                        HStack(spacing: 14) {
                            Image(systemName: "icloud.slash").font(.system(size: 20)).foregroundStyle(colors.onSurfaceVariant)
                            Text("Cloud sync is off. Backups stay on this \(Platform.device) until you turn it on.").shelfText(.bodyMedium)
                                .foregroundStyle(colors.onSurface).frame(maxWidth: .infinity, alignment: .leading)
                            SaveButton(label: "Turn on", kind: .text, enabled: !busy, fill: false, action: turnOnSync)
                        }
                    }
                }
                HStack(alignment: .bottom) {
                    SaveSectionTitle("Saved versions").frame(maxWidth: .infinity, alignment: .leading)
                    if let overview {
                        Text("\(overview.rows.count)").shelfText(.labelLarge).foregroundStyle(colors.onSurfaceVariant).accessibilityIdentifier("saves-version-count")
                    }
                }
                .padding(.top, 8).padding(.horizontal, 4)
                if overview != nil, groups.isEmpty {
                    SaveSection {
                        HStack(spacing: 14) {
                            SaveIconBadge(symbol: "gamecontroller", tone: .neutral, size: 40)
                            Text("No saves yet. Play the game and CloudShelf keeps each save when you leave RetroArch.").shelfText(.bodyMedium)
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                }
                ForEach(groups, id: \.slot) { group in slotGroup(group.slot, group.rows, busy: busy) }

                SaveExpandable(title: "How backups work", symbol: "info.circle") {
                    howLine("shippingbox", "Every version is kept. CloudShelf never deletes old saves.")
                    howLine("clock", "Saves are backed up right before a game starts and when you leave RetroArch.")
                    howLine("lock", "RetroArch's files and settings are never changed by a backup. Play uses RetroArch's own auto-load and never restores from the server.")
                    howLine("checkmark.shield", "A version can only be restored when CloudShelf knows which game file and core made it. A restore always backs up your current save first and can be undone.")
                }
                .padding(.top, 8)
                advanced(busy: busy)
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
        }
    }

    @ViewBuilder private func heroAction(_ overview: SaveOverview, busy: Bool) -> some View {
        if overview.gate == .interrupted {
            SaveButton(label: "Review and finish", enabled: !busy && overview.pendingTitle == nil, action: openRecovery).accessibilityIdentifier("saves-hero-action")
        } else if overview.pendingTitle != nil {
            SaveButton(label: "RetroArch is closed", enabled: !busy, action: confirmClosed).accessibilityIdentifier("saves-hero-action")
        } else if overview.binding == nil, !cached {
            EmptyView()
        } else if overview.binding == nil, !folderReady {
            SaveButton(label: "Choose RetroArch folder", symbol: "folder", enabled: !busy, action: chooseRetroArch).accessibilityIdentifier("saves-hero-action")
        } else if overview.binding == nil {
            SaveButton(label: "Turn on backups", enabled: !busy) { bind("Backups are on. Your current saves were backed up.") }.accessibilityIdentifier("saves-hero-action")
        } else if !overview.autoCapture {
            SaveButton(label: "Resume backups", enabled: !busy && cached) { bind("Backups resumed. Your current saves were backed up.") }.accessibilityIdentifier("saves-hero-action")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                SaveButton(label: "Back up now", symbol: "arrow.up.doc", kind: .tonal, enabled: !busy && cached, action: capture).accessibilityIdentifier("saves-hero-action")
                if !cached { Text("Download the game to back up now.").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant) }
            }
        }
    }

    private func slotGroup(_ slot: String, _ rows: [SaveVersionRow], busy: Bool) -> some View {
        let open = expanded.contains(slot)
        let shown = open ? rows : Array(rows.prefix(3))
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(rows[0].slotTitle).shelfText(.titleSmall).foregroundStyle(colors.onSurface)
                    if let name = rows[0].fileName { Text(name).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if rows.contains(where: \.needsAttention) { SaveStatusPill(status: .needsChoice) }
            }
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 4)
            ForEach(shown) { row in
                Button { runner.notice = nil; page = .version(row) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: row.roles.contains(SaveRole.state.rawValue) ? "photo" : "square.and.arrow.down")
                            .font(.system(size: 18)).foregroundStyle(colors.onSurfaceVariant).frame(width: 24)
                        Text(SaveLabels.time(row.time)).shelfText(.bodyLarge).foregroundStyle(colors.onSurface).frame(maxWidth: .infinity, alignment: .leading)
                        SaveStatusPill(status: row.status)
                        Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(colors.onSurfaceVariant)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityHint("Open version")
                .accessibilityIdentifier("saves-version-\(SaveLabels.localSlot(row.slot))")
            }
            if rows.count > 3 {
                SaveButton(label: open ? "Show fewer" : "Show \(rows.count - 3) older", kind: .text, fill: false) {
                    if open { expanded.remove(slot) } else { expanded.insert(slot) }
                }
                .padding(.horizontal, 8)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.surfaceContainer, in: RoundedRectangle(cornerRadius: 20))
    }

    private func howLine(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(colors.primary).frame(width: 20)
            Text(text).shelfText(.bodyMedium).foregroundStyle(colors.onSurface)
        }
    }

    private func advanced(busy: Bool) -> some View {
        SaveExpandable(title: "Advanced", subtitle: "Folders and file names", symbol: "slider.horizontal.3") {
            advancedRow("folder", "RetroArch folder", folderReady ? "Chosen" : "Not chosen", !busy, chooseRetroArch)
            advancedRow("folder", "Save states folder", states != nil ? "Chosen" : "Not chosen", !busy) { chooseFolder { states = $0 } }
            advancedRow("folder", "In-game saves folder", saves != nil ? "Chosen" : "Not chosen", !busy) { chooseFolder { saves = $0 } }
            field("Save file names", $names, helper: "One per line, without the extension. Usually the game's file name.", lines: 2, busy: busy)
                .accessibilityIdentifier("saves-names")
            field("Memory card files (optional)", $cards,
                  helper: "Exact file names, one per line. Each must start with a save file name and end in srm, sav, mcr, mcd, mc, mpk, or ps2. A shared card is backed up whole.",
                  lines: 1, busy: busy)
            if let binding = overview?.binding {
                let edited = states != binding.states || saves != binding.saves || approved(names) != binding.basenames || approved(cards) != binding.memoryCards
                if edited {
                    SaveButton(label: "Save changes", enabled: !busy && folderReady && cached && overview?.pendingTitle == nil) { bind("Changes saved and a fresh backup taken.") }
                }
                if overview?.autoCapture == true {
                    Divider()
                    SaveButton(label: "Pause backups for this game", symbol: "pause.circle", kind: .destructiveText, enabled: !busy && overview?.pendingTitle == nil,
                               fill: false, action: pause)
                        .accessibilityIdentifier("saves-pause")
                }
            }
        }
    }

    private func advancedRow(_ symbol: String, _ title: String, _ value: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(colors.onSurfaceVariant).frame(width: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).shelfText(.bodyLarge).foregroundStyle(colors.onSurface)
                Text(value).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            SaveButton(label: "Choose", kind: .text, enabled: enabled, fill: false, action: action)
        }
    }

    private func field(_ label: String, _ text: Binding<String>, helper: String, lines: Int, busy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
            TextField(label, text: text, axis: .vertical)
                .lineLimit(lines...6)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 15))
                .foregroundStyle(colors.onSurface)
                .padding(12)
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(colors.outline, lineWidth: 1) }
                .disabled(busy)
            Text(helper).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
        }
    }
}
