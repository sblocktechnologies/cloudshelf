import SwiftUI

/// Shown before a launch when the server has a different save than this Mac. Every slot needs
/// an explicit choice; using the other version first copies this Mac's files to a backup.
struct SaveChoiceSheet: View {
    let pending: GameLauncher.PendingLaunch
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var picks: [String: Bool] = [:]
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose saves for \(pending.item.title)").font(.title2.weight(.semibold))
            Text("Another device saved this game since this \(Platform.device) last played it. Pick the save to continue from. This \(Platform.device)'s current files are copied to a backup before anything is replaced.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(pending.choices) { choice in
                VStack(alignment: .leading, spacing: 8) {
                    Text(choice.label).font(.headline)
                    Picker(choice.label, selection: Binding(get: { picks[choice.id] }, set: { picks[choice.id] = $0 })) {
                        Text("Keep this \(Platform.device)'s: \(localSummary(choice))").tag(Optional(false))
                        Text("Use \(app.saves.deviceLabel(choice.remote.record.device))'s: \(remoteSummary(choice.remote))").tag(Optional(true))
                    }
                    .radioPickerStyle()
                    .labelsHidden()
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            if let message { Text(message).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { app.games.pendingLaunch = nil; dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Continue") { Task { await apply() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || pending.choices.contains { picks[$0.id] == nil })
            }
        }
        .padding(24)
        .panelSize(width: 520)
    }

    private func localSummary(_ choice: SaveChoice) -> String {
        guard let size = choice.localSize else { return "no save yet" }
        let when = choice.localModified.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "unknown time"
        return "\(when), \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
    }

    private func remoteSummary(_ version: GameSaveVersion) -> String {
        let when = version.createdDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "unknown time"
        let summary = "\(when), \(ByteCountFormatter.string(fromByteCount: version.size, countStyle: .file))"
        return app.saves.crossDeviceState(version, compatibility: pending.compatibility)
            ? summary + " (state from another device; it can fail to load)" : summary
    }

    private func apply() async {
        working = true
        defer { working = false }
        do {
            for choice in pending.choices {
                if picks[choice.id] == true {
                    try await app.saves.restore(choice.remote, item: pending.item, expectedLocal: choice.expectedLocal,
                                                compatibility: pending.compatibility)
                } else {
                    app.saves.keepLocal(choice)
                }
            }
            app.games.start(pending.item)
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}

/// Every server version of this game's saves, by slot, with backup and restore.
struct GameSavesSection: View {
    let item: MediaItem
    @Environment(AppModel.self) private var app
    @State private var confirming: GameSaveVersion?
    @State private var message: String?
    @State private var working = false
    /// Hashing the emulator build is slow, so it is done once per page.
    @State private var compatibility: SaveCompatibility?

    var body: some View {
        let saves = app.saves
        let versions = saves.versions(for: item)
        let pending = saves.pending.filter { $0.record.itemId == item.id }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Saves").font(.title3.weight(.semibold))
                Spacer()
                Button("Back Up Now") {
                    Task {
                        working = true
                        let count = await saves.backUp(item)
                        message = saves.lastError ?? (count == 0 ? "Nothing changed since the last backup." : "Backed up \(count) save\(count == 1 ? "" : "s").")
                        working = false
                    }
                }
                .disabled(working)
                #if os(macOS)
                Button("Show Backups") {
                    let dir = saves.backupDirectory(for: item)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                }
                #endif
            }
            if let folders = saves.folders(for: item) {
                Text("RetroArch saves: \(folders.saves.path)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !pending.isEmpty {
                Label("\(pending.count) waiting to upload\(pending.contains { $0.error != nil } ? ", needs attention" : "")",
                      systemImage: "icloud.and.arrow.up")
                    .foregroundStyle(pending.contains { $0.error != nil } ? .orange : .secondary)
                    .help(pending.compactMap(\.error).joined(separator: "\n"))
            }
            if versions.isEmpty {
                Text("No saves on the server yet.").foregroundStyle(.secondary)
            }
            ForEach(Dictionary(grouping: versions, by: \.record.slot).sorted { $0.key < $1.key }, id: \.key) { slot, list in
                VStack(alignment: .leading, spacing: 4) {
                    Text(GameSaveStore.label(slot: slot)).font(.headline)
                    ForEach(list.prefix(6)) { version in row(version, slot: slot) }
                }
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.top, 28)
        .task {
            compatibility = GameLauncher.compatibility(for: item)
            await saves.pull()
        }
        .confirmationDialog("Restore this save?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            presenting: confirming) { version in
            Button("Restore") { Task { await restore(version) } }
            Button("Cancel", role: .cancel) {}
        } message: { version in
            Text("This \(Platform.device)'s current save files for this game are copied to a backup first, then replaced with the version from \(saves.deviceLabel(version.record.device))."
                 + (saves.crossDeviceState(version, compatibility: compatibility)
                    ? " Its save state comes from another device with the same core and version (\(version.record.compatibility?.coreDescription ?? "")); a state from another device can still fail to load."
                    : ""))
        }
    }

    private func row(_ version: GameSaveVersion, slot: String) -> some View {
        let saves = app.saves
        let stream = GameSaveStore.stream(itemID: item.id, content: version.record.content, slot: slot)
        let restorable = !saves.restorable(version, compatibility: compatibility).isEmpty
        return HStack(spacing: 10) {
            Text(version.createdDate?.formatted(date: .abbreviated, time: .shortened) ?? "r\(version.revision)")
                .frame(width: 170, alignment: .leading)
            Text(saves.deviceLabel(version.record.device)).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            Text(ByteCountFormatter.string(fromByteCount: version.size, countStyle: .file)).monospacedDigit().foregroundStyle(.secondary)
            if saves.basis(stream)?.revision == version.revision {
                Text("On this \(Platform.device)").font(.caption).foregroundStyle(Theme.offline)
            } else if saves.heads(stream).count > 1 && saves.heads(stream).contains(version.revision) {
                Text("Needs a choice").font(.caption).foregroundStyle(.orange)
            }
            Spacer()
            Button("Restore") { confirming = version }
                .disabled(!restorable || working)
                .help(restorable ? "Replace this \(Platform.device)'s save with this version"
                      : "This state was made by \(version.record.compatibility?.coreDescription ?? "an unknown core"). States only load in the same core and version.")
        }
        .font(.callout)
    }

    private func restore(_ version: GameSaveVersion) async {
        working = true
        defer { working = false }
        do {
            let current = try app.saves.capture(item)
            try await app.saves.restore(version, item: item, expectedLocal: current.hashes, compatibility: compatibility)
            message = "Restored. The previous files are in Backups."
        } catch {
            message = error.localizedDescription
        }
    }
}
