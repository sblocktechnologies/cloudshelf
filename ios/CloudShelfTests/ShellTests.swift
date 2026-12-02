import Foundation
import SwiftUI
import Testing
@testable import CloudShelf

@Suite struct ShellRouterTests {
    @Test func theShelfIsTheRootAndOnlyOnePlaceIsLit() {
        let router = ShellRouter()
        #expect(router.onShelf && router.shelfLit)
        router.openTopLevel(.collections)
        #expect(router.stack == [.collections])
        #expect(router.collectionsLit && !router.shelfLit && !router.searchLit && !router.activityLit)
        router.push(.library("books"))
        #expect(router.collectionsLit)
        // An open panel takes the light from the screen behind it.
        router.togglePanel(.more)
        #expect(!router.collectionsLit && router.panel == .more)
        router.togglePanel(.more)
        #expect(router.collectionsLit && router.panel == nil)
    }

    @Test func collectionsAndActivityEachKeepTheirOwnStack() {
        let router = ShellRouter()
        router.openTopLevel(.collections)
        router.push(.library("books"))
        router.push(.item("a"))
        router.openTopLevel(.activity)
        #expect(router.stack == [.activity])
        #expect(router.activityLit)
        router.push(.activityItem("a"))
        #expect(router.activityLit)
        router.openTopLevel(.collections)
        #expect(router.stack == [.collections, .library("books"), .item("a")])
        #expect(router.path.count == 3)
        router.openTopLevel(.activity)
        #expect(router.stack == [.activity, .activityItem("a")])
        // The place that is already showing stays as it is: only one copy exists.
        router.openTopLevel(.activity)
        #expect(router.stack == [.activity, .activityItem("a")])
    }

    @Test func searchOpensOnceOverWhateverShows() {
        let router = ShellRouter()
        router.push(.item("a"))
        router.openSearch()
        router.openSearch()
        #expect(router.stack == [.item("a"), .search])
        #expect(router.searchLit)
    }

    @Test func theShelfPlaceClosesThePanelAndPopsToTheRoot() {
        let router = ShellRouter()
        router.openTopLevel(.collections)
        router.push(.library("books"))
        router.togglePanel(.more)
        router.showShelf()
        #expect(router.panel == nil && router.onShelf && router.path.isEmpty)
    }

    @Test func backClosesThePanelThenClearsTheSelectionThenPops() {
        let router = ShellRouter()
        router.openTopLevel(.collections)
        var selected = true
        let id = UUID()
        router.registerSelection(id) {
            guard selected else { return false }
            selected = false
            return true
        }
        router.togglePanel(.more)
        #expect(router.back())
        #expect(router.panel == nil && selected && router.stack == [.collections])
        #expect(router.back())
        #expect(!selected && router.stack == [.collections])
        #expect(router.back())
        #expect(router.onShelf)
        // On the shelf with nothing open, Back has nothing to do here. Android leaves the app.
        #expect(!router.back())
        router.unregisterSelection(id)
    }

    @Test func aRouteChangeClosesThePanel() {
        let router = ShellRouter()
        router.togglePanel(.more)
        router.push(.search)
        #expect(router.panel == nil)
        router.togglePanel(.more)
        router.openTopLevel(.collections)
        #expect(router.panel == nil)
    }

    @Test func pagesPushedBySharedViewsAreCounted() {
        let router = ShellRouter()
        router.openTopLevel(.collections)
        // A shared view's link, or a swipe back, changes the path without the router.
        router.path.append("album")
        router.pathChanged()
        #expect(router.stack == [.collections, .other])
        #expect(!router.collectionsLit)
        router.path.removeLast()
        router.pathChanged()
        #expect(router.stack == [.collections])
    }

