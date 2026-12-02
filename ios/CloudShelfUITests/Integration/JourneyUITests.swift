import XCTest

/// One long session, as a person has it: set the server up, browse, read each kind of book, play
/// music under all of it, listen, watch, draw, download, lose the server, change the theme, turn
/// the device, leave and come back, and start the app again. The app is launched once and is not
/// handed any item or route: after setup every step is a touch.
///
/// It needs a server it may stop, so `ios/tools/integration-tests.sh` runs it and a plain run
/// skips it. Each stage reports its own failure and the session goes on from the shelf, so one
/// run shows everything that is wrong.
final class JourneyUITests: IntegrationUITestCase {
    private let token = UUID().uuidString
    private var failures: [String] = []
    private var asked = 0
    private var reached = false

    /// Asks the script beside the run for something a test cannot do itself. See `integration-tests.sh`.
    private func ask(_ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["INTEGRATION_STEPS"], !folder.isEmpty else {
            throw XCTSkip("Needs INTEGRATION_STEPS and the script that serves it: ios/tools/integration-tests.sh")
        }
        // The name follows the first dot. What is before it keeps two requests apart.
        asked += 1
        let request = URL(fileURLWithPath: folder).appendingPathComponent("\(token)-\(asked).\(name)")
        try Data().write(to: request)
        let done = request.appendingPathExtension("done")
        guard poll(60, { FileManager.default.fileExists(atPath: done.path) }) else { throw Missing(description: "Nothing served \(name)") }
    }

    /// Runs one part of the session. A failure is recorded with a picture and the session goes on.
    private func stage(_ name: String, _ body: () throws -> Void) {
        // `TEST_RUNNER_JOURNEY_FROM=<stage>` starts the session there, after setup, to work on one part of it.
        if let from = ProcessInfo.processInfo.environment["JOURNEY_FROM"], !from.isEmpty, !reached, name != "first run setup" {
            guard name == from else { return }
            reached = true
        }
        XCTContext.runActivity(named: name) { _ in
            do {
                try body()
            } catch {
                failures.append("\(name): \(error)")
                note("\(name): \(error)")
                shot("FAILED-\(name.replacingOccurrences(of: " ", with: "-"))")
                if let folder = ProcessInfo.processInfo.environment["INTEGRATION_SHOTS"], !folder.isEmpty {
                    try? app.debugDescription.write(toFile: "\(folder)/\(device)-FAILED-\(name.replacingOccurrences(of: " ", with: "-")).txt",
                                                    atomically: true, encoding: .utf8)
                }
            }
            recover()
        }
    }

    /// Adds a line to `failures.txt` beside the pictures, so a run that is cut short still says what failed.
    private func note(_ line: String) {
        guard let folder = ProcessInfo.processInfo.environment["INTEGRATION_SHOTS"], !folder.isEmpty else { return }
        let file = URL(fileURLWithPath: folder).appendingPathComponent("\(device)-failures.txt")
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// Back to the shelf in portrait, whatever was on screen.
    private func recover() {
        rotate(.portrait)
        for _ in 0..<6 {
            if app.alerts.firstMatch.exists { app.alerts.buttons.firstMatch.tap() }
            // A keyboard, a picker sheet or a pushed screen may be in the way of the bar.
            if app.keyboards.firstMatch.exists { app.typeText("\n") }
            // A field of several lines keeps its keyboard on Return. A drag down puts it away.
            if app.keyboards.firstMatch.exists { app.swipeDown() }
            for cancel in ["activity-picker-cancel", "activity-pick-cancel", "dialog-tracks-done", "contents-close", "search-close", "selection-close"] where element(cancel).exists && element(cancel).isHittable {
                element(cancel).tap()
            }
            if app.buttons["Cancel"].exists, app.buttons["Cancel"].isHittable { app.buttons["Cancel"].tap() }
            let bar = frontBar(ShellID.barShelf)
            if bar.exists, bar.isHittable {
                bar.tap()
                pause(0.8)
                if shellShelf.isHittable, shellShelf.isSelected { return }
            } else {
                // A reader with its bar away: a tap in the middle brings it.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                pause(1)
            }
        }
    }

    private func tap(x: CGFloat, y: CGFloat = 0.5) { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap() }

    private var pageNumber: XCUIElement { element("page-number") }

    private func waitForPage(_ page: Int, timeout: TimeInterval = 15) throws {
        try require(pageNumber.exists && pageNumber.label.hasPrefix("Page \(page) of "),
                    "The page number reads \(pageNumber.exists ? pageNumber.label : "nothing"), not page \(page)", timeout: timeout)
    }

    /// A tap in the middle of a reader brings its bar.
    private func showReaderBar(_ place: String = "bar-display") throws {
        pause(0.8)
        tap(x: 0.5, y: 0.45)
        try need(place)
    }

    /// The four ways the device can be held, with a picture of each.
    private func turnAround(_ name: String) {
        for (orientation, label) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait")] {
            rotate(orientation)
            shot("\(name)-\(label)")
        }
    }

