import XCTest

/// The series page, the player, its tracks and the next episode, against the demo library's
/// "Sample Show": season 1 has a Matroska episode (two audio tracks, three embedded subtitle tracks
/// and a sidecar) and two MP4 episodes, season 2 has two MP4 episodes.
///
/// `TEST_RUNNER_VIDEO_SHOTS=/folder` makes the tests write pictures there.
final class VideoUITests: CloudShelfUITestCase {
    private var episodes: [(id: String, season: Int, episode: Int, container: String)] = []

    /// Looks up the fixtures. Every test calls it first.
    private func prepare() throws {
        let data = try fetchJSON("/api/v1/libraries/video/items")
        let items = (data as? [String: Any])?["items"] as? [[String: Any]] ?? data as? [[String: Any]] ?? []
        episodes = items.compactMap { item in
            guard let anime = (item["media"] as? [String: Any])?["anime"] as? [String: Any], anime["series"] as? String == "Sample Show",
                  let id = item["id"] as? String else { return nil }
            return (id, anime["season"] as? Int ?? 0, anime["episode"] as? Int ?? 0, anime["container"] as? String ?? "")
        }.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
        try XCTSkipIf(episodes.count < 5, "The demo library needs Sample Show with five episodes. Run tools/ios-dev-server.sh setup with ffmpeg installed.")
        // Every run starts with nothing watched, so no episode resumes part-way.
        for episode in episodes { try send("DELETE", "/api/v1/video/progress/\(episode.id)") }
    }

    /// A request to the development server that blocks until it is answered. The tests here are not
    /// `async`: a failed assertion in an async test method does not come back from its tear-down.
    @discardableResult
    private func send(_ method: String, _ path: String) throws -> Data {
        var request = URLRequest(url: URL(string: Self.serverAddress + path)!)
        request.httpMethod = method
        request.setValue("Bearer \(Self.serverToken)", forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let done = expectation(description: "\(method) \(path)")
        nonisolated(unsafe) var result: Result<Data, any Error> = .success(Data())
        URLSession.shared.dataTask(with: request) { data, _, error in
            result = error.map { .failure($0) } ?? .success(data ?? Data())
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 30)
        return try result.get()
    }

    /// The `data` member of a GET on the development server.
    private func fetchJSON(_ path: String) throws -> Any {
        (try JSONSerialization.jsonObject(with: send("GET", path)) as? [String: Any])?["data"] ?? NSNull()
    }

    private func watchState() throws -> [String: [String: Any]] {
        let data = try fetchJSON("/api/v1/video/state") as? [String: Any]
        var rows: [String: [String: Any]] = [:]
        for row in data?["items"] as? [[String: Any]] ?? [] { if let id = row["itemId"] as? String { rows[id] = row } }
        return rows
    }

    private var picture: XCUIElement { element("video-picture") }
    /// The shelf under the player has a bar of its own. The player's is the one in front.
    private var playerShelf: XCUIElement { app.buttons.matching(identifier: "bar-shelf").allElementsBoundByIndex.last ?? element("bar-shelf") }

    /// "Playing, 3 s, Remote direct, Episode 02".
    private func pictureValue() -> [String] { (picture.value as? String ?? "").components(separatedBy: ", ") }
    private func seconds() -> Int { Int(pictureValue().dropFirst().first?.replacingOccurrences(of: " s", with: "") ?? "") ?? -1 }

    private func waitUntil(_ what: String, timeout: TimeInterval = 40, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        var met = condition()
        while !met, Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            met = condition()
        }
        XCTAssertTrue(met, "\(what). The picture says: \(picture.exists ? picture.value as? String ?? "nothing" : "no picture")")
    }

    /// The controls hide by themselves while a video plays. A tap on the picture brings them back.
    private func showControls() {
        // Away from the middle, where the play button is, and from the top, where a notice can sit.
        for _ in 0..<3 where !element("video-play").waitForExistence(timeout: 3) {
            picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        }
        waitFor(element("video-play"), timeout: 5)
    }

    private func shot(_ name: String) {
        attachScreenshot(name)
        guard let folder = ProcessInfo.processInfo.environment["VIDEO_SHOTS"] else { return }
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(device)-\(name).png"))
    }

    private func openPlayer(_ index: Int, stay: Bool = true) {
        launchApp(arguments: ["-openItem", episodes[index].id], defaults: stay ? ["videoControlsStay": "YES"] : [:])
        waitFor(picture, timeout: 40)
    }

    // MARK: Tests