    /// Android keeps a screen's saved state while it is in a back stack, the one showing or the
    /// one a top-level place keeps, and drops it when the screen is popped.
    @Test func aScreensScrollIsKeptWhileItIsInAStack() {
        let router = ShellRouter()
        router.openTopLevel(.collections)
        router.setScrollOffset(420, for: .collections)
        router.push(.library("books"))
        router.setScrollOffset(90, for: .library("books"))
        router.openTopLevel(.activity)
        #expect(router.liveRoutes == [.activity, .collections, .library("books")])
        router.setScrollOffset(30, for: .activity)
        // A screen of the kept stack is on its way out: what it reports as it empties is not taken.
        router.setScrollOffset(0, for: .collections)
        router.openTopLevel(.collections)
        #expect(router.scrollOffset(for: .collections) == 420)
        #expect(router.scrollOffset(for: .library("books")) == 90)
        #expect(router.scrollOffset(for: .activity) == 30)
        // A popped screen is forgotten, and a late report from it is not taken.
        router.pop()
        #expect(router.scrollOffset(for: .library("books")) == 0)
        router.setScrollOffset(55, for: .library("books"))
        #expect(router.scrollOffset(for: .library("books")) == 0)
        // The Shelf place drops the showing stack. Activity's kept one stays.
        router.showShelf()
        #expect(router.scrollOffset(for: .collections) == 0)
        #expect(router.scrollOffset(for: .activity) == 30)
        #expect(router.liveRoutes == [.activity])
    }

    @Test func theQueuePlaceBumpsItsCounter() {
        let router = ShellRouter()
        router.push(.nowPlaying)
        router.togglePanel(.more)
        router.requestQueue()
        #expect(router.queueRequests == 1 && router.panel == nil)
    }
}

@Suite struct DisplayRotationTests {
    @Test func missingOrUnknownValueFollowsTheSystem() {
        #expect(DisplayRotation.from(stored: nil) == .followSystem)
        #expect(DisplayRotation.from(stored: "old-value") == .followSystem)
        // iOS cannot turn against the system's lock, so Android's Always rotate reads as Follow.
        #expect(DisplayRotation.from(stored: "always_rotate") == .followSystem)
    }

    @Test func storedValuesAndLabelsMatchAndroid() {
        #expect(DisplayRotation.key == "display_rotation")
        #expect(DisplayRotation.followSystem.rawValue == "follow_android")
        #expect(DisplayRotation.lockCurrent.rawValue == "lock_current")
        #expect(DisplayRotation.from(stored: "lock_current") == .lockCurrent)
        #expect(DisplayRotation.followSystem.label == "Follow System")
        #expect(DisplayRotation.lockCurrent.label == "Lock current")
        #expect(DisplayRotation.followSystem.next == .lockCurrent)
        #expect(DisplayRotation.lockCurrent.next == .followSystem)
    }

    @Test func lockingKeepsOneOrientation() {
        #expect(DisplayRotationController.mask(for: .portrait) == .portrait)
        #expect(DisplayRotationController.mask(for: .landscapeLeft) == .landscapeLeft)
        #expect(DisplayRotationController.mask(for: .landscapeRight) == .landscapeRight)
        #expect(DisplayRotationController.mask(for: .unknown) == nil)
    }
}

@Suite struct AppThemeSettingTests {
    @Test func theThemeRowStepsThroughAndroidsOrderAndWraps() {
        var setting = ReaderThemeSetting.followSystem
        var labels: [String] = []
        for _ in 0..<7 {
            labels.append(setting.label)
            setting = AppThemeStore.next(after: setting)
        }
        #expect(labels == ["Follow System", "Daylight", "Midnight", "Paper", "E-ink", "Night", "Follow System"])
    }

    @Test func followSystemIsMidnightInTheDarkAndDaylightOtherwise() {
        #expect(ReaderThemeSetting.followSystem.resolve(systemDark: true) == .midnight)
        #expect(ReaderThemeSetting.followSystem.resolve(systemDark: false) == .daylight)
        #expect(AppColors(.midnight).isDark && AppColors(.night).isDark && !AppColors(.paper).isDark)
    }
}

@Suite struct GamepadMappingTests {
    @Test func buttonsBecomeAndroidsCommands() {
        #expect(GamepadMapping.command(for: .dpadLeft) == .left)
        #expect(GamepadMapping.command(for: .leftShoulder) == .l1)
        #expect(GamepadMapping.command(for: .dpadRight) == .right)
        #expect(GamepadMapping.command(for: .rightShoulder) == .r1)
        #expect(GamepadMapping.command(for: .dpadUp) == .up)
        #expect(GamepadMapping.command(for: .dpadDown) == .down)
        #expect(GamepadMapping.command(for: .a) == .confirm)
        #expect(GamepadMapping.command(for: .b) == .back)
        #expect(GamepadMapping.command(for: .x) == .menu)
        #expect(GamepadMapping.command(for: .menu) == .menu)
    }