    private func openFromDetails(_ title: String) throws {
        try openDetails(title)
        shot("details-\(title.replacingOccurrences(of: " ", with: "-"))")
        try need("detail-primary").tap()
    }

    private var picture: XCUIElement { element("video-picture") }
    private func pictureValue() -> [String] { (picture.value as? String ?? "").components(separatedBy: ", ") }

    /// Brings the player's controls and holds the picture, so the controls stay. The demo clips
    /// are twelve seconds long: left playing, the next one loads and the play button gives way.
    private func holdVideo() throws {
        for _ in 0..<6 {
            if !element("video-play").waitForExistence(timeout: 1.5) {
                picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            }
            if element("video-play").waitForExistence(timeout: 1.5), pictureValue().first == "Playing" { element("video-play").tap() }
            if poll(2, { pictureValue().first == "Paused" && element("video-play").exists }) { return }
        }
        throw Missing(description: "The video could not be paused: \(pictureValue())")
    }

    // MARK: The session

    func testAWholeSession() throws {
        try ask("hello")
        continueAfterFailure = true

        // First run: nothing is set up.
        launchApp(connected: false)
        stage("first run setup") {
            let address = try need(ShellID.serverAddress)
            shot("setup")
            address.tap()
            address.typeText(Self.serverAddress)
            let token = try need(ShellID.serverToken)
            token.tap()
            token.typeText(Self.serverToken)
            // The keyboard is up: the fields and the button must still be reachable.
            shot("setup-keyboard")
            try require(element(ShellID.serverSave).isHittable, "The keyboard covers Save on the setup screen", timeout: 2)
            turnAround("setup")
            element(ShellID.serverSave).tap()
            try need(ShellID.barShelf, timeout: 40)
        }

        stage("shelf") {
            try need("collection-filter", timeout: 30)
            try need("shelf-primary", timeout: 30)
            shot("shelf")
            let shelf = try need("immersive-spine-shelf")
            let from = shelf.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: -120, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.2)
            shot("shelf-dragged")
            element("collection-filter").tap()
            try need("collection-menu")
            shot("shelf-filter")
            try need("collection-option-all").tap()
            turnAround("shelf")
        }

        stage("collections search activity more") {
            try openCollections()
            try need("shelf-library-books", timeout: 30)
            shot("collections")
            turnAround("collections")
            element("view-all-library-books").tap()
            try need("library-screen")
            shot("library")
            turnAround("library")
            element(ShellID.back).tap()
            try need(ShellID.barSearch).tap()
            let field = try need(ShellID.searchField)
            field.typeText("paper")
            try need("search-count")
            shot("search-keyboard")
            turnAround("search-keyboard")
            // The keyboard covers the bar, as on Android. Return puts it away.
            field.typeText("\n")
            shot("search")
            try need(ShellID.barActivity).tap()
            try need("activity-title")
            shot("activity-empty")
            turnAround("activity")
            try need(ShellID.barMore).tap()
            try need(ShellID.morePanel)
            shot("more")
            turnAround("more")
            element(ShellID.barMore).tap()
        }

        stage("epub") {
            try openFromDetails("The Lighthouse Log")
            try need("page-number", timeout: 40)
            try require(pageNumber.value as? String == "ready", "The page did not settle", timeout: 30)
            shot("epub-page")
            tap(x: 0.9)
            try waitForPage(2)
            try showReaderBar("bar-contents")
            shot("epub-bar")
            element("bar-display").tap()
            try need("panel-display")
            shot("epub-display")
            turnAround("epub-display")
            frontBar("bar-display").tap()
            pause(0.5)
            frontBar("bar-contents").tap()
            try need("contents-dialog")
            shot("epub-contents")
            try need("contents-close").tap()
            turnAround("epub-bar")
            tap(x: 0.5, y: 0.3)
            rotate(.landscapeLeft)
            try need("page-number", timeout: 20)
            pause(2)
            shot("epub-page-landscape")
            rotate(.portrait)
            try need("page-number", timeout: 20)
        }

