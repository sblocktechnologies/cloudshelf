import Foundation

// The player's rules with no player in them: the queue, where to resume, which source AVPlayer is
// given, the revision pin, error texts, the saved queue, WebVTT cues and the HLS rendition names.
// They follow `VideoPlayerActivity.kt` and `VideoPlayerService.kt`, except the source choice, which
// Android does not need: its player opens every container itself.

/// One entry of the player's queue, as Android's intent extras carry it.
nonisolated struct VideoQueueItem: Hashable, Sendable {
    var id: String
    var url: String
    var title: String
    var series: String
    var sha256: String
    /// Seconds. 0 when unknown.
    var duration: Double
}

/// How the picture reaches the player.
nonisolated enum VideoPath: String, Sendable {
    /// The original file over authenticated HTTP Range.
    case direct = "Remote direct"
    /// The server's HLS stream with the file's own video and audio, copied.
    case hlsCopy = "HLS copy"
    /// The server's HLS stream, converted to H.264 and AAC.
    case hlsTranscode = "HLS transcode"
}

nonisolated struct VideoSource: Equatable, Sendable {
    var path: VideoPath
    var url: URL
    /// Headers beyond sign-in. Only direct playback has one: the revision pin.
    var headers: [String: String] = [:]
    var notice = ""
}

nonisolated struct VideoSourceUnavailable: Error, Equatable, Sendable {
    var message: String
}

/// `GET /api/v1/items/{id}/playback`, with the whole `data` object kept as the track inventory.
nonisolated struct VideoDescriptor: Equatable, Sendable {
    var fileSha256: String
    var directUrl: URL
    var directMediaType: String
    var directPlaySupported: Bool
    var hlsMasterUrl: URL?
    var hlsAppleMasterUrl: URL?
    var inventoryJSON: String
    /// The server's WebVTT copies by file ID: a sidecar's ID, or `stream-<index>` for an embedded track.
    var webVTT: [String: URL]

    static func parse(_ body: Data) -> VideoDescriptor? {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? TrackJSON.Object, let data = root["data"] as? TrackJSON.Object,
              let sha = data["fileSha256"] as? String, let direct = (data["directUrl"] as? String).flatMap(URL.init(string:)) else { return nil }
        func url(_ key: String) -> URL? { (data[key] as? String).flatMap(URL.init(string:)) }
        var copies: [String: URL] = [:]
        for track in data["textTracks"] as? [TrackJSON.Object] ?? [] {
            if let id = track["fileId"] as? String, let link = (track["url"] as? String).flatMap(URL.init(string:)) { copies[id] = link }
        }
        return VideoDescriptor(fileSha256: sha, directUrl: direct, directMediaType: data["directMediaType"] as? String ?? "video/*",
                               directPlaySupported: TrackJSON.bool(data, "directPlaySupported"), hlsMasterUrl: url("hlsMasterUrl"),
                               hlsAppleMasterUrl: url("hlsAppleMasterUrl"), inventoryJSON: TrackJSON.string(data), webVTT: copies)
    }
}