    @Test func aShoulderNoScreenTakesBecomesLeftOrRight() {
        let commands = InputCommands.shared
        var seen: [InputCommand] = []
        let shelf = UUID(), reader = UUID()
        // The shelf knows only left and right, as Android's "D-pad left or L1".
        commands.register(shelf) { command in
            guard command == .left || command == .right else { return false }
            seen.append(command)
            return true
        }
        #expect(commands.send(.l1) && commands.send(.r1))
        #expect(seen == [.left, .right])
        // A reader takes the shoulder itself, so it never turns into a direction.
        commands.register(reader) { command in
            guard command == .l1 else { return false }
            seen.append(command)
            return true
        }
        #expect(commands.send(.l1))
        #expect(seen == [.left, .right, .l1])
        commands.unregister(reader)
        commands.unregister(shelf)
    }

    @Test func aHeldButtonIsMarkedAsARepeatOnlyWhileItIsHandled() {
        let commands = InputCommands.shared
        var repeats: [Bool] = []
        let id = UUID()
        commands.register(id) { _ in repeats.append(commands.isRepeat); return true }
        commands.send(.left)
        commands.send(.left, repeated: true)
        commands.send(.l1, repeated: true)
        #expect(repeats == [false, true, true])
        #expect(!commands.isRepeat)
        commands.unregister(id)
    }

    @Test func onlyDirectionsRepeatWithTheMacsTimings() {
        #expect(GamepadMapping.repeats(.left) && GamepadMapping.repeats(.down))
        #expect(GamepadMapping.repeats(.l1) && GamepadMapping.repeats(.r1))
        #expect(!GamepadMapping.repeats(.confirm) && !GamepadMapping.repeats(.back) && !GamepadMapping.repeats(.menu))
        #expect(GamepadMapping.repeatDelay == 0.4 && GamepadMapping.repeatInterval == 0.12)
    }

    @Test func theNewestHandlerIsAskedFirstAndCanPassACommandOn() {
        let commands = InputCommands.shared
        var seen: [String] = []
        let lower = UUID(), upper = UUID()
        commands.register(lower) { seen.append("lower \($0)"); return true }
        commands.register(upper) { command in
            guard command == .confirm else { return false }
            seen.append("upper \(command)")
            return true
        }
        #expect(commands.send(.confirm))
        #expect(commands.send(.back))
        #expect(seen == ["upper confirm", "lower back"])
        commands.unregister(upper)
        commands.unregister(lower)
    }
}

@Suite struct CollectionRulesTests {
    // A CD case (142 x 125 mm) and a bound book (140.7 x 210 mm) on a compact shelf: 64 points per 140 mm, 104 point stage.
    private let cd = (width: 64.0 * 142 / 140, ratio: 1.136)
    private let book = (width: 64.0 * 140.7 / 140, ratio: 0.67)

    @Test func aRowOfAlbumsGrowsUntilItsCoversFillTheStage() {
        let scale = CollectionRules.coverShelfScale([cd, cd], stageHeight: 104)
        #expect(abs((cd.width * scale - 6) * 0.94 / cd.ratio - 104) < 0.01)
    }

    @Test func aRowWithABookKeepsItsPhysicalScale() {
        #expect(CollectionRules.coverShelfScale([book, cd], stageHeight: 104) == 1)
        #expect(CollectionRules.coverShelfScale([book], stageHeight: 104) == 1)
        #expect(CollectionRules.coverShelfScale([], stageHeight: 104) == 1)
    }

    @Test func kindNamesAreAndroids() {
        #expect(ShelfKind.allCases.map(CollectionRules.kindName) == ["Games", "Comics", "Movies", "Anime", "Books", "Music", "Notebooks", "Other"])
        #expect(CollectionRules.kind(of: .anime) == .anime)
        #expect(CollectionRules.kind(of: .unknown) == .unknown)
    }