        stage("vertical japanese epub") {
            try openFromDetails("Vertical Ruby")
            try need("page-number", timeout: 40)
            try require(pageNumber.value as? String == "ready", "The page did not settle", timeout: 30)
            shot("vertical-page")
            tap(x: 0.1)
            try waitForPage(2)
            shot("vertical-page-2")
            rotate(.landscapeLeft)
            try need("page-number", timeout: 20)
            pause(2)
            shot("vertical-landscape")
            rotate(.portrait)
            try showReaderBar("bar-contents")
            shot("vertical-bar")
        }

        stage("cbz") {
            try openFromDetails("Paper Rockets 01")
            try need("page-number", timeout: 60)
            try waitForPage(1)
            shot("cbz-page")
            tap(x: 0.9)
            try waitForPage(2)
            rotate(.landscapeLeft)
            pause(2)
            shot("cbz-landscape")
            rotate(.portrait)
            try showReaderBar()
            shot("cbz-bar")
            element("bar-display").tap()
            try need("panel-display")
            shot("cbz-display")
            turnAround("cbz-display")
        }

        stage("pdf pages search and text view") {
            try openFromDetails("Page Reader Handbook")
            // It downloads first, then opens by itself.
            try need("page-number", timeout: 90)
            try waitForPage(1)
            shot("pdf-page")
            tap(x: 0.9)
            try waitForPage(2)
            try showReaderBar()
            shot("pdf-bar")
            try need("bar-search", timeout: 20)
            frontBar("bar-search").tap()
            let field = try need("search-field")
            field.tap()
            field.typeText("lighthouse\n")
            try require(element("search-count").exists && element("search-count").label == "3 found", "PDF search did not find three pages", timeout: 30)
            shot("pdf-search")
            element("search-result-1").tap()
            try need("page-6", timeout: 15)
            shot("pdf-search-hit")
            element("search-close").tap()
            try need("bar-display")
            turnAround("pdf-bar")
            frontBar("bar-display").tap()
            try need("panel-display")
            shot("pdf-display")
            let reflowed = app.buttons["Reflowed text"]
            guard reflowed.waitForExistence(timeout: 20) else { throw Missing(description: "No Reflowed text choice") }
            reflowed.tap()
            try need("book-page", timeout: 60)
            pause(2)
            shot("pdf-text-view")
            turnAround("pdf-text-view")
        }

        stage("music plays while browsing") {
            try playTrack("First Light")
            shot("album-playing")
            try require(element("detail-primary").label == "Pause", "The album's button does not read Pause while it plays")
            // The page's last row must clear the mini player.
            app.swipeUp()
            app.swipeUp()
            shot("album-bottom-with-mini-player")
            element("mini-player-open").tap()
            try need("now-playing")
            shot("now-playing")
            // Repeat all, so the short demo tracks go on for the rest of the session.
            let again = try need("repeat")
            for _ in 0..<3 where !(again.label.lowercased().contains("all") || (again.value as? String ?? "").lowercased().contains("all")) { again.tap() }
            shot("now-playing-repeat")
            turnAround("now-playing")
            try need(ShellID.back).tap()
            try openCollections()
            try require(musicIsPlaying(), "Music stopped on the way to Collections")
            shot("collections-with-mini-player")
            turnAround("collections-with-mini-player")
            try need(ShellID.barActivity).tap()
            try need("activity-title")
            try require(musicIsPlaying(), "Music stopped on the way to Activity")
            shot("activity-with-mini-player")
            try need(ShellID.barMore).tap()
            try need(ShellID.morePanel)
            shot("more-with-mini-player")
            element(ShellID.barMore).tap()
            showShelf()
            try need("shelf-primary")
            shot("shelf-with-mini-player")
            turnAround("shelf-with-mini-player")
            try require(musicIsPlaying(), "Music stopped on the shelf")
        }

        stage("music plays while reading") {
            try require(musicIsPlaying(), "Music is not playing before the book opens")
            try openFromDetails("The Lighthouse Log")
            try need("page-number", timeout: 40)
            tap(x: 0.9)
            pause(1)
            tap(x: 0.9)
            pause(6)
            shot("reading-with-music")
            try showReaderBar("bar-contents")
            frontBar(ShellID.barShelf).tap()
            try need("shelf-primary")
            try require(musicIsPlaying(), "Music stopped while a book was read", timeout: 3)
        }

