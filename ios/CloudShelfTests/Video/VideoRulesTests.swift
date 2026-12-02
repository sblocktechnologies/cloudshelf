import Foundation
import Testing
@testable import CloudShelf

/// The track rules, against Android's `TrackPolicyTest`.
struct VideoTrackRuleTests {
    private func text(_ id: String, _ title: String, _ lang: String? = "fra", forced: Bool = false, isDefault: Bool = false) -> VideoTrack {
        VideoTrack(id: id, kind: "text", title: title, rawLanguage: lang, codec: "ass", isDefault: isDefault, forced: forced)
    }
    private let french = PlaybackLanguages(subtitles: ["fr"], understood: ["fr"])
    private let audio = VideoTrack(id: "a", kind: "audio", title: "Original", rawLanguage: "jpn", codec: "aac", isDefault: true)

    private func with(_ base: PlaybackLanguages, _ change: (inout PlaybackLanguages) -> Void) -> PlaybackLanguages {
        var copy = base
        change(&copy)
        return copy
    }

    private func with(_ base: VideoTrack, _ change: (inout VideoTrack) -> Void) -> VideoTrack {
        var copy = base
        change(&copy)
        return copy
    }

    @Test func aliasesPreserveScriptRegionAndUnknown() {
        for alias in ["fre", "fra", "fr"] { #expect(TrackLanguage.normalize(alias) == "fr") }
        #expect(TrackLanguage.normalize("ger") == "de")
        #expect(TrackLanguage.normalize("jpn") == "ja")
        #expect(TrackLanguage.normalize("chi-Hant-TW") == "zh-hant-tw")
        for unknown in [nil, "", "und", "zxx", "mul"] as [String?] { #expect(TrackLanguage.normalize(unknown) == nil) }
        #expect(TrackLanguage.matches("zh", "zh-hant-tw"))
        #expect(!TrackLanguage.matches("zh-Hans", "zh-hant"))
        #expect(TrackLanguage.matches("en-US", "en"))
        #expect(TrackLanguage.matches("fr-CA", "fr"))
        #expect(!TrackLanguage.matches("pt-BR", "pt-pt"))
        #expect(TrackLanguage.list("ja, EN_us, ja, und") == ["ja", "en-us"])
    }

    @Test func dialogueNeverFallsBackToForcedSignsOrAnotherLanguage() {
        let full = text("full", "Release A Full Subtitles")
        let signs = text("signs", "Signs/Songs", forced: true, isDefault: true)
        #expect(TrackPolicy.subtitles([signs, full], audio: audio, french).track == full)
        #expect(TrackPolicy.subtitles([signs, full], audio: audio, with(french) { $0.subtitles = ["fr-CA"] }).track == full)
        #expect(TrackPolicy.subtitles([signs, text("other", "Full Subtitles", "deu")], audio: audio, french).track == nil)
        #expect(TrackPolicy.subtitles([], audio: audio, french).notice.contains("No matching dialogue"))
        #expect(TrackPolicy.subtitles([text("unknown", "Italian Subs", nil)], audio: audio, french).track == nil)
    }

    @Test func understoodAudioUsesOnlySuitableForcedUnlessAlwaysOrCaptions() {
        let general = text("g", "General")
        let signs = text("s", "Signs", forced: true)
        let understood = with(audio) { $0.rawLanguage = "fre" }
        #expect(TrackPolicy.subtitles([general, signs], audio: understood, french).track == signs)
        #expect(TrackPolicy.subtitles([signs], audio: understood, with(french) { $0.automaticForced = false }).track == nil)
        #expect(TrackPolicy.subtitles([general, signs], audio: understood, with(french) { $0.always = true }).track == general)
        #expect(TrackPolicy.subtitles([general, signs], audio: understood, with(french) { $0.captions = true }).track == general)
    }

    @Test func accessibilityAndCommentaryRemainDistinct() {
        let general = text("g", "Release A")
        let sdh = with(general) { $0.id = "sdh"; $0.title = "Release A SDH"; $0.dispositions = ["hearing_impaired": 1] }
        let commentary = with(general) { $0.id = "comment"; $0.dispositions = ["comment": 1]; $0.isDefault = true }
        #expect(TrackPolicy.subtitles([commentary, general, sdh], audio: audio, with(french) { $0.captions = true }).track == sdh)
        #expect(TrackPolicy.subtitles([commentary, general, sdh], audio: audio, french).track == general)
        #expect(TrackPolicy.manual(sdh.semantic, [general, commentary]) == nil)
        #expect(TrackPolicy.audio([with(audio) { $0.dispositions = ["comment": 1] }], french).track == nil)
        let description = with(audio) { $0.id = "ad"; $0.dispositions = ["visual_impaired": 1] }
        #expect(TrackPolicy.audio([description, audio], french).track == audio)
        #expect(TrackPolicy.audio([audio, description], with(french) { $0.audioDescription = true }).track == description)
    }

    @Test func manualUsesSemanticsNotIndicesAndKeepsDubAfterCodecChange() {
        let chosen = with(audio) { $0.title = "Dub B"; $0.rawLanguage = "eng"; $0.codec = "eac3"; $0.channels = 6 }
        let next = with(chosen) { $0.id = "77"; $0.codec = "ac3"; $0.sourceIndex = 77 }
        #expect(TrackPolicy.manual(chosen.semantic, [next, with(chosen) { $0.id = "4"; $0.title = "Dub A" }]) == next)
        #expect(TrackPolicy.manual(chosen.semantic, [next, with(next) { $0.id = "88" }]) == nil)
        #expect(TrackPolicy.manual(chosen.semantic, [with(next) { $0.rawLanguage = nil }]) == nil)
        #expect(TrackPolicy.manual(chosen.semantic, [with(next) { $0.title = "Dub C" }]) == nil)
        #expect(TrackPolicy.manual(with(chosen) { $0.title = "" }.semantic, [with(next) { $0.title = "" }]) == nil)
    }

    @Test func audioAutoFollowsPreferenceThenDefaultThenOriginal() {
        let ja = with(audio) { $0.id = "ja" }
        let en = VideoTrack(id: "en", kind: "audio", title: "Dub", rawLanguage: "eng", codec: "aac")
        let original = VideoTrack(id: "orig", kind: "audio", title: "Other", rawLanguage: "jpn", codec: "aac", dispositions: ["original": 1])
        #expect(TrackPolicy.audio([en, ja], PlaybackLanguages()).track == ja)
        #expect(TrackPolicy.audio([ja, en], PlaybackLanguages(audio: ["en", "ja"])).track == en)
        #expect(TrackPolicy.audio([ja, original], PlaybackLanguages(preferOriginal: true)).track == original)
        let missed = TrackPolicy.audio([ja], PlaybackLanguages(audio: ["de"]))
        #expect(missed.track == ja && missed.notice == "Preferred audio language unavailable. Using Original.")
        #expect(TrackPolicy.audio([], PlaybackLanguages()).notice.hasPrefix("No supported main audio."))
    }

    @Test func legacyConvertedEmbeddedCopiesAreNotNewTracks() {
        let data = TrackJSON.object(#"{"fileSha256":"r","subtitleStreams":[{"index":5,"codec":"ass","language":"eng","title":"A"}],"textTracks":[{"fileId":"stream-5","name":"A","url":"https://example.invalid/a.vtt"}]}"#)
        let tracks = TrackJSON.inventory(data)
        #expect(tracks.count == 1 && tracks[0].codec == "ass" && tracks[0].url.isEmpty && tracks[0].id == "text:5")
        let absent = TrackJSON.inventory(TrackJSON.object(#"{"subtitleStreams":[{"index":14,"codec":"ass","title":"Italian Subs"}]}"#))[0]
        #expect(absent.language == nil && !absent.languageKnown)
    }

    @Test func inventoryReadsSidecarsAndASavedTrackRoundTrips() {
        let data = TrackJSON.object(#"""
        {"fileId":"f","fileSha256":"sha","audioStreams":[{"index":1,"codec":"eac3","rawLanguage":"eng","languageKnown":true,"title":"English (Netflix Dub)","channels":6,"channelLayout":"5.1(side)","sampleRate":"48000","dispositions":{"dub":1,"default":0}}],
         "subtitleStreams":[{"index":1,"codec":"srt","external":true,"fileId":"side","fileSha256":"s2","languageKnown":true,"languageHint":"fr","hintBasis":"filename suffix (not verified)","title":"fr"}],
         "sourceTextTracks":[{"fileId":"side","fileSha256":"s2","name":"a.fr.srt","url":"https://example.invalid/side.source?sha=s2"}]}
        """#)
        let tracks = TrackJSON.inventory(data)
        #expect(tracks.map(\.id) == ["audio:1", "sidecar:side"])
        #expect(tracks[0].roles == ["dub"] && tracks[0].revision == "sha" && tracks[0].language == "en")
        #expect(tracks[1].mime == "application/x-subrip" && tracks[1].revision == "s2" && tracks[1].url.hasSuffix("side.source?sha=s2"))
        let saved = TrackJSON.encode(tracks[0])
        #expect(saved["url"] == nil)
        var decoded = TrackJSON.decode(TrackJSON.object(TrackJSON.string(saved)))
        #expect(decoded == tracks[0])
        decoded = TrackJSON.decode(TrackJSON.object(TrackJSON.string(TrackJSON.encode(tracks[1]))))
        #expect(decoded?.url == "" && decoded?.rawLanguage == nil && decoded?.fileId == "side")
    }

    @Test func descriptionLinesMatchAndroid() {
        let track = VideoTrack(id: "audio:2", kind: "audio", title: "Dub", rawLanguage: "fra", codec: "aac", channels: 2, layout: "stereo",
                               isDefault: true, dispositions: ["dub": 1], profile: "LC", sampleRate: "48000")
        let lines = TrackText.description(track, locale: Locale(identifier: "en_US")).components(separatedBy: "\n")
        #expect(lines == ["French [fra] → fr", "aac · embedded · audio:2", "2 channels stereo LC 48000 Hz", "default, dub"])
        let unknown = TrackText.description(VideoTrack(id: "text:3", kind: "text", title: "Signs", languageKnown: false))
        #expect(unknown.hasPrefix("Language unknown (source tag unavailable)\nUnknown codec · embedded · text:3"))
        #expect(unknown.contains("Signs/songs hint from title; not verified"))
    }
}

/// Remembered choices: per item, per series, and what happens on another episode.
@Suite(.serialized)
struct VideoTrackMemoryTests {
    private func store() -> VideoTrackStore {
        let name = "video-track-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return VideoTrackStore(defaults: defaults, deviceLanguages: { ["en-US"] }, captionsEnabled: { false })
    }

    private func tracks(revision: String, audioCodec: String = "aac") -> [VideoTrack] {
        [VideoTrack(id: "audio:1", kind: "audio", title: "Main mix", rawLanguage: "jpn", codec: audioCodec, isDefault: true, revision: revision),
         VideoTrack(id: "audio:2", kind: "audio", title: "Dub B", rawLanguage: "fra", codec: audioCodec, revision: revision),
         VideoTrack(id: "text:3", kind: "text", title: "Release A Full Subtitles", rawLanguage: "eng", codec: "subrip", revision: revision),
         VideoTrack(id: "text:5", kind: "text", title: "Signs/Songs", rawLanguage: "eng", codec: "ass", isDefault: true, forced: true, revision: revision)]
    }

    @Test func defaultsComeFromTheDevice() {
        let store = store()
        let prefs = store.preferences()
        #expect(prefs.audio.isEmpty && prefs.subtitles == ["en-us"] && prefs.understood == ["en-us"])
        #expect(prefs.automaticForced && !prefs.always && !prefs.captions && !prefs.preferOriginal && !prefs.audioDescription)
        // Japanese audio is not understood, so English dialogue shows. The signs track is never dialogue.
        let auto = store.decide(itemID: "e1", seriesID: "s", revision: "r1", available: tracks(revision: "r1"))
        #expect(auto.audio?.id == "audio:1" && auto.text?.id == "text:3" && auto.audioMode == "auto" && auto.textMode == "auto" && auto.notice.isEmpty)
    }

    @Test func languagesAreSavedAsAndroidJSON() {
        let store = store()
        store.savePreferences(["audio": "fr", "subtitles": "en", "understood": "fr, en", "always": false, "captions": false,
                               "audioDescription": false, "automaticForced": true, "preferOriginal": false])
        #expect(store.defaults.string(forKey: "video_track_preferences.languages")?.contains(#""audio":"fr""#) == true)
        // French audio is understood: only the forced signs track shows.
        let outcome = store.decide(itemID: "e1", seriesID: "s", revision: "r1", available: tracks(revision: "r1"))
        #expect(outcome.audio?.id == "audio:2" && outcome.text?.id == "text:5")
    }

    @Test func anItemChoiceStaysOnItsItemAndASeriesChoiceFollowsTheSeries() {
        let store = store()
        let first = tracks(revision: "r1")
        #expect(store.saveChoice(itemID: "e1", seriesID: "s", revision: "r1", kind: "audio", mode: "manual", track: first[1], forSeries: false))
        #expect(store.defaults.string(forKey: "video_track_preferences.item:e1:audio") != nil)
        #expect(store.decide(itemID: "e1", seriesID: "s", revision: "r1", available: first).audio?.id == "audio:2")
        #expect(store.decide(itemID: "e2", seriesID: "s", revision: "r2", available: tracks(revision: "r2")).audio?.id == "audio:1")

        // For the series: the item's own choice goes, and the next episode gets the same dub by meaning, codec changed or not.
        #expect(store.saveChoice(itemID: "e1", seriesID: "s", revision: "r1", kind: "audio", mode: "manual", track: first[1], forSeries: true))
        #expect(store.defaults.string(forKey: "video_track_preferences.item:e1:audio") == nil)
        #expect(store.defaults.string(forKey: "video_track_preferences.series:s:audio") != nil)
        let next = store.decide(itemID: "e2", seriesID: "s", revision: "r2", available: tracks(revision: "r2", audioCodec: "eac3"))
        #expect(next.audio?.id == "audio:2" && next.audioMode == "manual" && next.notice.isEmpty)
        #expect(store.decide(itemID: "x", seriesID: "other", revision: "r9", available: tracks(revision: "r9")).audioMode == "auto")
    }

    @Test func offAutoAndAMissingChoice() {
        let store = store()
        let first = tracks(revision: "r1")
        #expect(!store.saveChoice(itemID: "e1", seriesID: "s", revision: "r1", kind: "audio", mode: "off", track: nil, forSeries: false))
        #expect(store.saveChoice(itemID: "e1", seriesID: "s", revision: "r1", kind: "text", mode: "off", track: nil, forSeries: true))
        let off = store.decide(itemID: "e2", seriesID: "s", revision: "r2", available: tracks(revision: "r2"))
        #expect(off.text == nil && off.textMode == "off")
        #expect(store.saveChoice(itemID: "e1", seriesID: "s", revision: "r1", kind: "text", mode: "auto", track: nil, forSeries: true))
        #expect(store.decide(itemID: "e2", seriesID: "s", revision: "r2", available: tracks(revision: "r2")).text?.id == "text:3")

        // The saved track is not in the next episode: Auto applies there and the intent is kept.
        #expect(store.saveChoice(itemID: "e1", seriesID: "s", revision: "r1", kind: "audio", mode: "manual", track: first[1], forSeries: true))
        let without = store.decide(itemID: "e3", seriesID: "s", revision: "r3", available: tracks(revision: "r3").filter { $0.id != "audio:2" })
        #expect(without.audio?.id == "audio:1" && without.audioMode == "manual")
        #expect(without.notice == "Saved audio choice is missing, ambiguous or unsupported. Intent retained; Auto applies to this item.")
        #expect(store.defaults.string(forKey: "video_track_preferences.series:s:audio") != nil)
    }
}

/// The player's own rules: queue, resume, watched, source, pin, errors.
struct VideoRuleTests {
    private func episode(_ id: String, season: Int?, episode: Int?, title: String? = nil, type: MediaType = .anime, file: Bool = true) throws -> MediaItem {
        var anime: [String: Any] = ["series": "Show", "seriesId": "s", "durationSeconds": 1420.5]
        if let season { anime["season"] = season }
        if let episode { anime["episode"] = episode }
        let files: [[String: Any]] = file ? [["id": "f-\(id)", "role": "primary", "order": 0, "relativePath": "\(id).mkv", "name": "\(id).mkv",
                                              "mediaType": "video/x-matroska", "size": 1, "sha256": String(repeating: "a", count: 64),
                                              "contentUrl": "https://example.invalid/\(id)"]] : []
        var object: [String: Any] = ["id": id, "libraryId": "video", "type": type.rawValue, "title": title ?? id, "files": files]
        object["media"] = ["anime": anime]
        return try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func queueIsTheSeriesInOrderWithTheSelectedItemMarked() throws {
        let e1 = try episode("e1", season: 1, episode: 1), e2 = try episode("e2", season: 1, episode: 2)
        let s2 = try episode("s2e1", season: 2, episode: 1), special = try episode("sp", season: 0, episode: 0)
        let noFile = try episode("gone", season: 1, episode: 3, file: false)
        let (items, start) = VideoRules.queue(selected: e2, episodes: [s2, e2, noFile, special, e1, e2])
        #expect(items.map(\.id) == ["sp", "e1", "e2", "s2e1"])
        #expect(start == 2)
        #expect(items[1] == VideoQueueItem(id: "e1", url: "https://example.invalid/e1", title: "e1", series: "Show",
                                           sha256: String(repeating: "a", count: 64), duration: 1420.5))
        // The selected item joins a list that lacks it.
        #expect(VideoRules.queue(selected: e1, episodes: [e2]).items.map(\.id) == ["e1", "e2"])
        #expect(VideoRules.episodes(of: e1, in: [e1, e2, s2]).count == 3)
    }

    @Test func resumeTakesTheSyncedPlaceFirstAndHasNoThreshold() {
        let sha = "ABC"
        func row(_ position: Double, completed: Bool = false, sha: String = "abc") -> WatchStateRow {
            WatchStateRow(itemId: "e", fileSha256: sha, positionSeconds: position, durationSeconds: 100, completed: completed, revision: 1, updatedAt: "", dirty: false)
        }
        #expect(VideoRules.resume(synced: nil, saved: nil, sha256: sha) == 0)
        #expect(VideoRules.resume(synced: nil, saved: row(2), sha256: sha) == 2)
        #expect(VideoRules.resume(synced: nil, saved: row(98), sha256: sha) == 98)
        #expect(VideoRules.resume(synced: nil, saved: row(100, completed: true), sha256: sha) == 0)
        #expect(VideoRules.resume(synced: nil, saved: row(40, sha: "other"), sha256: sha) == 0)
        let synced = SyncLocator(page: 0, fraction: 0, position: 61.5, duration: 100, completed: false)
        #expect(VideoRules.resume(synced: synced, saved: row(5), sha256: sha) == 61.5)
        #expect(VideoRules.resume(synced: SyncLocator(page: 0, fraction: 0, position: 100, duration: 100, completed: true), saved: row(5), sha256: sha) == 0)
    }

    @Test func watchedOnlyAtTheEndOfTheFileAndNotSticky() throws {
        let now = Date(timeIntervalSince1970: 1_767_225_600)
        // 99 percent played is a position, not a completion: nothing but the end marks an episode watched.
        let near = try #require(WatchStateStore.makeLocal(existing: nil, itemID: "e", sha256: "abc", position: 99, duration: 100, completed: false, now: now))
        #expect(!near.completed && near.positionSeconds == 99)
        let done = try #require(WatchStateStore.makeLocal(existing: near, itemID: "e", sha256: "abc", position: 3, duration: 100, completed: true, now: now))
        #expect(done.completed && done.positionSeconds == 100)
        let back = try #require(WatchStateStore.makeLocal(existing: done, itemID: "e", sha256: "abc", position: 10, duration: 100, completed: false, now: now))
        #expect(!back.completed && back.positionSeconds == 10)
        #expect(WatchProgressBody(back).completed == false)
    }

    @Test func checkpointNeedsAReadyItemWithoutAnError() {
        #expect(VideoRules.canCheckpoint(itemID: "e", readyIDs: ["e"], failed: false, ready: true, duration: 100))
        #expect(!VideoRules.canCheckpoint(itemID: "e", readyIDs: [], failed: false, ready: true, duration: 100))
        #expect(!VideoRules.canCheckpoint(itemID: "e", readyIDs: ["e"], failed: true, ready: true, duration: 100))
        #expect(!VideoRules.canCheckpoint(itemID: "e", readyIDs: ["e"], failed: false, ready: false, duration: 100))
        #expect(!VideoRules.canCheckpoint(itemID: "e", readyIDs: ["e"], failed: false, ready: true, duration: 0))
        #expect(!VideoRules.canCheckpoint(itemID: nil, readyIDs: ["e"], failed: false, ready: true, duration: 100))
    }

    @Test func previousRestartsOrStepsBack() {
        #expect(VideoRules.previousIndex(index: 2, position: 1) == 1)
        #expect(VideoRules.previousIndex(index: 2, position: 12) == nil)
        #expect(VideoRules.previousIndex(index: 0, position: 1) == nil)
    }

    private let sha = String(repeating: "b", count: 64)

    private func descriptor(type: String, direct: Bool, apple: Bool = true, hls: Bool = true) -> VideoDescriptor {
        VideoDescriptor(fileSha256: sha, directUrl: URL(string: "https://example.invalid/files/x/content")!, directMediaType: type,
                        directPlaySupported: direct, hlsMasterUrl: hls ? URL(string: "https://example.invalid/hls/master.m3u8") : nil,
                        hlsAppleMasterUrl: apple ? URL(string: "https://example.invalid/hls/apple/master.m3u8") : nil, inventoryJSON: "{}", webVTT: [:])
    }

    private func source(_ descriptor: VideoDescriptor?, type: String = "video/x-matroska", video: [String] = ["h264"], audio: [String] = ["aac"]) -> Result<VideoSource, VideoSourceUnavailable> {
        VideoRules.source(descriptor: descriptor, catalogURL: URL(string: "https://example.invalid/catalog"), catalogMediaType: type,
                          sha256: sha.uppercased(), videoCodecs: video, audioCodecs: audio)
    }

    @Test func directForFilesAVPlayerOpensElseTheServersHLS() throws {
        let pin = "\"sha256-\(sha)\""
        // MP4 with H.264 and AAC plays from the original file, pinned to its revision.
        let mp4 = try source(descriptor(type: "video/mp4", direct: true)).get()
        #expect(mp4.path == .direct && mp4.url.path == "/files/x/content" && mp4.headers == ["If-Match": pin])
        // HEVC and AC-3 in MP4 play directly too, whatever the server says about browsers.
        #expect(try source(descriptor(type: "video/mp4", direct: false), video: ["hevc"], audio: ["eac3", "ac3"]).get().path == .direct)
        // Matroska cannot be opened by AVPlayer at all: the copy stream, then the transcode.
        let mkv = try source(descriptor(type: "video/x-matroska", direct: false)).get()
        #expect(mkv.path == .hlsCopy && mkv.headers.isEmpty && mkv.url.path.hasSuffix("/apple/master.m3u8"))
        #expect(try source(descriptor(type: "video/x-matroska", direct: false, apple: false)).get().path == .hlsTranscode)
        #expect(try source(descriptor(type: "video/webm", direct: true, apple: false)).get().path == .hlsTranscode)
        // Audio AVPlayer cannot decode, or video it cannot: the stream.
        #expect(try source(descriptor(type: "video/mp4", direct: false), audio: ["aac", "dts"]).get().path == .hlsCopy)
        #expect(try source(descriptor(type: "video/mp4", direct: false, apple: false), video: ["av1"]).get().path == .hlsTranscode)
        // No probe data: the server's answer stands.
        #expect(try source(descriptor(type: "video/mp4", direct: true), video: [], audio: []).get().path == .direct)
        #expect(try source(descriptor(type: "video/mp4", direct: false), video: [], audio: []).get().path == .hlsCopy)
        // No stream on the server: an MP4 is still tried, a Matroska file cannot play.
        #expect(try source(descriptor(type: "video/mp4", direct: false, apple: false, hls: false), video: ["vp9"]).get().path == .direct)
        #expect(source(descriptor(type: "video/x-matroska", direct: false, apple: false, hls: false)) == .failure(VideoSourceUnavailable(message: VideoRules.unsupportedFormat)))
    }

    @Test func withoutADescriptorOnlyAnMP4PlaysFromTheCatalog() throws {
        let fallback = try source(nil, type: "video/mp4").get()
        #expect(fallback.path == .direct && fallback.url.path == "/catalog" && fallback.headers["If-Match"] != nil)
        #expect(fallback.notice == "Playback descriptor unavailable. Using catalog source and cached inventory.")
        if case .failure(let error) = source(nil, type: "video/x-matroska") { #expect(error.message.hasPrefix("Playback descriptor unavailable.")) } else { Issue.record("Matroska needs the stream") }
    }

    @Test func revisionPinFailsClosed() throws {
        let hash = String(repeating: "a", count: 64)
        for scheme in ["http", "https"] { #expect(try VideoRules.revisionHeader(scheme: scheme, key: "video-sha256:\(hash)") == "\"sha256-\(hash)\"") }
        #expect(throws: VideoRules.RevisionError.self) { try VideoRules.revisionHeader(scheme: "https", key: "video-sha256:unknown") }
        #expect(throws: VideoRules.RevisionError.self) { try VideoRules.revisionHeader(scheme: "https", key: "unscoped") }
        #expect(try VideoRules.revisionHeader(scheme: "content", key: "video-sha256:unknown") == nil)
        #expect(try VideoRules.revisionHeader(scheme: "file", key: nil) == nil)
        #expect(try VideoRules.revisionHeader(scheme: "https", key: nil) == nil)
    }

    @Test func errorsMapToAndroidTexts() {
        #expect(VideoRules.errorKind(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, httpStatus: nil) == .network)
        #expect(VideoRules.errorKind(domain: "AVFoundationErrorDomain", code: -11828, httpStatus: nil) == .container)
        #expect(VideoRules.errorKind(domain: "AVFoundationErrorDomain", code: -11821, httpStatus: nil) == .decoder)
        #expect(VideoRules.errorKind(domain: "CoreMediaErrorDomain", code: -12938, httpStatus: 412) == .badStatus)
        // A missing remote file is a refused request, as in Media3, not a missing local file.
        #expect(VideoRules.errorKind(domain: "", code: 0, httpStatus: 404) == .badStatus)
        #expect(VideoRules.errorKind(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist, httpStatus: 410) == .badStatus)
        #expect(VideoRules.failureLine(kind: .badStatus, httpStatus: 404)
            == "ERROR_CODE_IO_BAD_HTTP_STATUS: Remote source is missing. Refresh the library; no transcode will run.")
        #expect(VideoRules.httpStatus(inComment: "HTTP 412: Precondition Failed") == 412)
        #expect(VideoRules.httpStatus(inComment: "no status") == nil)
        #expect(VideoRules.failureLine(kind: .badStatus, httpStatus: 412)
            == "ERROR_CODE_IO_BAD_HTTP_STATUS: Source revision changed. The saved checkpoint was retained. Refresh the library before selecting another edition.")
        #expect(VideoRules.failureLine(kind: .badStatus, httpStatus: 401).hasSuffix("Authentication failed. Reconnect in app settings, then Retry."))
        #expect(VideoRules.failureLine(kind: .notFound, httpStatus: 404).hasSuffix("Remote source is missing. Refresh the library; no transcode will run."))
        #expect(VideoRules.failureLine(kind: .network, httpStatus: nil).hasPrefix("ERROR_CODE_IO_NETWORK_CONNECTION_FAILED: Network unavailable after bounded retries."))
        #expect(VideoRules.errorMessage(.other).hasPrefix("Playback stopped. Retry or inspect Tracks."))
    }

    @Test func savedQueueKeepsAndroidsShape() throws {
        let items = [VideoQueueItem(id: "a", url: "u1", title: "One", series: "Show", sha256: "h1", duration: 1420.5),
                     VideoQueueItem(id: "b", url: "u2", title: "Two", series: "Show", sha256: "h2", duration: 0)]
        let json = VideoRules.queueJSON(items, start: 1, resumeMs: 615_000, playWhenReady: true)
        let object = TrackJSON.object(json)
        #expect(Set(object.keys) == ["ids", "urls", "titles", "series", "hashes", "durations", "start", "resume", "playWhenReady"])
        #expect(VideoRules.savedQueue(json) == VideoRules.SavedQueue(items: items, start: 1, resumeMs: 615_000, playWhenReady: true))
        #expect(VideoRules.savedQueue("{}") == nil)
        #expect(VideoRules.savedQueue(#"{"ids":["a"],"urls":["u"],"titles":["t"],"series":["s"],"hashes":["h"],"start":9}"#)?.start == 0)
    }

    @Test func aSavedQueueComesBackOnlyForItsOwnEpisodeWhileTheCatalogHoldsIt() {
        let items = [VideoQueueItem(id: "a", url: "u1", title: "One", series: "Show", sha256: "h1", duration: 10),
                     VideoQueueItem(id: "b", url: "u2", title: "Two", series: "Show", sha256: "h2", duration: 10)]
        let saved = VideoRules.SavedQueue(items: items, start: 1, resumeMs: 4_000, playWhenReady: false)
        #expect(VideoRules.restorable(saved, openItemID: "b", exists: { _ in true }) == saved)
        // The screen opened for another episode: this is a new start, not a restore.
        #expect(VideoRules.restorable(saved, openItemID: "a", exists: { _ in true }) == nil)
        // The episode left the catalog.
        #expect(VideoRules.restorable(saved, openItemID: "b", exists: { $0 != "b" }) == nil)
        #expect(VideoRules.restorable(nil, openItemID: "b", exists: { _ in true }) == nil)
    }

    @Test func renditionsMatchByTheirNumber() {
        #expect(VideoRules.renditionOrdinal("Main mix (1)") == 1)
        #expect(VideoRules.renditionOrdinal("Signs/Songs, plain text (3)") == 3)
        #expect(VideoRules.renditionOrdinal("English") == nil)
        let inventory = [VideoTrack(id: "text:3", kind: "text", codec: "subrip"), VideoTrack(id: "text:4", kind: "text", codec: "hdmv_pgs_subtitle"),
                         VideoTrack(id: "text:5", kind: "text", codec: "ass"), VideoTrack(id: "sidecar:x", kind: "text", codec: "srt", external: true),
                         VideoTrack(id: "audio:1", kind: "audio", codec: "aac")]
        #expect(VideoRules.hlsTextTracks(inventory).map(\.id) == ["text:3", "text:5"])
        #expect(VideoRules.hlsAudioTracks(inventory).map(\.id) == ["audio:1"])
    }

    @Test func descriptorKeepsTheInventoryAndTheWebVTTCopies() throws {
        let body = Data(#"""
        {"apiVersion":"cloudshelf/v1","data":{"itemId":"i","fileId":"f","fileSha256":"abc","directUrl":"http://127.0.0.1:1/content","directMediaType":"video/x-matroska",
         "directPlaySupported":false,"hlsAvailable":true,"hlsMasterUrl":"http://127.0.0.1:1/hls/master.m3u8","hlsAppleMasterUrl":"http://127.0.0.1:1/hls/apple/master.m3u8",
         "audioStreams":[{"index":1,"codec":"aac","rawLanguage":"jpn","languageKnown":true}],
         "textTracks":[{"fileId":"side","name":"a.srt","url":"http://127.0.0.1:1/side.vtt?sha=1"},{"fileId":"stream-3","name":"A","url":"http://127.0.0.1:1/stream-3.vtt?sha=abc"}]}}
        """#.utf8)
        let descriptor = try #require(VideoDescriptor.parse(body))
        #expect(descriptor.fileSha256 == "abc" && !descriptor.directPlaySupported && descriptor.hlsAppleMasterUrl != nil)
        #expect(descriptor.webVTT.keys.sorted() == ["side", "stream-3"])
        // The sidecar an older server lists without a stream entry is a track. The converted copy of an embedded one is not.
        #expect(TrackJSON.inventory(TrackJSON.object(descriptor.inventoryJSON)).map(\.id) == ["audio:1", "sidecar:side"])
        #expect(VideoDescriptor.parse(Data("{}".utf8)) == nil)
    }

    /// The inventory exists before the first descriptor arrives: it is built from the catalog.
    @Test func inventoryIsBuiltFromTheCatalogWhenNoneIsStored() throws {
        let sha = String(repeating: "b", count: 64)
        let json = #"""
        {"id":"ep","libraryId":"video","type":"anime","title":"One","files":[
          {"id":"f-ep","role":"primary","order":0,"relativePath":"ep.mkv","name":"ep.mkv","mediaType":"video/x-matroska","size":1,"sha256":"\#(sha)","contentUrl":"https://example.invalid/ep"},
          {"id":"f-sub","role":"subtitle","order":1,"relativePath":"ep.srt","name":"ep.srt","mediaType":"application/x-subrip","size":1,"sha256":"cc","contentUrl":"https://example.invalid/sub"}],
         "media":{"anime":{"kind":"episode","series":"Show","seriesId":"s","season":1,"episode":1,"videoStreams":[{"index":0,"codec":"hevc"}],
          "audioStreams":[{"index":1,"codec":"aac","language":"jpn","rawLanguage":"jpn","languageKnown":true,"title":"Main","channels":2,"channelLayout":"stereo","default":true,"dispositions":{"default":1}},
                          {"index":2,"codec":"ac3","languageKnown":false,"dispositions":{"comment":1}}],
          "subtitleStreams":[{"index":3,"codec":"ass","language":"eng","rawLanguage":"eng","languageKnown":true,"forced":true},
                             {"index":0,"codec":"subrip","external":true,"fileId":"f-sub","fileSha256":"cc","languageKnown":false,"languageHint":"en","hintBasis":"file name"}]}}}
        """#
        let item = try JSONDecoder().decode(MediaItem.self, from: Data(json.utf8))
        let built = try #require(VideoInventoryStore.catalogInventory(item))
        let object = TrackJSON.object(built)
        #expect(TrackJSON.text(object, "fileId") == "f-ep" && TrackJSON.text(object, "fileSha256") == sha && TrackJSON.text(object, "seriesId") == "s")
        #expect((object["sourceTextTracks"] as? [TrackJSON.Object])?.map { TrackJSON.text($0, "fileId") } == ["f-sub"])
        let tracks = TrackJSON.inventory(object)
        #expect(tracks.map(\.id) == ["audio:1", "audio:2", "text:3", "sidecar:f-sub"])
        #expect(tracks[0].isDefault && tracks[0].languageKnown && tracks[0].rawLanguage == "jpn" && tracks[0].layout == "stereo" && tracks[0].revision == sha)
        #expect(tracks[1].dispositions == ["comment": 1] && !tracks[1].languageKnown)
        #expect(tracks[2].forced && tracks[2].codec == "ass")
        #expect(tracks[3].external && tracks[3].revision == "cc" && tracks[3].languageHint == "en" && tracks[3].url == "https://example.invalid/sub")

        // Nothing stored: the catalog's is used and kept. A stored one wins. Another file revision gets none.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("inventory-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = VideoInventoryStore(directory: folder)
        #expect(store.load(id: "ep", sha: sha) == nil)
        #expect(store.load(id: "ep", sha: sha, catalog: item) == built)
        #expect(store.load(id: "ep", sha: sha) == built)
        store.save(id: "ep", json: #"{"fileSha256":"\#(sha)","seriesId":"from-descriptor"}"#)
        #expect(TrackJSON.text(TrackJSON.object(store.load(id: "ep", sha: sha, catalog: item) ?? ""), "seriesId") == "from-descriptor")
        #expect(store.load(id: "ep", sha: String(repeating: "d", count: 64), catalog: item) == nil)
        // An item with no video metadata has no inventory.
        let plain = try JSONDecoder().decode(MediaItem.self, from: Data(#"{"id":"x","libraryId":"l","type":"book","title":"X","files":[]}"#.utf8))
        #expect(VideoInventoryStore.catalogInventory(plain) == nil)
    }

    @Test func webVTTCuesAndClock() {
        let cues = WebVTT.cues("WEBVTT\n\nNOTE made for a test\n\n1\n00:00:00.000 --> 00:00:12.000 line:90%\n<i>Bonjour</i> caf&eacute; &amp; th&eacute;\nsecond line\n\n00:13.500 --> 00:15.000\nFin\n")
        #expect(cues.count == 2)
        #expect(cues[0] == VideoCue(start: 0, end: 12, text: "Bonjour caf&eacute; & th&eacute;\nsecond line"))
        #expect(cues[1].start == 13.5 && cues[1].end == 15)
        #expect(WebVTT.text(at: 5, in: cues).hasPrefix("Bonjour"))
        #expect(WebVTT.text(at: 12.5, in: cues).isEmpty)
        #expect(WebVTT.text(at: 14, in: cues) == "Fin")
        #expect(VideoRules.clock(75) == "01:15" && VideoRules.clock(3725) == "1:02:05" && VideoRules.clock(.nan) == "00:00")
    }
}
