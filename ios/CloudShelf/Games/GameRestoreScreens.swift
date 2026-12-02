import SwiftUI

// One saved version with its guided restore, and the undo page, from Android's `GameRestoreDialog.kt`.

/// After a prompt closes, wait until the app is active again so a focus-guarded write can start.
private func awaitFocus() async {
    for _ in 0..<30 where !SceneFocus.shared.isActive { try? await Task.sleep(for: .milliseconds(100)) }
}

/// One saved version: what it holds, the server choice when devices disagree, and a guided restore.
struct GameSaveVersionPage: View {
    let item: MediaItem
    let row: SaveVersionRow
    let binding: SaveBinding?
    let runner: SaveActionRunner
    let ask: (SavePrompt) -> Void
    let onRecover: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors
    @State private var source: CapturedSave?
    @State private var basename = ""
    @State private var slot = "auto"
    @State private var includePreview = true
    @State private var review: String?
    @State private var restored = false
    @State private var downloaded = false
    @State private var image: UIImage?
    @State private var heads: [Int64] = []

    private var coordinator: GameSaveCoordinator? { app.games.coordinator }
    private var cached: Bool { app.offline.isDownloaded(item) }

    var body: some View {
        if let version = try? ValidatedSaveVersion(row.record) {
            content(version)
        } else {
            SaveNoticeBanner(notice: SaveNotice(text: "This version's record can't be read. It stays in history.", error: true)) {}
                .padding(16)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func dataFiles(_ version: ValidatedSaveVersion) -> [CapturedSave] { version.files.filter { $0.mapping.role != .thumbnail } }

    static func defaultSlot(_ file: CapturedSave) -> String {
        switch file.mapping.role {
        case .state:
            let local = SaveLabels.localSlot(file.mapping.slot)
            if local == "auto" || local == "manual" { return local }
            let number = local.hasPrefix("number-") ? String(local.dropFirst(7)) : local
            return !number.isEmpty && number.allSatisfy(\.isASCIIDigit) ? number : "auto"
        case .rtc: return "rtc"
        default: return ValidatedSaveVersion.pathExtension(file.mapping.path)
        }
    }

    private func loadPreview(_ version: ValidatedSaveVersion, for source: CapturedSave) {
        image = version.files.first { $0.mapping.role == .thumbnail && $0.stateSha256 == source.sha256 }
            .flatMap { app.saves.savedBlob($0.sha256, size: $0.size) }
            .flatMap(UIImage.init(data:))
    }

    private func download(_ version: ValidatedSaveVersion) async throws {
        try await app.saves.downloadVersion(version.record)
        downloaded = true
        if let source { loadPreview(version, for: source) }
    }

    private func chooseOnServer(_ version: ValidatedSaveVersion) {
        ask(SavePrompt(title: "Keep this version on the server?",
                       body: "Your other devices get this version of \(row.slotTitle). Saves on this \(Platform.device) don't change, and every version stays in history.",
                       confirm: "Keep this version") {
            runner.run("The server now keeps this version. Saves on this \(Platform.device) didn't change.") {
                try app.saves.chooseGameVersion(itemID: item.id, operation: version.record.operation, reviewedHeads: heads)
                await app.games.syncSaves()
            }
        })
    }

    @ViewBuilder private func content(_ version: ValidatedSaveVersion) -> some View {
        let files = dataFiles(version)
        let source = source ?? files[0]
        let approved = binding?.basenames ?? []
        let compatibility = version.identity.compatibility
        let madeOn = SaveLabels.device(version.record.device, own: app.saves.device)
        let isState = source.mapping.role == .state
        // Battery, card and clock files restore from any device. A state goes back only to the
        // device that made it: this device cannot check which core would load it.
        let stateAllowed = coordinator?.stateRestorableHere(version.record, among: app.saves.gameVersions(itemID: item.id)) == true
        let canRestore = !isState || stateAllowed
        let note: String? = !isState
            ? (madeOn.hasPrefix("this ") ? nil : "Made on \(madeOn). In-game saves move between devices; your current save is backed up first.")
            : !stateAllowed
                ? "This state was made on \(madeOn) by \(compatibility.coreDescription). States only load in the same core and version, and CloudShelf can't check the core on this \(Platform.device), so it can't be restored here. Choose its in-game save instead, if it has one."
                : "CloudShelf can't check which core made this state on this \(Platform.device). It loads only in the core and version that saved it. Your current save is backed up first."
        let target = basename.isEmpty ? nil : try? SaveRestoreRules.standardRestoreTarget(basename: basename, role: source.mapping.role, slot: slot)
        let busy = runner.busy
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header(version, files: files, busy: busy)
                SaveNoticeBanner(notice: runner.notice) { runner.notice = nil }
                if row.needsAttention {
                    SaveSection {
                        HStack(spacing: 14) {
                            SaveIconBadge(symbol: "arrow.triangle.branch", tone: .warn, size: 40)
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Two devices saved different versions").shelfText(.titleMedium).foregroundStyle(colors.onSurface)
                                Text("Choose which one the server keeps for \(row.slotTitle). Both stay in history.").shelfText(.bodySmall)
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                        }
                        SaveButton(label: "Keep this version", enabled: !busy && !heads.isEmpty) { chooseOnServer(version) }
                    }
                }
                restoreSection(version, files: files, source: source, approved: approved, canRestore: canRestore, note: note, target: target, busy: busy)
                SaveExpandable(title: "Details", symbol: "info.circle") {
                    if !row.needsAttention, !heads.isEmpty {
                        Text("Make this the version your other devices get. Saves on this \(Platform.device) don't change.").shelfText(.bodySmall)
                            .foregroundStyle(colors.onSurfaceVariant)
                        SaveButton(label: "Keep this version on the server", kind: .outlined, enabled: !busy, fill: false) { chooseOnServer(version) }
                        Divider()
                    }
                    SaveDetailLine(label: "Version", value: version.record.operation)
                    if let revision = row.revision { SaveDetailLine(label: "Server revision", value: "\(revision)") }
                    SaveDetailLine(label: "Game file", value: version.identity.content)
                    SaveDetailLine(label: "Made on", value: madeOn)
                    SaveDetailLine(label: "Core", value: compatibility.coreDescription)
                    ForEach(version.files, id: \.mapping.path) { file in
                        SaveDetailLine(label: "\(SaveLabels.role(file.mapping.role)) · \(SaveLabels.size(file.size))", value: "\(file.mapping.path)\nSHA-256 \(file.sha256)")
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
        }
        .task(id: row.operation) {
            self.source = files[0]
            slot = Self.defaultSlot(files[0])
            basename = approved.count == 1 ? approved[0] : ""
            heads = app.saves.heads(GameSaveStore.stream(itemID: item.id, content: version.record.content, slot: version.record.slot))
            downloaded = version.files.allSatisfy { app.saves.savedBlob($0.sha256, size: $0.size) != nil }
            if downloaded { loadPreview(version, for: files[0]) }
        }
    }

    private func header(_ version: ValidatedSaveVersion, files: [CapturedSave], busy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fit).accessibilityLabel("Screenshot saved with this version")
                } else if let cover = item.cover {
                    RemoteImage(url: cover, maxPixel: 600) { SaveIconBadge(symbol: "gamecontroller", tone: .neutral, size: 72) }
                        .aspectRatio(contentMode: .fit).accessibilityLabel("Game cover")
                } else {
                    SaveIconBadge(symbol: "gamecontroller", tone: .neutral, size: 72)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 180)
            .clipped()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(SaveLabels.time(row.time)).shelfText(.titleMedium).foregroundStyle(colors.onSurface).frame(maxWidth: .infinity, alignment: .leading)
                    SaveStatusPill(status: row.status)
                }
                Text(image != nil ? "Screenshot from this save. Its time isn't verified."
                     : "Game cover. This version has no screenshot" + (downloaded ? "." : " on this \(Platform.device) yet."))
                    .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                ForEach(files, id: \.mapping.path) { file in
                    HStack(spacing: 10) {
                        Image(systemName: file.mapping.role == .state ? "photo" : "square.and.arrow.down").font(.system(size: 15))
                            .foregroundStyle(colors.onSurfaceVariant).frame(width: 18)
                        Text(SaveLabels.role(file.mapping.role)).shelfText(.bodyMedium).foregroundStyle(colors.onSurface).frame(maxWidth: .infinity, alignment: .leading)
                        Text(SaveLabels.size(file.size)).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                if downloaded {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle").font(.system(size: 15))
                        Text("On this \(Platform.device) and checked").shelfText(.bodySmall)
                    }
                    .foregroundStyle(colors.tertiary)
                    .accessibilityIdentifier("version-downloaded")
                } else {
                    SaveButton(label: "Download to this \(Platform.device)", symbol: "arrow.down.circle", kind: .outlined, enabled: !busy) {
                        runner.run("Downloaded and checked. Nothing in RetroArch was changed.") { try await download(version) }
                    }
                }
            }
            .padding(16)
        }
        .background(colors.surfaceContainer)
        .clipShape(RoundedRectangle(cornerRadius: 24))
    }

    @ViewBuilder
    private func restoreSection(_ version: ValidatedSaveVersion, files: [CapturedSave], source: CapturedSave, approved: [String], canRestore: Bool,
                                note: String?, target: SaveMapping?, busy: Bool) -> some View {
        let hasPreview = version.files.contains { $0.mapping.role == .thumbnail && $0.stateSha256 == source.sha256 }
        SaveSection {
            HStack(spacing: 14) {
                SaveIconBadge(symbol: canRestore ? "arrow.counterclockwise.circle" : "lock", tone: restored ? .good : canRestore ? .active : .neutral, size: 40)
                VStack(alignment: .leading, spacing: 0) {
                    SaveSectionTitle(restored ? "Restored" : review != nil ? "Ready to restore" : !canRestore ? "Can't restore this file" : "Restore to this \(Platform.device)")
                        .accessibilityIdentifier("restore-title")
                    Text(restored ? "Open the game in RetroArch to load it. You can undo this from the Saves page."
                         : review != nil ? "Your current save has been backed up. Nothing changes until you tap Restore now."
                         : "Your current save is backed up first, and you can undo the restore later.")
                        .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                }
            }
            if binding == nil {
                Text("Turn on backups for this game first. Restores use the same folders.").shelfText(.bodyMedium).foregroundStyle(colors.onSurface)
            } else if restored {
                SaveButton(label: "Undo restore", symbol: "arrow.uturn.backward", kind: .outlined, enabled: !busy, action: onRecover)
                    .accessibilityIdentifier("restore-undo")
            } else if let review {
                if let target { destination(target) }
                SaveButton(label: "Restore now", enabled: !busy) { apply(review) }.accessibilityIdentifier("restore-now")
                SaveButton(label: "Cancel restore", kind: .text, enabled: !busy, action: onRecover).accessibilityIdentifier("restore-cancel")
                Text("Games stay locked until you restore or cancel.").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
            } else {
                if files.count > 1 {
                    choiceLabel("What to restore")
                    Text("Pick one file. A save state never brings back its old in-game save or memory card.").shelfText(.bodySmall)
                        .foregroundStyle(colors.onSurfaceVariant)
                    ForEach(files, id: \.mapping.path) { file in
                        radioRow(source == file, "\(SaveLabels.role(file.mapping.role)) · \(SaveLabels.size(file.size))", (file.mapping.path as NSString).lastPathComponent, !busy) {
                            self.source = file
                            slot = Self.defaultSlot(file)
                            image = nil
                            if downloaded { loadPreview(version, for: file) }
                        }
                    }
                }
                if approved.isEmpty {
                    Text("Add a save file name under Advanced on the Saves page first.").shelfText(.bodyMedium).foregroundStyle(colors.onSurface)
                } else if approved.count > 1 {
                    choiceLabel("Save file on this \(Platform.device)")
                    ForEach(approved, id: \.self) { name in radioRow(name == basename, name, nil, !busy) { basename = name } }
                }
                if source.mapping.role == .state {
                    stateSlot(hasPreview: hasPreview, busy: busy)
                } else if source.mapping.role == .memoryCard {
                    let choices = (binding?.memoryCards ?? []).filter { !basename.isEmpty && $0.hasPrefix("\(basename).") }.map { String($0.dropFirst(basename.count + 1)) }
                    if !choices.isEmpty {
                        choiceLabel("Memory card")
                        ForEach(choices, id: \.self) { card in radioRow(slot == card, "\(basename).\(card)", nil, !busy) { slot = card } }
                    }
                }
                if let target {
                    destination(target)
                } else if !basename.isEmpty {
                    Text("Choose a valid slot.").shelfText(.bodySmall).foregroundStyle(colors.error)
                }
                if let note {
                    Text(note).shelfText(.bodySmall).foregroundStyle(canRestore ? colors.onSurfaceVariant : colors.error).accessibilityIdentifier("restore-note")
                }
                SaveButton(label: "Restore this version", enabled: !busy && canRestore && target != nil && cached) { prepare(version, source: source) }
                    .accessibilityIdentifier("restore-prepare")
                if !cached { Text("Download the game to restore saves.").shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant) }
            }
        }
    }

    private func prepare(_ version: ValidatedSaveVersion, source: CapturedSave) {
        let basename = basename, slot = slot, preview = includePreview
        ask(.closed("Restoring") {
            runner.run {
                guard let coordinator else { throw SaveSafetyError() }
                if !downloaded { try await download(version) }
                review = try await coordinator.prepareRestore(item, operation: version.record.operation, sourcePath: source.mapping.path,
                                                              basename: basename, slot: slot, preview: preview, confirmedClosed: true)
            }
        })
    }

    private func apply(_ prepared: String) {
        ask(.closed("Restoring") {
            runner.run("Restored. Open the game in RetroArch to load it.") {
                guard let coordinator else { throw SaveSafetyError() }
                await awaitFocus()
                try await coordinator.applyRestore(item, review: prepared, confirmedClosed: true) { SceneFocus.shared.isActive }
                restored = true
            }
        })
    }

    @ViewBuilder private func stateSlot(hasPreview: Bool, busy: Bool) -> some View {
        let numbered = slot != "auto" && slot != "manual"
        choiceLabel("Put it in")
        HStack(spacing: 8) {
            chip("Auto save", slot == "auto", busy) { slot = "auto" }
            chip("Default slot", slot == "manual", busy) { slot = "manual" }
            chip("Numbered", numbered, busy) { if !numbered { slot = "1" } }
        }
        if numbered {
            VStack(alignment: .leading, spacing: 4) {
                Text("Slot number").shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
                TextField("Slot number", text: Binding(get: { slot }, set: { slot = String($0.filter(\.isASCIIDigit).prefix(3)) }))
                    .keyboardType(.numberPad)
                    .font(.system(size: 15))
                    .foregroundStyle(colors.onSurface)
                    .padding(12)
                    .frame(width: 160)
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(colors.outline, lineWidth: 1) }
                    .disabled(busy)
                    .accessibilityIdentifier("restore-slot-number")
            }
        }
        if hasPreview {
            Toggle(isOn: $includePreview) { Text("Also restore its screenshot").shelfText(.bodyMedium).foregroundStyle(colors.onSurface) }
                .tint(colors.primary)
                .disabled(busy)
        }
    }

    private func chip(_ label: String, _ selected: Bool, _ busy: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)) }
                Text(label).shelfText(.labelLarge)
            }
            .padding(.horizontal, 12).frame(height: 32)
            .foregroundStyle(selected ? colors.onSecondaryContainer : colors.onSurfaceVariant)
            .background(selected ? colors.secondaryContainer : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay { if !selected { RoundedRectangle(cornerRadius: 8).strokeBorder(colors.outline, lineWidth: 1) } }
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choiceLabel(_ text: String) -> some View {
        Text(text).shelfText(.labelLarge).foregroundStyle(colors.onSurfaceVariant).padding(.top, 4)
    }

    private func radioRow(_ selected: Bool, _ title: String, _ subtitle: String?, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle").font(.system(size: 20))
                    .foregroundStyle(selected ? colors.primary : colors.onSurfaceVariant)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).shelfText(.bodyLarge).foregroundStyle(colors.onSurface).lineLimit(1)
                    if let subtitle { Text(subtitle).shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func destination(_ target: SaveMapping) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.turn.down.right").font(.system(size: 15)).foregroundStyle(colors.onSurfaceVariant)
            VStack(alignment: .leading, spacing: 0) {
                Text("Goes to").shelfText(.labelMedium).foregroundStyle(colors.onSurfaceVariant)
                Text(target.path).font(.system(size: 12, design: .monospaced)).foregroundStyle(colors.onSurface).accessibilityIdentifier("restore-target")
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(colors.surfaceContainerHighest, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Undo a completed restore, or finish one that was interrupted. It shows which files change first.
struct GameRecoveryPage: View {
    let review: GameSaveCoordinator.RecoveryReview
    let runner: SaveActionRunner
    let ask: (SavePrompt) -> Void
    let onDone: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.appColors) private var colors

    var body: some View {
        let busy = runner.busy
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        SaveIconBadge(symbol: "clock.arrow.circlepath", tone: .active, size: 52)
                        Text("Undo the restore for \(review.title)").shelfText(.headlineSmall).foregroundStyle(colors.onSurface)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text(review.targets.isEmpty ? "The restore didn't change any files. This just unlocks your games."
                         : "CloudShelf puts back the files from before the restore. Your current files are kept first, so nothing is lost.")
                        .shelfText(.bodyMedium).foregroundStyle(colors.onSurface)
                    SaveButton(label: "Undo restore", symbol: "arrow.uturn.backward", enabled: !busy) {
                        ask(.closed("Undoing a restore") {
                            runner.run("Restore undone. Your earlier save is back.") {
                                guard let coordinator = app.games.coordinator else { throw SaveSafetyError() }
                                await awaitFocus()
                                try await coordinator.recover(review, confirmedClosed: true) { SceneFocus.shared.isActive }
                                onDone()
                            }
                        })
                    }
                    .accessibilityIdentifier("recovery-undo")
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SaveTone.active.container(colors).opacity(0.55), in: RoundedRectangle(cornerRadius: 24))
                SaveNoticeBanner(notice: runner.notice) { runner.notice = nil }
                if !review.targets.isEmpty {
                    SaveSection {
                        SaveSectionTitle("Files that change")
                        ForEach(review.targets, id: \.path) { target in
                            HStack(spacing: 12) {
                                Image(systemName: target.before != nil ? "arrow.counterclockwise.circle" : "doc.badge.plus").font(.system(size: 18))
                                    .foregroundStyle(colors.onSurfaceVariant).frame(width: 24)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text((target.path as NSString).lastPathComponent).shelfText(.bodyLarge).foregroundStyle(colors.onSurface).lineLimit(1)
                                    Text(target.before != nil ? "Goes back to the file from before the restore"
                                         : "Made by the restore. Removed only if CloudShelf can prove it made it; otherwise kept.")
                                        .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
                                }
                            }
                        }
                    }
                }
                SaveExpandable(title: "Details", symbol: "info.circle") {
                    ForEach(review.targets, id: \.path) { target in
                        SaveDetailLine(label: target.path, value: target.before.map { "Earlier file SHA-256 \($0)" } ?? "Kept unless its creation is verified")
                    }
                    ForEach(review.hashes.sorted { $0.key < $1.key }, id: \.key) { path, hash in
                        SaveDetailLine(label: "Now: \(path)", value: "SHA-256 \(hash)")
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
        }
    }
}