        stage("narration takes the sound from music") {
            try require(musicIsPlaying(), "Music is not playing before the narrated book opens")
            try openFromDetails("Narrated Tale")
            try need("page-number", timeout: 40)
            try showReaderBar("bar-contents")
            frontBar("bar-more").tap()
            try need("panel-more")
            try need("row-listen-from-this-page", timeout: 20).tap()
            try need("row-pause-narration", timeout: 20)
            let position = try need("narration-position")
            let start = position.label
            try require(position.label != start, "The narration does not move", timeout: 15)
            shot("narration-playing")
            turnAround("narration-playing")
            // Leave the book while it reads on. Music must have been paused, not mixed.
            frontBar(ShellID.barShelf).tap()
            try need("shelf-primary")
            try need("mini-player")
            try require(!musicIsPlaying(), "Music still plays under the narration", timeout: 3)
            shot("shelf-while-narrating")
            // Music by hand takes the sound back, and the narration stops.
            miniPlayPause.tap()
            try require(musicIsPlaying(), "Music did not resume")
            try openFromDetails("Narrated Tale")
            try need("page-number", timeout: 40)
            try showReaderBar("bar-contents")
            frontBar("bar-more").tap()
            try need("panel-more")
            try need("row-listen-from-this-page", timeout: 10)
            try require(!element("row-pause-narration").exists, "The narration still plays under the music", timeout: 2)
            shot("narration-yielded")
        }

        stage("video direct pauses music") {
            try require(musicIsPlaying(), "Music is not playing before the video opens")
            let episode = try episodeID(season: 1, episode: 2)
            try openDetails("Sample Show")
            shot("series")
            let row = try need("episode-\(episode)", timeout: 30)
            for _ in 0..<6 where !row.isHittable { app.swipeUp() }
            row.tap()
            try need("video-picture", timeout: 30)
            try require(pictureValue().first == "Playing" && pictureValue().contains("Remote direct"), "The MP4 episode does not play directly: \(pictureValue())", timeout: 40)
            shot("video-direct")
            try holdVideo()
            shot("video-controls")
            turnAround("video-controls")
            try leaveVideoPlayer()
            try need("mini-player")
            try require(!musicIsPlaying(), "Music plays again by itself after the video", timeout: 3)
            shot("after-video")
            miniPlayPause.tap()
            try require(musicIsPlaying(), "Music did not resume after the video")
        }

        stage("video hls pauses music") {
            let episode = try episodeID(season: 1, episode: 1)
            try openDetails("Sample Show")
            let row = try need("episode-\(episode)", timeout: 30)
            for _ in 0..<6 where !row.isHittable { app.swipeUp() }
            row.tap()
            try need("video-picture", timeout: 30)
            try require(pictureValue().first == "Playing" && pictureValue().contains("HLS copy"), "The Matroska episode does not play over HLS: \(pictureValue())", timeout: 90)
            shot("video-hls")
            try holdVideo()
            turnAround("video-hls")
            frontBar("bar-display").tap()
            try need("dialog-tracks")
            shot("video-tracks")
            turnAround("video-tracks")
            try need("dialog-tracks-done").tap()
            frontBar("bar-more").tap()
            try need("video-status")
            shot("video-status")
            frontBar("bar-more").tap()
            try leaveVideoPlayer()
            try require(!musicIsPlaying(), "Music plays again by itself after the video", timeout: 3)
            miniPlayPause.tap()
            try require(musicIsPlaying(), "Music did not resume after the video")
        }

