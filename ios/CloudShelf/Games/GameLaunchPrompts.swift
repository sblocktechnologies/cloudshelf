import SwiftUI

/// What Play may ask before a hand-off, shown over whichever screen started it, and the upkeep
/// of the game files other apps see. The shell applies it once.
struct GameLaunchPrompts: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var core = ""

    func body(content: Content) -> some View {
        @Bindable var games = app.games
        content
            .alert("Back up your saves", isPresented: Binding(get: { games.folderQuestion != nil }, set: { if !$0 { games.folderQuestion = nil } }),
                   presenting: games.folderQuestion) { question in
                Button("Choose RetroArch folder") { Task { await app.games.chooseRetroArchFolder(for: question.item) } }
                // iOS only: a game can also go to an emulator whose saves no other app can reach.
                // The answer holds for this launch. The next Play asks again.
                Button("Open without backups") { Task { await app.games.openWithoutBackups(question.item) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Choose the RetroArch folder once. CloudShelf then backs up every game's saves when you play.")
            }
            // Android's "RetroArch app and core" dialog, less the app choice: iOS has one RetroArch.
            .alert(games.coreQuestion.map { "\($0.platformName) in RetroArch" } ?? "",
                   isPresented: Binding(get: { games.coreQuestion != nil }, set: { if !$0 { games.coreQuestion = nil } }),
                   presenting: games.coreQuestion) { question in
                TextField("Core", text: $core).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("game-core-field")
                Button("Save") { app.games.saveCore(core, for: question) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The core file RetroArch uses for this system. Usually leave it as is. CloudShelf backs up the saves in this core's folders.")
            }
            .onChange(of: games.coreQuestion?.id) { core = games.coreQuestion?.core ?? "" }
            .task(id: app.itemsByID.count) { app.games.refreshExposedFiles() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { app.games.refreshExposedFiles() }
            }
    }
}

extension View {
    func gameLaunchPrompts() -> some View { modifier(GameLaunchPrompts()) }
}
