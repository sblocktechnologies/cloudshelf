import XCTest

/// Music against the development server's demo library: browsing, playing, Now Playing, the queue,
/// favorites, playlists, lyrics and the equalizer. The library needs the albums "Night Signals"
/// (with a synced lyrics file), "Field Day", "Two Rooms" and the Opus track of "Format Tests".
final class MusicUITests: CloudShelfUITestCase {
    private var screenshots: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".local/ios-dev/screenshots/music")
    }

    /// Saves the screen with the results and under `.local/ios-dev/screenshots/music`, named by device.
    private func shot(_ name: String) {
        attachScreenshot(name)
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        try? FileManager.default.createDirectory(at: screenshots, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: screenshots.appendingPathComponent("\(device)-\(name).png"))
    }

    /// A track's ID from the server's catalog. Not async: a failed async test does not get through tear down.
    private func trackID(_ title: String, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        var request = URLRequest(url: URL(string: Self.serverAddress + "/api/v1/libraries/music/items")!)
        request.setValue("Bearer \(Self.serverToken)", forHTTPHeaderField: "Authorization")
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var body: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            body = data
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 20)
        let root = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let items = (root?["data"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return try XCTUnwrap(items.first { $0["title"] as? String == title }?["id"] as? String, "The demo library has no track \(title)",
                             file: file, line: line)
    }

    /// The numbers the app publishes with `-musicProbe YES`.
    private func probe() -> [String: Double] {
        let text = element("music-probe").value as? String ?? ""
        var values: [String: Double] = [:]
        for pair in text.split(separator: " ") {
            let parts = pair.split(separator: "=")
            if parts.count == 2, let number = Double(parts[1]) { values[String(parts[0])] = number }
        }
        return values
    }

    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private func waitUntil(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }

    /// Opens an album's page and starts one of its tracks, then opens Now Playing.
    private func playFromAlbum(_ title: String, arguments: [String] = []) throws -> String {
        let id = try trackID(title)
        launchApp(arguments: ["-showDetails", id, "-musicProbe", "YES"] + arguments)
        let row = waitFor(element("track-\(id)"), timeout: 40)
        row.tap()
        waitFor(element("mini-player"))
        XCTAssertEqual(element("mini-player-title").label, title)
        element("mini-player-open").tap()
        waitFor(element("now-playing"))
        return id
    }

    func testMusicHomeBrowsesAlbumsArtistsAndSearch() {
        launchApp(arguments: ["-route", "library:music"])
        waitFor(element("music-home"), timeout: 40)
        waitFor(element("album-grid"))
        XCTAssertEqual(element("music-title").label, "Music")
        XCTAssertTrue(element("music-shuffle-all").isEnabled)
        waitFor(element("playlist-favorites"))
        let count = waitFor(element("music-album-count")).label
        XCTAssertTrue(count.hasSuffix(" of \(count.split(separator: " ").last ?? "")"), count)
        shot("home")

        // A genre narrows the grid and renames its heading.
        // The genre chips follow the sort chips on one sideways-scrolling line.
        element("chip-artist").swipeLeft()
        element("chip-folk").tap()
        waitFor(app.staticTexts["Results"])
        XCTAssertTrue(element("music-album-count").label.hasPrefix("2 of"), element("music-album-count").label)
        element("chip-folk").tap()
        waitFor(app.staticTexts["Albums"])
        element("chip-folk").swipeRight()
        element("chip-year").tap()
        XCTAssertTrue(element("chip-year").isSelected)

        // Search finds an album by its artist.
        let field = element(ShellID.searchField)
        field.tap()
        field.typeText("ada voss")
        waitFor(app.staticTexts["Results"])
        shot("home-search")
        app.buttons["Clear text"].tap()

        // An artist opens their own screen.
        let artist = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'artist-' AND label CONTAINS 'The Kestrels'")).firstMatch
        waitFor(artist).tap()
        waitFor(element("artist-screen"))
        XCTAssertEqual(element("artist-name").label, "The Kestrels")
        waitFor(app.staticTexts["2 albums · 7 tracks"])
        shot("artist")
        element("artist-play").tap()
        waitFor(element("mini-player"))
        element(ShellID.back).tap()
        waitFor(element("music-home"))
    }

    func testPlaysAudioThroughTheTapWithTheEqualizer() throws {
        _ = try playFromAlbum("First Light")
        XCTAssertEqual(element("now-playing-title").label, "First Light")
        // Player time advances and the tap puts out sound.
        waitUntil("playback to start") { (probe()["position"] ?? 0) > 1 }
        let first = probe()
        XCTAssertEqual(first["tap"], 1, "No sound tap is attached: \(first)")
        XCTAssertGreaterThan(first["frames"] ?? 0, 0)
        XCTAssertGreaterThan(first["peak"] ?? 0, 0.001, "The tap is silent: \(first)")
        shot("now-playing")

        // The equalizer: on, a preset, and the levels follow.
        element("now-playing-more").tap()
        app.buttons["Sound"].tap()
        waitFor(element("sound-sheet"))
        XCTAssertEqual(element("equalizer-summary").label, "Off")
        shot("sound")
        element("equalizer-open").tap()
        waitFor(element("equalizer-screen"))
        element("chip-rock").tap()
        waitUntil("the Rock preset") { self.element("band-level-0").label == "5 dB" }
        XCTAssertEqual(element("band-level-4").label, "-1 dB")
        XCTAssertEqual(element("equalizer-switch").value as? String, "1")
        // A band dragged by hand makes the setting Custom.
        let band = element("band-2").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        band.press(forDuration: 0.1, thenDragTo: element("band-2").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
        waitUntil("the dragged band") { self.element("band-level-2").label != "3 dB" }
        shot("equalizer")
        element(ShellID.back).tap()
        waitFor(element("now-playing"))
        let before = probe()
        var now = before
        let deadline = Date().addingTimeInterval(20)
        var sounds = false
        while !sounds, Date() < deadline {
            pause(0.3)
            let last = now
            now = probe()
            // The count starts again with each track, so it is compared with the reading before it.
            sounds = (now["frames"] ?? 0) > (last["frames"] ?? 0) && (now["peak"] ?? 0) > 0.001
        }
        XCTAssertTrue(sounds, "No sound through the equalizer: before \(before), now \(now), playing \(element("now-playing-title").label), \(element("play-pause").label)")
        element("now-playing-more").tap()
        app.buttons["Sound"].tap()
        XCTAssertEqual(waitFor(element("equalizer-summary")).label, "Custom")
        // Speed and the sleep timer.
        element("chip-1.5×").tap()
        XCTAssertTrue(element("chip-1.5×").isSelected)
        element("chip-normal").tap()
        element("chip-15-min").tap()
        XCTAssertTrue(waitFor(element("sleep-countdown")).label.hasPrefix("Pausing in 1"), element("sleep-countdown").label)
        element("sleep-cancel").tap()
        waitForGone(element("sleep-countdown"))
    }

    func testNowPlayingTransportFavoriteLyricsAndQueue() throws {
        _ = try playFromAlbum("First Light")
        waitUntil("playback to start") { (probe()["position"] ?? 0) > 0.5 }

        // Pause and play. The button changes at once.
        let playPause = element("play-pause")
        XCTAssertEqual(playPause.label, "Pause")
        playPause.tap()
        XCTAssertEqual(playPause.label, "Play")
        let paused = probe()["position"] ?? 0
        pause(1.2)
        XCTAssertEqual(probe()["position"] ?? 0, paused, accuracy: 0.3)
        playPause.tap()
        XCTAssertEqual(playPause.label, "Pause")

        // Shuffle and repeat cycle through their states.
        XCTAssertEqual(element("shuffle").label, "Shuffle off")
        element("shuffle").tap()
        XCTAssertEqual(element("shuffle").label, "Shuffle on")
        element("shuffle").tap()
        for label in ["Repeat all", "Repeat one", "Repeat off"] {
            element("repeat").tap()
            XCTAssertEqual(element("repeat").label, label)
        }

        // The heart.
        let heart = element("now-playing-favorite")
        if heart.label == "Remove from favorites" { heart.tap() }
        waitUntil("an empty heart") { heart.label == "Add to favorites" }
        heart.tap()
        waitUntil("a full heart") { heart.label == "Remove from favorites" }
        heart.tap()
        waitUntil("an empty heart again") { heart.label == "Add to favorites" }

        // Synced lyrics replace the art, and a tap on a line seeks to it.
        element("lyrics-toggle").tap()
        waitFor(element("lyrics-panel"))
        waitFor(element("lyric-3")).tap()
        waitUntil("the seek to the tapped line") { (self.probe()["position"] ?? 0) >= 12 }
        shot("lyrics")
        element("lyrics-toggle").tap()
        waitFor(element("now-playing-art"))

        // Next, by the button and by a swipe on the art. Previous is on once there is a track before.
        XCTAssertFalse(element("previous").isEnabled && (probe()["position"] ?? 0) <= 3)
        element("next").tap()
        waitUntil("the second track") { self.element("now-playing-title").label == "Relay" }
        element("now-playing-art").swipeLeft()
        waitUntil("the third track") { self.element("now-playing-title").label == "Last Call" }
        XCTAssertFalse(element("next").isEnabled)
        element("now-playing-art").swipeRight()
        waitUntil("the second track again") { self.element("now-playing-title").label == "Relay" }

        // Paused, so the short demo tracks do not move on under the queue.
        playPause.tap()
        XCTAssertEqual(playPause.label, "Play")

        // The queue opens from the bar's second place.
        element("bar-queue").tap()
        waitFor(element("queue-list"))
        XCTAssertTrue(element("queue-count").label.hasPrefix("3 tracks"), element("queue-count").label)
        XCTAssertTrue(element("queue-row-1").isSelected)
        shot("queue")
        // Hold and drag the first row below the last.
        XCTAssertTrue(element("queue-row-0").label.contains("First Light"))
        element("queue-handle-0").press(forDuration: 1.0, thenDragTo: element("queue-handle-2"), withVelocity: .slow, thenHoldForDuration: 0.5)
        waitUntil("the reorder") { self.element("queue-row-0").label.contains("Relay") }
        XCTAssertTrue(element("queue-row-0").isSelected, "The current track did not follow its row")
        // Remove a row, then jump to another.
        let last = (0..<3).first { self.element("queue-row-\($0)").label.contains("First Light") } ?? 2
        element("queue-remove-\(last)").tap()
        waitUntil("the removal") { self.element("queue-count").label.hasPrefix("2 tracks") }
        element("queue-row-1").tap()
        waitUntil("the jump") { self.element("queue-row-1").isSelected }

        // Save the queue as a playlist.
        let name = "Queue \(Int.random(in: 1000...9999))"
        element("queue-save").tap()
        let field = waitFor(app.alerts.textFields.firstMatch)
        field.typeText(name)
        app.alerts.buttons["Save"].tap()
        waitForGone(element("queue-list"))

        element(ShellID.back).tap()
        waitFor(element("mini-player"))

        // The playlist is on the music home. Open it and delete it.
        element("detail-more").tap()
        app.buttons["Music library"].tap()
        waitFor(element("music-home"))
        let row = element("playlist-\(name)")
        for _ in 0..<4 where !row.exists { app.swipeUp(velocity: .slow) }
        waitFor(row).tap()
        waitFor(element("playlist-screen"))
        XCTAssertTrue(element("playlist-line").label.hasPrefix("2 tracks"), element("playlist-line").label)
        element("playlist-more").tap()
        app.buttons["Delete playlist"].tap()
        app.alerts.buttons["Delete"].tap()
        waitFor(element("music-home"))
        waitForGone(row)
    }

    func testPlaylistCreateAddReorderRenameAndDelete() throws {
        let relay = try trackID("Relay")
        let first = try trackID("First Light")
        let last = try trackID("Last Call")
        launchApp(arguments: ["-showDetails", relay])
        waitFor(element("track-\(relay)"), timeout: 40)

        // The album's Add to playlist button opens the picker. Create makes a playlist of the album.
        let name = "Mix \(Int.random(in: 1000...9999))"
        app.buttons["Add to playlist"].firstMatch.tap()
        waitFor(element("playlist-picker"))
        shot("playlist-picker")
        element("picker-create").tap()
        let field = waitFor(app.alerts.textFields.firstMatch)
        XCTAssertFalse(app.alerts.buttons["Create"].isEnabled)
        field.typeText(name)
        app.alerts.buttons["Create"].tap()
        waitForGone(element("playlist-picker"))

        // The picker now marks the album as already there.
        app.buttons["Add to playlist"].firstMatch.tap()
        waitFor(element("playlist-picker"))
        waitFor(app.descendants(matching: .any)["Already added"])
        app.swipeDown(velocity: .fast)
        if element("playlist-picker").exists { element("playlist-picker").swipeDown(velocity: .fast) }
        waitForGone(element("playlist-picker"))

        element("detail-more").tap()
        app.buttons["Music library"].tap()
        waitFor(element("music-home"))
        XCTAssertEqual(element("music-title").label, "Music")
        let row = element("playlist-\(name)")
        for _ in 0..<4 where !row.exists { app.swipeUp(velocity: .slow) }
        waitFor(row).tap()
        waitFor(element("playlist-screen"))
        XCTAssertTrue(element("playlist-line").label.hasPrefix("3 tracks · 1:15"), element("playlist-line").label)
        waitFor(app.staticTexts["Hold a row to reorder"])
        shot("playlist")

        func order() -> [String] {
            [first, relay, last].sorted { self.element("playlist-track-\($0)").frame.minY < self.element("playlist-track-\($1)").frame.minY }
        }
        XCTAssertEqual(order(), [first, relay, last])
        // Hold the first row and drop it below the last.
        element("playlist-handle-\(first)").press(forDuration: 1.0, thenDragTo: element("playlist-handle-\(last)"), withVelocity: .slow, thenHoldForDuration: 0.5)
        waitUntil("the reorder") { order() == [relay, last, first] }

        // Remove one track, then play the playlist from a row.
        element("playlist-remove-\(last)").tap()
        waitUntil("the removal") { self.element("playlist-line").label.hasPrefix("2 tracks") }
        element("playlist-track-\(first)").tap()
        waitFor(element("mini-player"))
        XCTAssertEqual(element("mini-player-title").label, "First Light")

        // Rename, then delete.
        element("playlist-more").tap()
        app.buttons["Rename"].tap()
        let rename = waitFor(app.alerts.textFields.firstMatch)
        rename.typeText(" B")
        app.alerts.buttons["Save"].tap()
        waitUntil("the new name") { self.element("playlist-title").label == name + " B" }
        element("playlist-more").tap()
        app.buttons["Delete playlist"].tap()
        waitFor(app.alerts.staticTexts["The tracks stay in your library."])
        app.alerts.buttons["Delete"].tap()
        waitFor(element("music-home"))
        waitForGone(element("playlist-\(name) B"))

        // The mini player: pause shows Close, and Close takes the bar away.
        element("play-pause").tap()
        waitFor(element("mini-player-close")).tap()
        waitForGone(element("mini-player"))
    }

    func testOpusTrackShowsTheFormatError() throws {
        let id = try trackID("Opus Tone")
        launchApp(arguments: ["-openItem", id])
        waitFor(element("now-playing"), timeout: 40)
        XCTAssertEqual(waitFor(element("playback-error")).label, "This format cannot be decoded on this device")
        XCTAssertEqual(element("play-pause").label, "Play")
        waitFor(element("playback-retry")).tap()
        waitFor(element("playback-error"))
        shot("format-error")
    }

    func testQueueComesBackPausedAfterARelaunch() throws {
        _ = try playFromAlbum("Gate")
        waitUntil("playback to start") { (probe()["position"] ?? 0) > 2 }
        element("play-pause").tap()
        XCTAssertEqual(element("play-pause").label, "Play")
        app.terminate()
        launchApp(arguments: ["-musicProbe", "YES"], keepData: true)
        waitForShelf()
        // The mini player shows the track, and nothing plays until Play.
        waitFor(element("mini-player"), timeout: 40)
        XCTAssertEqual(element("mini-player-title").label, "Gate")
        XCTAssertEqual(element("play-pause").label, "Play")
        element("mini-player-open").tap()
        waitFor(element("now-playing"))
        let position = probe()["position"] ?? 0
        XCTAssertGreaterThan(position, 1.5)
        pause(1.5)
        XCTAssertEqual(probe()["position"] ?? 0, position, accuracy: 0.01)
        element("play-pause").tap()
        waitUntil("playback to go on from the saved place") { (self.probe()["position"] ?? 0) > position + 1 }
    }
}