        stage("notebook") {
            try openFromDetails("Demo Notebook")
            let page = try need("notebook-page", timeout: 40)
            shot("notebook")
            let before = page.value as? String ?? ""
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4)).press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
            try require(page.value as? String != before, "The stroke was not drawn")
            shot("notebook-drawn")
            turnAround("notebook")
            try need("notebook-foot").tap()
            try need("bar-pen").tap()
            try need("panel-pen")
            shot("notebook-pen")
            turnAround("notebook-pen")
        }

        stage("downloads") {
            for title in ["The Lighthouse Log", "Paper Rockets 01", "Field Notes on Tides", "First Light", "Demo Cartridge"] {
                try openDetails(title)
                try downloadFromDetails()
                shot("downloaded-\(title.replacingOccurrences(of: " ", with: "-"))")
            }
            try openCollections()
            let toolbar = try need("collections-toolbar")
            let offline = element("pill-offline")
            for _ in 0..<5 where offline.frame.maxX > toolbar.frame.maxX - 8 { toolbar.swipeLeft() }
            offline.tap()
            try need("offline-summary")
            shot("collections-offline")
            offline.tap()
        }

        stage("offline use") {
            if miniPlayer.exists, musicIsPlaying() { miniPlayPause.tap() }
            if element("mini-player-close").waitForExistence(timeout: 3) { element("mini-player-close").tap() }
            let track = try itemID("First Light", in: "music")
            try ask("server-stop")
            defer { try? ask("server-start") }
            // The shelf still lists everything, from the saved catalog.
            showShelf()
            try need(ShellID.barMore).tap()
            try need("row-refresh-the-library").tap()
            pause(3)
            shot("offline-shelf")

            try openFromDetails("The Lighthouse Log")
            try need("page-number", timeout: 40)
            tap(x: 0.9)
            try require(pageNumber.exists, "The downloaded EPUB does not read offline")
            shot("offline-epub")
            recover()

            try openFromDetails("Paper Rockets 01")
            try need("page-number", timeout: 40)
            // It opens where it was left. Every page is on the device: go to the first and read on.
            for _ in 0..<5 where !pageNumber.label.hasPrefix("Page 1 of ") {
                tap(x: 0.1)
                pause(0.8)
            }
            for page in 2...4 {
                tap(x: 0.9)
                try waitForPage(page)
            }
            try require(!element("reader-error").exists, "A page of the downloaded comic did not load offline", timeout: 1)
            shot("offline-cbz")
            recover()

            try openFromDetails("Field Notes on Tides")
            try need("page-number", timeout: 40)
            shot("offline-pdf")
            recover()

            try playTrack("First Light", id: track)
            element("mini-player-open").tap()
            let elapsed = try need("now-playing-elapsed")
            try require(seconds(elapsed.label) >= 3, "The downloaded track does not play offline: \(elapsed.label)", timeout: 20)
            try require(!element("playback-error").exists, "Playback error offline", timeout: 1)
            shot("offline-music")
            showShelf()

            try openDetails("Demo Cartridge")
            try require(element("detail-primary").label == "Play", "The downloaded game is not offered offline: \(element("detail-primary").label)")
            shot("offline-game")

            // Something that is not on the device says so and does not hang.
            try openFromDetails("Paper Rockets 02")
            pause(6)
            shot("offline-not-downloaded")
            recover()

            // A stroke drawn offline is kept on the device.
            try openFromDetails("Demo Notebook")
            if element("notebook-page").waitForExistence(timeout: 20) {
                let page = element("notebook-page")
                page.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7)).press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.75)))
                pause(2)
                element("notebook-foot").tap()
                pause(1)
            }
            shot("offline-notebook")
        }

        stage("activity") {
            pause(3)
            try need(ShellID.barMore).tap()
            try need("row-refresh-the-library").tap()
            try need(ShellID.barActivity).tap()
            try need("activity-title")
            shot("activity")
            let add = element("activity-empty-add").exists ? element("activity-empty-add") : app.buttons["Add time"].firstMatch
            guard add.waitForExistence(timeout: 5) else { throw Missing(description: "No way to add time on the Activity screen") }
            add.tap()
            try need("activity-editor-title")
            shot("activity-editor")
            let note = element("activity-note")
            for _ in 0..<5 where !note.isHittable { app.swipeUp() }
            if note.exists {
                note.tap()
                note.typeText("A note")
                shot("activity-editor-keyboard")
                try require(note.isHittable, "The keyboard covers the note field", timeout: 2)
            }
            app.swipeDown()
            try require(!app.keyboards.firstMatch.exists, "A drag down does not put the note's keyboard away", timeout: 3)
            turnAround("activity-editor")
            try need(ShellID.back).tap()
        }

        stage("game saves") {
            try openDetails("Demo Cartridge")
            let card = try need("game-saves-card", timeout: 20)
            for _ in 0..<6 where !card.isHittable { app.swipeUp() }
            shot("game-page")
            card.tap()
            try need("saves-hero-title")
            shot("saves")
            turnAround("saves")
            try need("saves-back").tap()
        }

        stage("themes") {
            try playTrack("First Light")
            showShelf()
            for theme in ["daylight", "midnight", "paper", "eink", "night"] {
                try need(ShellID.barMore).tap()
                try need(ShellID.morePanel)
                let chip = element("theme-\(theme)")
                guard chip.waitForExistence(timeout: 5) else { throw Missing(description: "No theme chip for \(theme)") }
                // The chips are one line that scrolls sideways.
                for _ in 0..<4 where !chip.isHittable { element("theme-daylight").swipeLeft() }
                chip.tap()
                shot("theme-\(theme)-more")
                element(ShellID.barMore).tap()
                shot("theme-\(theme)-shelf")
                try openCollections()
                shot("theme-\(theme)-collections")
                try need(ShellID.barActivity).tap()
                shot("theme-\(theme)-activity")
                try openDetails("Demo Cartridge")
                shot("theme-\(theme)-details")
                element("mini-player-open").tap()
                try need("now-playing")
                shot("theme-\(theme)-now-playing")
                showShelf()
                try openFromDetails("The Lighthouse Log")
                try need("page-number", timeout: 40)
                pause(1.5)
                shot("theme-\(theme)-epub")
                try showReaderBar("bar-contents")
                shot("theme-\(theme)-epub-bar")
                frontBar(ShellID.barShelf).tap()
                try need("shelf-primary")
                try openFromDetails("Field Notes on Tides")
                try need("page-number", timeout: 40)
                pause(1.5)
                shot("theme-\(theme)-pdf")
                try showReaderBar()
                frontBar(ShellID.barShelf).tap()
                try need("shelf-primary")
                try openFromDetails("Demo Notebook")
                try need("notebook-page", timeout: 40)
                shot("theme-\(theme)-notebook")
                frontBar(ShellID.barShelf).tap()
                try need("shelf-primary")
            }
        }

        stage("background and return") {
            if !miniPlayer.exists { try playTrack("First Light") }
            if !musicIsPlaying() { miniPlayPause.tap() }
            try require(musicIsPlaying(), "Music did not start")
            try openFromDetails("The Lighthouse Log")
            try need("page-number", timeout: 40)
            try require(pageNumber.value as? String == "ready", "The page did not settle", timeout: 30)
            let before = pageNumber.label
            XCUIDevice.shared.press(.home)
            pause(5)
            app.activate()
            try need("page-number", timeout: 20)
            try require(pageNumber.label == before, "The page changed while the app was away: \(before) then \(pageNumber.label)")
            shot("returned-to-book")
            try showReaderBar("bar-contents")
            frontBar(ShellID.barShelf).tap()
            try need("shelf-primary")
            try require(musicIsPlaying(), "Music stopped while the app was away", timeout: 3)
        }

        // Terminate with a comic open: the next launch, with no arguments, shows it again.
        var comicPage = ""
        stage("open a comic before the app ends") {
            try openFromDetails("Paper Rockets 01")
            try need("page-number", timeout: 40)
            tap(x: 0.9)
            pause(2)
            comicPage = pageNumber.label
        }
        // `stage` goes back to the shelf, which is right after a failure but not here.
        if failures.last?.hasPrefix("open a comic") != true {
            do {
                try openFromDetails("Paper Rockets 01")
                try need("page-number", timeout: 40)
                comicPage = pageNumber.label
                pause(2.5)
            } catch { failures.append("reopen the comic: \(error)") }
        }
        XCUIDevice.shared.press(.home)
        pause(3)
        app.terminate()
        launchApp(connected: false, keepData: true)
        stage("relaunch restores the comic") {
            try need("page-number", timeout: 40)
            try require(pageNumber.label == comicPage, "The comic came back at \(pageNumber.label), not \(comicPage)")
            shot("restored-comic")
        }
        stage("relaunch keeps the settings and the queue") {
            try need("shelf-primary", timeout: 30)
            try need("mini-player", timeout: 10)
            try require(!musicIsPlaying(), "The queue came back playing", timeout: 2)
            try need(ShellID.barMore).tap()
            let theme = try need("row-theme")
            try require(theme.value as? String == "Night", "The theme did not survive the relaunch: \(theme.value ?? "")", timeout: 2)
            shot("relaunched")
            let system = try need("theme-follow_system", timeout: 3)
            for _ in 0..<4 where !system.isHittable { element("theme-night").swipeRight() }
            system.tap()
            element(ShellID.barMore).tap()
        }

        XCTAssertTrue(failures.isEmpty, "\n" + failures.joined(separator: "\n"))
    }
}