    func testBrowseSeriesAndPlayAnEpisodeDirect() throws {
        try prepare()
        launchApp(arguments: ["-showDetails", episodes[0].id], defaults: ["videoControlsStay": "YES"])
        // One page for the series: Play, and the episodes under a heading per season.
        waitFor(app.staticTexts["Sample Show"], timeout: 40)
        XCTAssertTrue(app.staticTexts["Season 1"].waitForExistence(timeout: 10))
        let second = element("episode-\(episodes[1].id)")
        for _ in 0..<6 where !second.isHittable { app.swipeUp() }
        shot("series")
        XCTAssertTrue(app.staticTexts["Season 2"].exists)
        second.tap()

        waitFor(picture, timeout: 30)
        waitUntil("An MP4 episode plays from the original file") { pictureValue().first == "Playing" && pictureValue().contains("Remote direct") }
        XCTAssertEqual(pictureValue().last, "Episode 02")
        // Time really advances.
        let first = seconds()
        waitUntil("The position moves on") { seconds() >= first + 2 }
        showControls()
        shot("direct-controls")
        XCTAssertTrue(element("bar-display").exists)
        XCTAssertEqual(element("bar-display").label, "Tracks")

        // Pause, then seek: ten seconds on, ten seconds back.
        element("video-play").tap()
        waitUntil("Pause stops the picture") { pictureValue().first == "Paused" }
        let paused = seconds()
        element("video-forward").tap()
        waitUntil("Forward adds ten seconds, or stops at the end") { seconds() >= min(paused + 9, 14) }
        element("video-rewind").tap()
        element("video-rewind").tap()
        waitUntil("Rewind goes back, not past the start") { seconds() == 0 }
        XCTAssertEqual(element("video-position").label, "00:00")

        // A pause is a checkpoint. It is not a completion.
        var saved: [String: Any]?
        for _ in 0..<20 where saved == nil {
            saved = try watchState()[episodes[1].id]
            if saved == nil { Thread.sleep(forTimeInterval: 0.3) }
        }
        XCTAssertEqual(saved?["completed"] as? Bool, false)

        // Shelf leaves the player for the shelf.
        showControls()
        playerShelf.tap()
        waitForGone(picture)
        waitForShelf()
    }

    /// The app is ended with the player open and paused: the next launch brings the player back on
    /// the same episode, at its place, still paused. A player that was closed stays closed.
    func testPlayerComesBackAsItWasAfterTheAppIsEnded() throws {
        try prepare()
        launchApp(arguments: ["-showDetails", episodes[0].id], defaults: ["videoControlsStay": "YES"])
        waitFor(app.staticTexts["Sample Show"], timeout: 40)
        let second = element("episode-\(episodes[1].id)")
        for _ in 0..<6 where !second.isHittable { app.swipeUp() }
        second.tap()
        waitFor(picture, timeout: 30)
        waitUntil("The episode plays") { pictureValue().first == "Playing" && seconds() >= 3 }
        showControls()
        element("video-play").tap()
        waitUntil("Pause stops the picture") { pictureValue().first == "Paused" }
        let paused = seconds()
        // Settings reach the disk a moment after they change.
        Thread.sleep(forTimeInterval: 2)
        app.terminate()

        launchApp(defaults: ["videoControlsStay": "YES"], keepData: true)
        waitFor(picture, timeout: 40)
        waitUntil("The player is back on its episode, paused at its place") {
            pictureValue().first == "Paused" && pictureValue().last == "Episode 02" && abs(seconds() - paused) <= 1
        }
        showControls()
        element("video-play").tap()
        waitUntil("Play goes on from there") { pictureValue().first == "Playing" || seconds() > paused + 1 }

        // Shelf closes the player. After that nothing comes back.
        showControls()
        playerShelf.tap()
        waitForGone(picture)
        waitForShelf()
        Thread.sleep(forTimeInterval: 2)
        app.terminate()
        launchApp(keepData: true)
        waitForShelf()
        XCTAssertFalse(picture.waitForExistence(timeout: 4), "A closed player came back")
    }

    func testControlsLeaveWhileAVideoPlaysAndATapBringsThemBack() throws {
        try prepare()
        openPlayer(4, stay: false)
        waitUntil("The episode plays") { pictureValue().first == "Playing" }
        // The bar is on screen exactly while the controls are.
        waitForGone(element("video-play"), timeout: 12)
        XCTAssertFalse(element("bar-display").exists)
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        waitFor(element("video-play"), timeout: 5)
        XCTAssertTrue(element("bar-display").exists)
    }