nonisolated enum VideoRules {
    static let seekStep: Double = 10
    static let checkpointInterval: Duration = .seconds(15)
    /// The controls leave by themselves after this long while a video plays, as Media3's do.
    static let controlsTimeout: Duration = .seconds(5)
    /// Previous restarts the episode after this much of it, and goes to the one before earlier.
    static let previousRestartsAfter: Double = 3

    // MARK: Queue

    /// The player's queue: the episodes and the selected item, each once, only video items with a
    /// primary file, by season, episode and sort title. `start` is the selected item's place.
    static func queue(selected: MediaItem, episodes: [MediaItem]) -> (items: [VideoQueueItem], start: Int) {
        var seen: Set<String> = []
        let playable = (episodes + [selected]).filter { seen.insert($0.id).inserted && $0.type == .anime && $0.media?.anime != nil && $0.primaryFile != nil }
            .sorted { a, b in
                let x = a.media?.anime, y = b.media?.anime
                return (x?.season ?? 0, x?.episode ?? 0, a.sortTitle ?? a.title) < (y?.season ?? 0, y?.episode ?? 0, b.sortTitle ?? b.title)
            }
        let items = playable.map { item in
            VideoQueueItem(id: item.id, url: item.primaryFile?.contentUrl.absoluteString ?? "", title: item.title,
                           series: item.media?.anime?.series ?? item.series ?? item.title, sha256: item.primaryFile?.sha256 ?? "",
                           duration: item.media?.anime?.durationSeconds ?? 0)
        }
        return (items, max(playable.firstIndex { $0.id == selected.id } ?? 0, 0))
    }

    /// Every episode of an item's series in its library.
    static func episodes(of item: MediaItem, in catalog: [MediaItem]) -> [MediaItem] {
        guard let series = item.media?.anime?.seriesId else { return [item] }
        return catalog.filter { $0.libraryId == item.libraryId && $0.media?.anime?.seriesId == series }
    }

    // MARK: Resume and watched

    /// Where the start item resumes, in seconds. The synced place wins: 0 when it is completed, else
    /// its position. With none, the saved watch state when it is not completed and is for this file.
    /// There is no minimum, no rewind and no near-end reset.
    static func resume(synced: SyncLocator?, saved: WatchStateRow?, sha256: String) -> Double {
        if let synced { return synced.completed ? 0 : max(synced.position, 0) }
        guard let saved, !saved.completed, saved.fileSha256.caseInsensitiveCompare(sha256) == .orderedSame else { return 0 }
        return max(saved.positionSeconds, 0)
    }

    /// A checkpoint is written only for an item that became ready since it was prepared, with no
    /// error and a known length. So a failed load never replaces a good position.
    static func canCheckpoint(itemID: String?, readyIDs: Set<String>, failed: Bool, ready: Bool, duration: Double) -> Bool {
        guard let itemID else { return false }
        return readyIDs.contains(itemID) && !failed && ready && duration.isFinite && duration > 0
    }

    /// The index Previous lands on, or nil to restart the current episode.
    static func previousIndex(index: Int, position: Double) -> Int? {
        position > previousRestartsAfter || index == 0 ? nil : index - 1
    }

    // MARK: Source

    /// Containers AVPlayer opens by itself. It cannot open Matroska or WebM at all.
    static func opensContainer(mediaType: String, url: URL) -> Bool {
        let type = mediaType.lowercased()
        if ["video/mp4", "video/x-m4v", "video/quicktime"].contains(type) { return true }
        if type.hasPrefix("video/x-matroska") || type == "video/webm" { return false }
        return ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased())
    }

    /// Whether AVPlayer decodes these streams from the original file. With no probe data the
    /// server's own answer stands.
    static func decodes(videoCodecs: [String], audioCodecs: [String], serverSaysDirect: Bool) -> Bool {
        guard !videoCodecs.isEmpty else { return serverSaysDirect }
        let video: Set<String> = ["h264", "hevc"], audio: Set<String> = ["aac", "ac3", "eac3", "mp3", "alac"]
        return video.contains(videoCodecs[0].lowercased()) && audioCodecs.allSatisfy { audio.contains($0.lowercased()) }
    }

    /// The source for one item. Direct when AVPlayer can open the container and decode the streams,
    /// else the server's HLS copy stream, else its HLS transcode. Without a descriptor only a file
    /// AVPlayer opens by itself can play, from the catalog address.
    static func source(descriptor: VideoDescriptor?, catalogURL: URL?, catalogMediaType: String, sha256: String,
                       videoCodecs: [String], audioCodecs: [String]) -> Result<VideoSource, VideoSourceUnavailable> {
        let pin = (try? revisionHeader(scheme: "https", key: "video-sha256:\(sha256.lowercased())")).flatMap { $0 }
        guard let pin else { return .failure(VideoSourceUnavailable(message: "The selected video revision is invalid.")) }
        guard let descriptor else {
            guard let catalogURL, opensContainer(mediaType: catalogMediaType, url: catalogURL) else {
                return .failure(VideoSourceUnavailable(message: "Playback descriptor unavailable. This container plays only through the server's HLS stream. Check the connection, then Retry."))
            }
            return .success(VideoSource(path: .direct, url: catalogURL, headers: ["If-Match": pin],
                                        notice: "Playback descriptor unavailable. Using catalog source and cached inventory."))
        }
        let opens = opensContainer(mediaType: descriptor.directMediaType, url: descriptor.directUrl)
        if opens, decodes(videoCodecs: videoCodecs, audioCodecs: audioCodecs, serverSaysDirect: descriptor.directPlaySupported) {
            return .success(VideoSource(path: .direct, url: descriptor.directUrl, headers: ["If-Match": pin]))
        }
        if let copy = descriptor.hlsAppleMasterUrl { return .success(VideoSource(path: .hlsCopy, url: copy)) }
        if let transcode = descriptor.hlsMasterUrl { return .success(VideoSource(path: .hlsTranscode, url: transcode)) }
        if opens { return .success(VideoSource(path: .direct, url: descriptor.directUrl, headers: ["If-Match": pin])) }
        return .failure(VideoSourceUnavailable(message: unsupportedFormat))
    }

    static let unsupportedFormat = "Video format exceeds this device's reported capabilities. Video is unavailable in this path. Use a compatible external player. No video conversion was started."

    nonisolated struct RevisionError: Error, Equatable { var message: String }

    /// `If-Match` for every request of a remote file: `"sha256-<64 hex>"`, quotes included. A key that
    /// is not a pinned revision fails closed. Local files and requests with no key get no header.
    static func revisionHeader(scheme: String?, key: String?) throws -> String? {
        guard let scheme, ["http", "https"].contains(scheme), let key else { return nil }
        guard key.hasPrefix("video-sha256:") else { throw RevisionError(message: "A selected video revision is required.") }
        let hash = String(key.dropFirst("video-sha256:".count))
        guard hash.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw RevisionError(message: "The selected video revision is invalid.")
        }
        return "\"sha256-\(hash)\""
    }

    // MARK: Errors

    enum ErrorKind: String, Sendable {
        case network = "ERROR_CODE_IO_NETWORK_CONNECTION_FAILED"
        case badStatus = "ERROR_CODE_IO_BAD_HTTP_STATUS"
        case notFound = "ERROR_CODE_IO_FILE_NOT_FOUND"
        case noPermission = "ERROR_CODE_IO_NO_PERMISSION"
        case container = "ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED"
        case decoder = "ERROR_CODE_DECODING_FAILED"
        case audioOutput = "ERROR_CODE_AUDIO_TRACK_INIT_FAILED"
        case other = "ERROR_CODE_UNSPECIFIED"
    }

    /// The text over the picture for a playback error.
    static func errorMessage(_ kind: ErrorKind) -> String {
        switch kind {
        case .network: "Network unavailable after bounded retries. Check the connection, then Retry. Position and pause state are retained."
        case .badStatus: "Server rejected the request. Check sign-in and source availability, then Retry."
        case .notFound: "Source file not found. Restore the local file or refresh the library. No automatic remote substitution was made."
        case .noPermission: "Source permission denied. Grant access again, then Retry."
        case .container: "Container or embedded subtitle parsing failed. Retry or use a compatible external player. Off may not bypass an extractor-time subtitle error."
        case .decoder: "Decoder failed. Open Tracks to check audio support or choose another track. Video support depends on this device. Try a compatible external player."
        case .audioOutput: "Audio output failed. Check the audio route or choose another supported audio track, then Retry."
        case .other: "Playback stopped. Retry or inspect Tracks. A subtitle fetch or renderer failure can also stop playback; no tracks were silently removed."
        }
    }

    /// The failure line of the status panel. An HTTP status in the error overrides the text.
    static func failureLine(kind: ErrorKind, httpStatus: Int?) -> String {
        let explanation = switch httpStatus {
        case 401, 403: "Authentication failed. Reconnect in app settings, then Retry."
        case 412: "Source revision changed. The saved checkpoint was retained. Refresh the library before selecting another edition."
        case 404, 410: "Remote source is missing. Refresh the library; no transcode will run."
        default: errorMessage(kind)
        }
        return "\(kind.rawValue): \(explanation)"
    }

    /// Sorts a player error into Android's kinds, from the error's domain and code.
    static func errorKind(domain: String, code: Int, httpStatus: Int?) -> ErrorKind {
        // Every refused request is a bad status, a missing file too, as in Media3.
        if let httpStatus, httpStatus >= 400 { return .badStatus }
        if domain == NSURLErrorDomain {
            switch code {
            case NSURLErrorFileDoesNotExist, NSURLErrorResourceUnavailable: return .notFound
            case NSURLErrorUserAuthenticationRequired, NSURLErrorNoPermissionsToReadFile: return .noPermission
            case NSURLErrorBadServerResponse: return .badStatus
            default: return .network
            }
        }
        if domain == "AVFoundationErrorDomain" {
            switch code {
            case -11828, -11829, -11853: return .container       // format not recognized, damaged, failed to parse
            case -11821, -11833, -11834, -11839: return .decoder   // decode failed, decoder missing or busy
            case -11850: return .badStatus                          // server incorrectly configured
            case -11863, -11867: return .notFound                   // content unavailable
            default: return .other
            }
        }
        return .other
    }

    /// The HTTP status in an error log comment such as "HTTP 412: Precondition Failed".
    static func httpStatus(inComment comment: String?) -> Int? {
        guard let comment, let range = comment.range(of: "HTTP [0-9]{3}", options: .regularExpression) else { return nil }
        return Int(comment[range].dropFirst(5))
    }

    // MARK: Saved queue

    /// The queue as Android keeps it in `cloudshelf_video_playback` / `queue`. `resume` is milliseconds.
    static func queueJSON(_ items: [VideoQueueItem], start: Int, resumeMs: Int64, playWhenReady: Bool) -> String {
        TrackJSON.string(["ids": items.map(\.id), "urls": items.map(\.url), "titles": items.map(\.title), "series": items.map(\.series),
                          "hashes": items.map(\.sha256), "durations": items.map(\.duration), "start": start, "resume": resumeMs,
                          "playWhenReady": playWhenReady])
    }

    nonisolated struct SavedQueue: Equatable, Sendable {
        var items: [VideoQueueItem]
        var start: Int
        var resumeMs: Int64
        var playWhenReady: Bool
    }

    static func savedQueue(_ json: String) -> SavedQueue? {
        let value = TrackJSON.object(json)
        func strings(_ key: String) -> [String] { (value[key] as? [Any] ?? []).map { $0 as? String ?? "" } }
        let ids = strings("ids"), urls = strings("urls"), titles = strings("titles"), series = strings("series"), hashes = strings("hashes")
        let durations = (value["durations"] as? [Any] ?? []).map { ($0 as? NSNumber)?.doubleValue ?? 0 }
        let count = [ids.count, urls.count, titles.count, series.count, hashes.count].min() ?? 0
        guard count > 0 else { return nil }
        let items = (0..<count).map {
            VideoQueueItem(id: ids[$0], url: urls[$0], title: titles[$0], series: series[$0], sha256: hashes[$0],
                           duration: $0 < durations.count ? durations[$0] : 0)
        }
        return SavedQueue(items: items, start: min(max(TrackJSON.int(value, "start"), 0), count - 1),
                          resumeMs: (value["resume"] as? NSNumber)?.int64Value ?? 0, playWhenReady: TrackJSON.bool(value, "playWhenReady"))
    }

    /// The saved queue a reopened player takes up again: the one whose current episode is the item
    /// the screen opened for, and only while the catalog still holds that episode.
    static func restorable(_ saved: SavedQueue?, openItemID: String, exists: (String) -> Bool) -> SavedQueue? {
        guard let saved, saved.items.indices.contains(saved.start) else { return nil }
        let current = saved.items[saved.start]
        return current.id == openItemID && exists(current.id) ? saved : nil
    }

    // MARK: HLS renditions

    /// The server names a rendition "<title> (n)": the nth audio stream, or the nth embedded text
    /// stream the stream carries. Returns n from 1, or nil for a name without it.
    static func renditionOrdinal(_ name: String) -> Int? {
        guard let range = name.range(of: "\\(([0-9]+)\\)$", options: .regularExpression) else { return nil }
        return Int(name[range].dropFirst().dropLast())
    }

    /// The embedded text tracks the Apple stream carries, in order: SRT, WebVTT, and ASS or SSA as
    /// plain dialogue. Sixteen at most. Bitmap tracks are left out.
    static func hlsTextTracks(_ inventory: [VideoTrack]) -> [VideoTrack] {
        Array(inventory.filter { $0.kind == "text" && !$0.external && (plainTextCodec($0.codec) || isASS($0.codec)) }.prefix(16))
    }

    static func hlsAudioTracks(_ inventory: [VideoTrack]) -> [VideoTrack] {
        Array(inventory.filter { $0.kind == "audio" }.prefix(16))
    }

    static func plainTextCodec(_ codec: String) -> Bool { ["subrip", "srt", "webvtt"].contains(codec.lowercased()) }
    static func isASS(_ codec: String) -> Bool { ["ass", "ssa"].contains(codec.lowercased()) }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

