import Foundation

/// What a Play tap should do, given what is already queued (`PlayAction` in Android's `MusicQueue.kt`).
nonisolated enum PlayAction: Equatable, Sendable {
    /// The tapped track is the current one: pause it, or resume it.
    case toggle
    /// The tapped track is already in the queue: jump to it.
    case seekTo(Int)
    /// Replace the queue with the requested tracks and start at this index.
    case replace(Int)
}

/// The music player's rules, ported from Android's `MusicQueue.kt`, `MusicPlayerConnection.kt`,
/// `MusicPlayerService.kt` and `AudioSourceRevision.kt`. Pure functions, so the tests pin them.
nonisolated enum MusicRules {
    /// A queue paused this long is closed: the mini player goes and a new start does not restore it.
    static let idleQueueTimeoutMs: Int64 = 2 * 60 * 60 * 1000
    /// Previous restarts the track once it has played this long.
    static let previousRestartSeconds = 3.0
    /// One automatic retry follows a network error after this long.
    static let retryDelay: Duration = .milliseconds(1500)
    static let sleepFadeSeconds = 10.0
    static let checkpointSeconds = 15.0

    /// Tapping the playing track pauses it, tapping another track of the queued collection jumps to it,
    /// and anything else replaces the queue. A collection play with no start track resumes the
    /// collection when it is the one already queued.
    static func decidePlayAction(queuedIDs: [String], currentID: String?, requestedIDs: [String], startID: String?) -> PlayAction {
        if requestedIDs.isEmpty { return .replace(0) }
        let sameCollection = !queuedIDs.isEmpty && Set(queuedIDs) == Set(requestedIDs)
        guard let startID else { return sameCollection && currentID != nil ? .toggle : .replace(0) }
        if sameCollection {
            if startID == currentID { return .toggle }
            if let index = queuedIDs.firstIndex(of: startID) { return .seekTo(index) }
        }
        return .replace(max(requestedIDs.firstIndex(of: startID) ?? 0, 0))
    }

    /// "m:ss", or "h:mm:ss" from an hour on.
    static func formatPlaybackTime(ms: Int64) -> String {
        let total = max(ms / 1000, 0)
        let (hours, minutes, seconds) = (total / 3600, total % 3600 / 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    }

    static func formatPlaybackTime(seconds: Double) -> String {
        formatPlaybackTime(ms: seconds.isFinite ? Int64(seconds * 1000) : 0)
    }

    /// `If-Match` for a stream of a known edition: `"sha256-<lowercase hash>"`, quotes included.
    /// Local sources and unknown hashes get none.
    static func audioSourceRevisionHeader(scheme: String?, hash: String?) -> String? {
        guard let scheme = scheme?.lowercased(), scheme == "http" || scheme == "https", let hash = hash?.lowercased(),
              hash.count == 64, hash.allSatisfy({ $0.isASCII && ($0.isNumber || ("a"..."f").contains($0)) }) else { return nil }
        return "\"sha256-\(hash)\""
    }

    /// The place and the `completed` flag of an `audio` checkpoint. A track that played to its end is
    /// saved at its length. Once the queue has ended every checkpoint says completed, so a later one
    /// cannot overwrite the flag (`completed = playbackState == STATE_ENDED` on Android).
    static func checkpoint(position: Double, duration: Double, completed: Bool, ended: Bool) -> (position: Double, completed: Bool) {
        (completed ? duration : min(max(position, 0), duration), completed || ended)
    }

    /// Sleep timer volume: full until ten seconds remain, then a straight line to silence.
    static func sleepFade(remaining: Double) -> Double {
        remaining >= sleepFadeSeconds ? 1 : max(remaining, 0) / sleepFadeSeconds
    }

    /// "End of track": what is left of the track, at least one second, not adjusted for speed.
    static func endOfTrackSleep(duration: Double, position: Double) -> Double? {
        duration > 0 ? max(duration - position, 1) : nil
    }

    /// The index of the synced line that is current at a position, or -1 before the first line.
    static func activeLyricIndex(timesMs: [Int?], positionMs: Int) -> Int {
        var active = -1
        for (index, time) in timesMs.enumerated() {
            if let time, time <= positionMs { active = index }
        }
        return active
    }

    /// Ogg Vorbis and Opus have no decoder in AVFoundation.
    static func undecodable(codec: String?, mediaType: String?, name: String?) -> Bool {
        let codec = codec?.lowercased() ?? ""
        let type = mediaType?.lowercased() ?? ""
        let ext = name.map { ($0 as NSString).pathExtension.lowercased() } ?? ""
        return ["vorbis", "opus"].contains(codec) || type.contains("ogg") || type.contains("opus")
            || ["ogg", "oga", "opus"].contains(ext)
    }
}

/// The queue as saved between launches, in Android's JSON:
/// `{"tracks":[…],"index":1,"positionMs":42000,"shuffle":true,"repeatMode":2,"playedAtMs":1700000000000}`.
nonisolated struct QueueSnapshot: Equatable, Sendable {
    var trackIDs: [String]
    var index: Int
    var positionMs: Int64
    var shuffle: Bool
    /// Media3's integers: 0 off, 1 one, 2 all.
    var repeatMode: Int
    /// When audio last played. A snapshot without it counts as stale.
    var playedAtMs: Int64 = 0

    static let key = "music_player_queue"

    func isFresh(nowMs: Int64) -> Bool { nowMs - playedAtMs < MusicRules.idleQueueTimeoutMs }

    func encoded() -> String {
        let object: [String: Any] = ["tracks": trackIDs, "index": index, "positionMs": positionMs, "shuffle": shuffle,
                                     "repeatMode": repeatMode, "playedAtMs": playedAtMs]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Blank IDs are dropped, an empty list is no snapshot, the index is clamped to the list, the
    /// position is at least 0 and the repeat mode is 0 to 2. Junk decodes to nil.
    static func decode(_ value: String?) -> QueueSnapshot? {
        guard let value, let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
              let tracks = object["tracks"] as? [Any] else { return nil }
        let ids = tracks.compactMap { $0 as? String }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !ids.isEmpty else { return nil }
        func integer(_ key: String) -> Int64 { (object[key] as? NSNumber)?.int64Value ?? 0 }
        return QueueSnapshot(trackIDs: ids, index: Int(min(max(integer("index"), 0), Int64(ids.count - 1))),
                             positionMs: max(integer("positionMs"), 0), shuffle: (object["shuffle"] as? Bool) ?? false,
                             repeatMode: Int(min(max(integer("repeatMode"), 0), 2)), playedAtMs: integer("playedAtMs"))
    }
}

/// The order tracks play in. The queue on screen never changes when shuffle turns on: the player
/// keeps a shuffled order beside it, as Media3 does, and walks that instead.
nonisolated struct PlayOrder: Equatable, Sendable {
    /// Queue indices in shuffled play order. Always a permutation of the queue's indices.
    private(set) var shuffled: [Int] = []

    init() {}

    init(count: Int, using generator: inout some RandomNumberGenerator) {
        reset(count: count, using: &generator)
    }

    /// A new shuffled order for a new queue. The track that starts the queue sits wherever the
    /// shuffle put it, as in Media3: without repeat, the tracks before it in the order do not play.
    mutating func reset(count: Int, using generator: inout some RandomNumberGenerator) {
        shuffled = Array(0..<max(count, 0)).shuffled(using: &generator)
    }

    /// New tracks at queue index `at`: later indices shift up and the new ones land at random places.
    mutating func insert(count: Int, at: Int, using generator: inout some RandomNumberGenerator) {
        guard count > 0 else { return }
        shuffled = shuffled.map { $0 >= at ? $0 + count : $0 }
        for index in at..<(at + count) {
            shuffled.insert(index, at: Int.random(in: 0...shuffled.count, using: &generator))
        }
    }

    mutating func remove(at index: Int) {
        shuffled.removeAll { $0 == index }
        shuffled = shuffled.map { $0 > index ? $0 - 1 : $0 }
    }

    mutating func move(from: Int, to: Int) {
        shuffled = shuffled.map { value in
            if value == from { return to }
            if from < to, value > from, value <= to { return value - 1 }
            if from > to, value >= to, value < from { return value + 1 }
            return value
        }
    }

    /// The queue index after `index`, or nil at the end. Repeat all wraps. Repeat one moves on
    /// like repeat off, as Media3 does for Next.
    func next(after index: Int, count: Int, shuffle: Bool, repeatAll: Bool) -> Int? {
        step(from: index, by: 1, count: count, shuffle: shuffle, repeatAll: repeatAll)
    }

    func previous(before index: Int, count: Int, shuffle: Bool, repeatAll: Bool) -> Int? {
        step(from: index, by: -1, count: count, shuffle: shuffle, repeatAll: repeatAll)
    }

    private func step(from index: Int, by delta: Int, count: Int, shuffle: Bool, repeatAll: Bool) -> Int? {
        guard count > 0, index >= 0, index < count else { return nil }
        let order = shuffle && shuffled.count == count ? shuffled : Array(0..<count)
        guard let place = order.firstIndex(of: index) else { return nil }
        let target = place + delta
        if order.indices.contains(target) { return order[target] }
        return repeatAll ? order[(target + count) % count] : nil
    }
}

/// The player's error line (`describe` in Android's `MusicPlayerConnection.kt`).
nonisolated enum PlaybackErrorKind: Equatable, Sendable {
    case connection, badStatus, fileMissing, format, output
    case other(String)

    var text: String {
        switch self {
        case .connection: "Could not reach CloudShelf"
        case .badStatus: "CloudShelf refused the stream"
        case .fileMissing: "The track file is missing"
        case .format: "This format cannot be decoded on this device"
        case .output: "Audio output is unavailable"
        case .other(let name): "Playback stopped: \(name)"
        }
    }

    /// Android retries these once per track.
    var isNetwork: Bool {
        switch self {
        case .connection, .badStatus: true
        case .other(let name): name == "io unspecified"
        default: false
        }
    }

    /// Maps an AVFoundation failure. `status` is the HTTP status from the item's error log, when it has one.
    static func of(_ error: (any Error)?, status: Int? = nil) -> PlaybackErrorKind {
        if let status, status >= 400 { return .badStatus }
        guard let error = error as NSError? else { return .other("io unspecified") }
        let chain = sequence(first: error) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }
        for error in chain {
            if error.domain == NSURLErrorDomain {
                switch error.code {
                case NSURLErrorBadServerResponse, NSURLErrorUserAuthenticationRequired, NSURLErrorNoPermissionsToReadFile,
                     NSURLErrorResourceUnavailable, NSURLErrorRedirectToNonExistentLocation:
                    return .badStatus
                case NSURLErrorFileDoesNotExist: return .fileMissing
                default: return .connection
                }
            }
            if error.domain == NSCocoaErrorDomain, [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return .fileMissing
            }
            if error.domain == NSPOSIXErrorDomain, error.code == 2 { return .fileMissing }
            if error.domain == "AVFoundationErrorDomain" {
                switch error.code {
                // fileFormatNotRecognized, decoderNotFound, decodeFailed, failedToParse, formatUnsupported, undecodableMediaData.
                case -11828, -11833, -11821, -11853, -11864, -11855: return .format
                // fileFailedToParse (older name), contentIsUnavailable.
                case -11829, -11863: return .format
                // serverIncorrectlyConfigured, noLongerPlayable.
                case -11850, -11867: return .badStatus
                default: break
                }
            }
        }
        return .other("io unspecified")
    }
}