    func testMatroskaPlaysThroughHLSAndTracksSwitch() throws {
        try prepare()
        openPlayer(0)
        // AVPlayer cannot open Matroska: the server's copy stream plays, and time advances.
        waitUntil("The Matroska episode plays over HLS", timeout: 90) { pictureValue().first == "Playing" && pictureValue().contains("HLS copy") }
        let first = seconds()
        waitUntil("The position moves on") { seconds() >= first + 2 }

        showControls()
        element("video-play").tap()
        element("bar-display").tap()
        let dialog = waitFor(element("dialog-tracks"))
        // Auto: the file's default audio. The device reads English, so nothing in French shows.
        XCTAssertEqual(element("tracks-audio-mode").label, "Audio (auto)")
        XCTAssertEqual(element("tracks-text-mode").label, "Subtitles (auto)")
        XCTAssertTrue(dialog.staticTexts["Otherwise, choices apply to this item only."].exists)
        let japanese = element("track-audio-audio:1"), french = element("track-audio-audio:2")
        XCTAssertTrue(japanese.label.hasPrefix("✓ Main mix"), japanese.label)
        XCTAssertTrue(japanese.label.contains("[jpn] → ja") && japanese.label.contains("aac · embedded · audio:1"), japanese.label)
        shot("tracks")

        // A manual subtitle track, then the other dub, remembered for the series.
        element("track-text-text:3").tap()
        waitUntil("The subtitle choice is manual") { element("tracks-text-mode").label == "Subtitles (manual)" }
        XCTAssertTrue(element("track-text-text:3").label.hasPrefix("✓ Release A Full Subtitles"))
        // ASS is carried as plain text only, and the dialog says so.
        for _ in 0..<8 where !french.isHittable { dialog.swipeUp() }
        XCTAssertTrue(element("track-text-text:5").label.contains("Limited fidelity: plain dialogue text only"), element("track-text-text:5").label)
        XCTAssertTrue(element("track-text-sidecar:\(sidecarID())").label.contains("Available as plain text"))
        for _ in 0..<8 where !element("tracks-series").isHittable { dialog.swipeDown() }
        element("tracks-series").tap()
        for _ in 0..<8 where !french.isHittable { dialog.swipeUp() }
        french.tap()
        waitUntil("The audio choice is manual") { element("tracks-audio-mode").label == "Audio (manual)" }
        XCTAssertTrue(french.label.hasPrefix("✓ Dub B") && !japanese.label.hasPrefix("✓"))

        // Languages: the device's defaults, as tags.
        element("dialog-tracks-languages").tap()
        waitFor(element("dialog-languages"))
        XCTAssertTrue((element("languages-subtitles").value as? String ?? "").lowercased().hasPrefix("en"))
        XCTAssertEqual(element("languages-forced").value as? String, "On")
        shot("languages")
        element("dialog-languages-cancel").tap()
        element("dialog-tracks-done").tap()
        waitForGone(dialog)

        // More: where the picture comes from, and what is selected.
        showControls()
        element("bar-more").tap()
        waitFor(element("video-status"))
        XCTAssertEqual(element("video-status-line").label, "HLS copy · Paused")
        let tracks = element("video-status-tracks").label
        XCTAssertTrue(tracks.contains("audio: Dub B") && tracks.contains("text: Release A Full Subtitles"), tracks)
        shot("status")
        // A stream cannot be handed to another player: the token would have to ride in the address.
        element("video-external-player").tap()
        XCTAssertTrue(app.alerts["External playback"].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        element("bar-more").tap()
        waitForGone(element("video-status"))

        // Back from the start, the embedded track's lines are drawn by the system, from the stream.
        showControls()
        element("video-rewind").tap()
        element("video-play").tap()
        waitUntil("The episode plays on") { pictureValue().first == "Playing" && seconds() >= 2 }
        shot("hls-subtitles")
        // The sidecar file is not in the stream. Its WebVTT copy is drawn by the app.
        showControls()
        element("video-play").tap()
        element("video-rewind").tap()
        waitUntil("Paused at the start") { pictureValue().first == "Paused" && seconds() <= 2 }
        element("bar-display").tap()
        waitFor(element("dialog-tracks"))
        let sidecar = element("track-text-sidecar:\(sidecarID())")
        for _ in 0..<8 where !sidecar.isHittable { element("dialog-tracks").swipeUp() }
        sidecar.tap()
        element("dialog-tracks-done").tap()
        waitFor(element("video-caption"), timeout: 20)
        XCTAssertEqual(element("video-caption").label, "Bonjour café")
        shot("sidecar-caption")

        // The choices are still there when the same episode opens again.
        app.terminate()
        launchApp(arguments: ["-openItem", episodes[0].id], defaults: ["videoControlsStay": "YES"], keepData: true)
        waitFor(picture, timeout: 40)
        // The clip is twelve seconds long: hold it at once, before the next episode can take over.
        waitUntil("The player has its queue") { element("video-play").exists && element("video-play").isEnabled }
        element("video-play").tap()
        waitUntil("The episode is ready again", timeout: 60) { pictureValue().first == "Paused" && pictureValue().contains("HLS copy") }
        XCTAssertEqual(pictureValue().last, "Episode 01")
        showControls()
        element("bar-display").tap()
        waitFor(element("dialog-tracks"))
        XCTAssertEqual(element("tracks-audio-mode").label, "Audio (manual)")
        XCTAssertTrue(element("track-audio-audio:2").label.hasPrefix("✓ Dub B"))
        XCTAssertEqual(element("tracks-text-mode").label, "Subtitles (manual)")
    }

    func testNextPreviousAndTheNextEpisodeByItself() throws {
        try prepare()
        openPlayer(1)
        waitUntil("Episode 2 plays") { pictureValue().first == "Playing" && pictureValue().last == "Episode 02" }
        showControls()
        XCTAssertEqual(element("video-title").label, "Episode 02")
        element("video-next").tap()
        waitUntil("Next goes to episode 3") { pictureValue().last == "Episode 03" }
        // Early in an episode, Previous goes to the one before. Later it restarts the episode,
        // so hold the picture at its start first.
        showControls()
        element("video-play").tap()
        element("video-rewind").tap()
        waitUntil("Held at the start of episode 3") { pictureValue().first == "Paused" && seconds() == 0 && pictureValue().last == "Episode 03" }
        element("video-previous").tap()
        waitUntil("Previous goes back to episode 2") { pictureValue().last == "Episode 02" }
        showControls()
        element("video-next").tap()
        waitUntil("Next goes to episode 3 again") { pictureValue().last == "Episode 03" }
        showControls()
        if pictureValue().first == "Paused" { element("video-play").tap() }

        // Episode 3 is the last of season 1. At its end, season 2 starts by itself, from the top.
        waitUntil("Episode 3 plays") { pictureValue().first == "Playing" && seconds() >= 1 }
        waitUntil("The next episode starts by itself", timeout: 60) { pictureValue().first == "Playing" && seconds() <= 8 && self.titleIsSeasonTwo() }
        // Only the episode that played to its end is watched.
        var rows: [String: [String: Any]] = [:]
        for _ in 0..<20 where rows[episodes[2].id]?["completed"] as? Bool != true {
            rows = try watchState()
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertEqual(rows[episodes[2].id]?["completed"] as? Bool, true)
        XCTAssertEqual(rows[episodes[2].id]?["positionSeconds"] as? Double, rows[episodes[2].id]?["durationSeconds"] as? Double)
        XCTAssertNotEqual(rows[episodes[1].id]?["completed"] as? Bool, true)

        // The series page says so, and where the other episode stands.
        showControls()
        playerShelf.tap()
        waitForShelf()
        app.terminate()
        launchApp(arguments: ["-showDetails", episodes[0].id], keepData: true)
        let third = element("episode-\(episodes[2].id)")
        waitFor(third, timeout: 40)
        let watched = app.staticTexts["Watched"]
        XCTAssertTrue(watched.waitForExistence(timeout: 40), "The finished episode reads Watched")
        XCTAssertEqual(app.staticTexts.matching(identifier: "Watched").count, 1)
        for _ in 0..<6 where !watched.isHittable { app.swipeUp() }
        shot("series-watched")
    }

    /// The player's queue is the whole series: after season 1 comes season 2, episode 1, whose item title is also "Episode 01".
    private func titleIsSeasonTwo() -> Bool {
        // The picture's value ends with the title. Episode 03 has ended once it reads Episode 01.
        pictureValue().last == "Episode 01"
    }

    private func sidecarID() -> String {
        // The sidecar's row carries its file ID. Find it from what is on screen.
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'track-text-sidecar:'"))
        return rows.firstMatch.identifier.replacingOccurrences(of: "track-text-sidecar:", with: "")
    }
}