    @Test func layoutDefaultsAndSizesFollowTheWindowWidth() {
        #expect(CollectionRules.defaultLayout(.music) == .spines)
        #expect(CollectionRules.defaultLayout(.comic) == .covers)
        #expect(CollectionRules.coverBaseWidth(width: 390) == 64 && CollectionRules.coverBaseWidth(width: 700) == 78 && CollectionRules.coverBaseWidth(width: 1000) == 86)
        #expect(CollectionRules.coverStageHeight(width: 390) == 104 && CollectionRules.coverStageHeight(width: 600) == 144)
        #expect(CollectionRules.gridCell(width: 599) == 104 && CollectionRules.gridCell(width: 600) == 128 && CollectionRules.gridCell(width: 840) == 140)
        #expect(CollectionRules.gridSpacing(width: 390) == 8 && CollectionRules.gridSpacing(width: 834) == 14)
        #expect(CollectionRules.coverMetadataHeight(showsMusic: false, compact: true, fontScale: 1) == 18)
        #expect(CollectionRules.coverMetadataHeight(showsMusic: true, compact: true, fontScale: 1) == 66)
        #expect(CollectionRules.coverMetadataHeight(showsMusic: true, compact: false, fontScale: 1.5) == 96)
    }

    @Test func detailThumbnailFitsEveryRatioInside58Points() {
        #expect(CollectionRules.detailThumbnail(ratio: 1).width == 58 && CollectionRules.detailThumbnail(ratio: 1).height == 58)
        #expect(CollectionRules.detailThumbnail(ratio: 2).height == 29)
        #expect(CollectionRules.detailThumbnail(ratio: 0.5).width == 29 && CollectionRules.detailThumbnail(ratio: 0.5).height == 58)
    }

    @Test func bytesHaveOneDecimalOn1024Steps() {
        #expect(CollectionRules.formatBytes(512) == "512 B")
        #expect(CollectionRules.formatBytes(1536) == "1.5 KB")
        #expect(CollectionRules.formatBytes(5 * 1_048_576) == "5.0 MB")
        #expect(CollectionRules.formatBytes(3_221_225_472) == "3.0 GB")
    }

    @Test func countsAndSummariesReadAsOnAndroid() {
        func item(_ id: String, _ kind: ShelfKind, _ details: ShelfDetails = .unknown) -> ShelfItem {
            ShelfItem(id: id, libraryId: "l", kind: kind, title: id, sortTitle: id, details: details)
        }
        #expect(CollectionRules.shelfSubtitle(kind: .book, [item("a", .book)]) == "1 piece")
        #expect(CollectionRules.shelfSubtitle(kind: .music, [item("a", .music), item("b", .music)]) == "2 albums")
        let comics = [item("a", .comic, .comic(.init(series: "Saga"))), item("b", .comic, .comic(.init(series: "Saga"))), item("c", .comic, .comic(.init()))]
        #expect(CollectionRules.shelfSubtitle(kind: .comic, comics) == "3 pieces · 1 series")
        #expect(CollectionRules.recentSubtitle(comics) == "3 recently opened")
        #expect(CollectionRules.recentlyAddedSubtitle(comics) == "3 newest in the catalog")
        #expect(CollectionRules.countLine(visible: 2, all: 5, kind: .comic) == "2 of 5 editions")
        #expect(CollectionRules.countLine(visible: 1, all: 1, kind: .music) == "1 of 1 albums")
        #expect(CollectionRules.offlineSummary(editions: 0, bytes: 0) == "Nothing is downloaded yet. Download an item from its details screen to keep it on this device.")
        #expect(CollectionRules.offlineSummary(editions: 1, bytes: 2048) == "Available without a connection: 1 edition · 2.0 KB")
        #expect(CollectionRules.offlineSummary(editions: 3, bytes: 1_048_576) == "Available without a connection: 3 editions · 1.0 MB")
        #expect(CollectionRules.availableKinds([item("a", .comic), item("b", .book), item("c", .comic)]) == [.comic, .book])
    }