/// One caption of a WebVTT file.
nonisolated struct VideoCue: Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
}

nonisolated enum WebVTT {
    /// The cues of a WebVTT file, in file order. Tags are dropped and entities read. Notes, styles
    /// and regions are skipped.
    static func cues(_ text: String) -> [VideoCue] {
        var cues: [VideoCue] = []
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.components(separatedBy: "\n").filter { !$0.isEmpty }
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timing].components(separatedBy: "-->")
            guard parts.count == 2, let start = time(parts[0]),
                  let end = time(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") else { continue }
            let body = lines[(timing + 1)...].map(plain).joined(separator: "\n")
            if !body.isEmpty, end > start { cues.append(VideoCue(start: start, end: end, text: body)) }
        }
        return cues
    }

    /// `hh:mm:ss.mmm` or `mm:ss.mmm` in seconds.
    static func time(_ value: String) -> Double? {
        let fields = value.trimmingCharacters(in: .whitespaces).components(separatedBy: ":")
        guard (2...3).contains(fields.count) else { return nil }
        var seconds = 0.0
        for field in fields {
            guard let number = Double(field.replacingOccurrences(of: ",", with: ".")) else { return nil }
            seconds = seconds * 60 + number
        }
        return seconds
    }

    static func plain(_ line: String) -> String {
        line.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// The text on screen at a time: every cue that covers it, in file order.
    static func text(at time: Double, in cues: [VideoCue]) -> String {
        cues.filter { $0.start <= time && time < $0.end }.map(\.text).joined(separator: "\n")
    }
}