    @Test func aCollectionRemembersItsLayoutSearchAndFilterWhileItIsInAStack() {
        let model = CollectionsModel()
        let comics = Library(id: "c", name: "Comics", type: .comic)
        #expect(model.layout == .spines && model.selectedKind == nil && !model.offlineOnly)
        #expect(model.layout(for: comics) == .covers)
        model.setLayout(.details, for: comics)
        model.setSearch("saga", for: comics.id)
        model.setOfflineOnly(true, for: comics.id)
        #expect(model.layout(for: comics) == .details && model.search(for: "c") == "saga" && model.offlineOnly(for: "c"))
        #expect(model.search(for: "other").isEmpty && !model.offlineOnly(for: "other"))
        let selection = model.selection(for: "c")
        #expect(selection === model.selection(for: "c"))
        // A details page over the collection, or Activity showing while Collections keeps its stack, changes nothing.
        model.keep([.collections, .library("c"), .item("a")])
        #expect(model.layout(for: comics) == .details && model.search(for: "c") == "saga" && model.offlineOnly(for: "c"))
        #expect(selection === model.selection(for: "c"))
        // Once the collection's screen is left, the next visit starts over, as on Android.
        model.layout = .covers
        model.selectedKind = .comic
        model.keep([.collections])
        #expect(model.layout(for: comics) == .covers && model.search(for: "c").isEmpty && !model.offlineOnly(for: "c"))
        #expect(selection !== model.selection(for: "c"))
        #expect(model.layout == .covers && model.selectedKind == .comic)
        // And Collections itself, once it is in no stack.
        model.offlineOnly = true
        model.keep([])
        #expect(model.layout == .spines && model.selectedKind == nil && !model.offlineOnly)
    }
}

@Suite struct ShelfIconTests {
    @Test func theShelfIconIsFourStrokesOnAndroidsGrid() {
        let path = ShelfIcon().path(in: CGRect(x: 0, y: 0, width: 24, height: 24))
        var moves: [CGPoint] = [], lines: [CGPoint] = []
        path.forEach { element in
            switch element {
            case .move(let to): moves.append(to)
            case .line(let to): lines.append(to)
            default: break
            }
        }
        #expect(moves == [CGPoint(x: 3, y: 20), CGPoint(x: 6, y: 4), CGPoint(x: 11, y: 4), CGPoint(x: 15, y: 7)])
        #expect(lines == [CGPoint(x: 21, y: 20), CGPoint(x: 6, y: 20), CGPoint(x: 11, y: 20), CGPoint(x: 19, y: 20)])
    }
}

@Suite struct DeviceNameTests {
    @Test func interfaceTextNamesThisDevice() {
        #expect(Platform.device == (Platform.isPad ? "iPad" : "iPhone"))
    }
}

@Suite struct ServerAuthTests {
    private let client = APIClient(config: ServerConfig(baseURL: URL(string: "https://Shelf.example:8765")!, token: "secret"))

    @Test func theTokenGoesOnlyToTheServersOwnOrigin() {
        #expect(client.request(URL(string: "https://shelf.example:8765/api/v1/libraries")!).value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(client.request(client.url("/covers/a.jpg")).value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        for other in ["https://other.example:8765/a.jpg", "http://shelf.example:8765/a.jpg", "https://shelf.example/a.jpg", "https://shelf.example:9000/a.jpg", "file:///a.jpg"] {
            #expect(client.request(URL(string: other)!).value(forHTTPHeaderField: "Authorization") == nil, "\(other)")
        }
    }

    @Test func aURLWithoutAPortHasItsSchemesPort() {
        #expect(APIClient.sameOrigin(URL(string: "https://a.example/x")!, URL(string: "https://A.EXAMPLE:443")!))
        #expect(APIClient.sameOrigin(URL(string: "http://a.example:80/x")!, URL(string: "http://a.example")!))
        #expect(!APIClient.sameOrigin(URL(string: "http://a.example/x")!, URL(string: "https://a.example")!))
    }

    @Test func noTokenMeansNoHeader() {
        let open = APIClient(config: ServerConfig(baseURL: URL(string: "http://127.0.0.1:8791")!, token: " "))
        #expect(open.request(open.url("/api/v1/libraries")).value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func theTokenRoundTripsThroughTheKeychain() throws {
        let saved = ServerTokenKeychain.read()
        defer { if let saved { try? ServerTokenKeychain.write(saved) } else { ServerTokenKeychain.remove() } }
        try ServerTokenKeychain.write("first")
        try ServerTokenKeychain.write("second")
        #expect(ServerTokenKeychain.read() == "second")
        ServerTokenKeychain.remove()
        #expect(ServerTokenKeychain.read() == nil)
    }
}
