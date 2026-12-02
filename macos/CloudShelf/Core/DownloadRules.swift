import CryptoKit
import Foundation

/// Where an item's offline copy stands, with Android's names. Stored per item and kept across
/// relaunches. `stale` means a copy exists for an older revision: it reads as not downloaded.
nonisolated enum DownloadState: String, Codable, Sendable {
    case remote = "REMOTE", queued = "QUEUED", downloading = "DOWNLOADING", verifying = "VERIFYING"
    case cached = "CACHED", stale = "STALE", error = "ERROR"

    /// Queued, downloading or verifying.
    var isActive: Bool { self == .queued || self == .downloading || self == .verifying }
}

/// What makes a catalog file the same file: its id, size and SHA-256.
nonisolated struct FileIdentity: Codable, Hashable, Sendable {
    let id: String
    let size: Int64
    let sha256: String

    init(_ file: MediaFile) {
        id = file.id
        size = file.size
        sha256 = file.sha256.lowercased()
    }

    init(id: String, size: Int64, sha256: String) {
        self.id = id
        self.size = size
        self.sha256 = sha256.lowercased()
    }
}

/// Which of Android's four download workers an item follows.
nonisolated enum DownloadMedium: String, Codable, Sendable {
    case game, book, pages, music

    /// A book with an EPUB follows the book rules. A comic, and a PDF from any library, follows
    /// the page-document rules. Nil for kinds with no downloads (video, notebooks).
    init?(_ item: MediaItem) {
        switch item.type {
        case .game: self = .game
        case .music: self = .music
        case .comic: self = .pages
        case .book, .unknown:
            guard let name = item.primaryFile?.name.lowercased() else { return nil }
            if name.hasSuffix(".epub") { self = .book } else if name.hasSuffix(".pdf") { self = .pages } else { return nil }
        default: return nil
        }
    }

    /// Runs tried again by themselves after the first: games 10, books 4, comics and PDFs 3, music none.
    /// Android compares WorkManager's `runAttemptCount`, which is 0 on the first run, so a game
    /// that keeps failing runs 11 times, a book 5 and a comic 4.
    var maxRetries: Int {
        switch self {
        case .game: 10
        case .book: 4
        case .pages: 3
        case .music: 0
        }
    }

    /// Music tracks and EPUBs transfer one at a time. Games and page documents each run alone.
    var isSerial: Bool { self == .music || self == .book }

    var defaultError: String {
        switch self {
        case .game: "Download failed"
        case .book: "Book download failed"
        case .pages: "Comic download failed"
        case .music: "Music download failed"
        }
    }
}

/// A download failure with the text shown on the item. `retries` follows Android's worker for
/// the medium: an I/O failure is tried again, a refusal is not.
nonisolated struct DownloadFailure: LocalizedError, Equatable, Sendable {
    let message: String
    var retries = false
    var errorDescription: String? { message }

    static let lowComicStorage = DownloadFailure(message: "Not enough storage to download this comic")
    static let lowPackageStorage = DownloadFailure(message: "Not enough device storage for the complete offline listening package")
    static let catalogChanged = DownloadFailure(message: "Catalog changed during download")
    static let unsupportedComic = DownloadFailure(message: "Unsupported comic format")
    /// A failed JSON call of a book download: tried again for the statuses Android's book worker retries.
    static func status(_ code: Int) -> DownloadFailure {
        .init(message: "CloudShelf returned HTTP \(code)", retries: [408, 429, 500, 502, 503, 504].contains(code))
    }

    /// A file whose length is not the catalog's, in the words of Android's worker for the medium.
    /// `received` is the length on disk.
    static func size(_ name: String, medium: DownloadMedium, expected: Int64, received: Int64) -> DownloadFailure {
        switch medium {
        case .game: .init(message: "Size verification failed for \(name)", retries: true)
        case .pages: .init(message: "Expected \(expected) bytes but received \(received)", retries: true)
        case .book: .init(message: received > expected ? "Book download is larger than its catalog size" : "Book download is incomplete")
        case .music: .init(message: "Downloaded size did not match catalog")
        }
    }

    /// A file whose SHA-256 is not the catalog's.
    static func hash(_ name: String, medium: DownloadMedium) -> DownloadFailure {
        switch medium {
        case .game, .pages: .init(message: "SHA-256 verification failed for \(name)", retries: true)
        case .book: .init(message: "Book checksum did not match; please retry")
        case .music: .init(message: "Downloaded SHA-256 did not match catalog")
        }
    }

    /// A failed transfer. Android's game and comic workers throw an I/O error for every HTTP
    /// status, so those are tried again. Its EPUB download and its music worker are not.
    static func transfer(_ error: TransferError, medium: DownloadMedium, name: String, expected: Int64, received: Int64) -> DownloadFailure {
        switch (medium, error) {
        case (.game, .status(let code)): .init(message: "Server returned HTTP \(code) instead of a resumable range", retries: true)
        case (.game, .invalidRange), (.game, .unexpectedRange): .init(message: "Server returned an invalid Content-Range", retries: true)
        case (.game, .tooLong): .init(message: "Server returned an invalid range length", retries: true)
        case (.game, .interrupted): .init(message: "Download interrupted; the completed bytes will resume automatically", retries: true)
        case (.pages, .status(let code)): .init(message: "Server returned HTTP \(code)", retries: true)
        case (.pages, .invalidRange): .init(message: "Invalid Content-Range", retries: true)
        case (.pages, .unexpectedRange): .init(message: "Unexpected Content-Range", retries: true)
        case (.pages, .tooLong): .init(message: "Download exceeded expected size", retries: true)
        case (.pages, .interrupted): size(name, medium: medium, expected: expected, received: received)
        case (.book, .status(let code)): .init(message: "Book download failed (HTTP \(code))")
        case (.book, .tooLong): .init(message: "Book download is larger than its catalog size")
        case (.book, .interrupted): .init(message: "Book download is incomplete")
        case (.music, .status(let code)): .init(message: "CloudShelf returned HTTP \(code)")
        case (.music, .tooLong): .init(message: "Download exceeded catalog size")
        case (.music, .interrupted): size(name, medium: medium, expected: expected, received: received)
        // Android's EPUB download never resumes, so it has no words for these.
        case (.book, .invalidRange), (.book, .unexpectedRange), (.music, .invalidRange), (.music, .unexpectedRange):
            .init(message: "Server returned an invalid resume range", retries: medium == .book)
        }
    }
}

/// One item's download state on disk.
nonisolated struct DownloadRecord: Codable, Equatable, Sendable {
    var state: DownloadState
    var progress: Double = 0
    var error: String?
    var medium: DownloadMedium?
    /// The file set this state belongs to. A catalog with another set makes it stale.
    var files: [FileIdentity]
    /// IDs of files with a verified copy on this device.
    var local: Set<String> = []
    /// Runs that have failed since the user last asked for the download.
    var attempts = 0
    var title: String?
    /// True while a failed run waits for its automatic retry. Saved, so the retry survives a relaunch,
    /// as WorkManager keeps Android's.
    var retryPending: Bool?
    /// When that retry is due. The rest of the wait still counts after a relaunch.
    var retryAt: Date?
}

/// Rules shared by every download, taken from Android.
nonisolated enum DownloadRules {
    /// True when both sets hold the same files: the same count, no duplicate ids, and every fresh
    /// file has an old one with its id, size and SHA-256 (case ignored).
    static func sameFiles(_ old: [FileIdentity], _ fresh: [FileIdentity]) -> Bool {
        guard old.count == fresh.count else { return false }
        let byID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard byID.count == old.count else { return false }
        return fresh.allSatisfy { file in
            guard let old = byID[file.id] else { return false }
            return old.size == file.size && old.sha256 == file.sha256
        }
    }

    /// What a catalog refresh does to an item's download state. Same files: nothing changes. Other
    /// files and something was local: stale, progress 0, error and local copies cleared (one
    /// changed BIN invalidates the whole game). Other files and nothing local: nil, so it reads
    /// as remote.
    static func reconcile(_ record: DownloadRecord, fresh: [FileIdentity]) -> DownloadRecord? {
        if sameFiles(record.files, fresh) { return record }
        guard record.state == .cached || !record.local.isEmpty else { return nil }
        return DownloadRecord(state: .stale, medium: record.medium, files: fresh, title: record.title)
    }

    /// Stable name for a file set, so a changed revision needs a fresh download.
    static func identityHash(_ files: [MediaFile]) -> String {
        let joined = files.sorted { $0.order < $1.order }.map { "\($0.id):\($0.size):\($0.sha256.lowercased())" }.joined(separator: ",")
        return SHA256.hash(data: Data(joined.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The format of a comic library's primary file, or nil when the reader cannot open it.
    static func pageFormat(_ file: MediaFile) -> String? {
        let name = file.name.lowercased()
        switch file.mediaType.lowercased() {
        case "application/vnd.comicbook+zip": return "cbz"
        case "application/pdf": return "pdf"
        case "application/octet-stream": return name.hasSuffix(".cbz") ? "cbz" : name.hasSuffix(".pdf") ? "pdf" : nil
        default: return nil
        }
    }

    /// The wait before run number `attempt + 1`, as WorkManager's default: 30 seconds doubling, at most five hours.
    static func backoff(attempt: Int) -> Duration {
        .seconds(min(30 * pow(2, Double(max(attempt, 1) - 1)), 5 * 60 * 60))
    }

    /// "Size" on details pages, in 1024 steps: "1.5 GB", "12.0 MB", "340 KB", "12 B".
    static func formatBytes(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if value >= 1024 * 1024 * 1024 { return String(format: "%.1f GB", value / (1024 * 1024 * 1024)) }
        if value >= 1024 * 1024 { return String(format: "%.1f MB", value / (1024 * 1024)) }
        if value >= 1024 { return String(format: "%.0f KB", value / 1024) }
        return "\(bytes) B"
    }

    /// The status line under a details page's buttons, or nil for states with no line.
    /// `verifying` is "Verifying files…" for a game and "Verifying download…" for the rest.
    static func statusText(_ state: DownloadState, progress: Double, error: String?, medium: DownloadMedium?) -> String? {
        switch state {
        case .queued: "Waiting to download…"
        case .downloading: "Downloading \(Int(max(0, min(progress, 1)) * 100))%"
        case .verifying: medium == .game ? "Verifying files…" : "Verifying download…"
        case .error: error ?? "Download failed"
        default: nil
        }
    }

    /// An album's state from its tracks, first match wins: all cached, any error, any verifying,
    /// any downloading, any queued, some cached (stale), else remote.
    static func albumState(_ states: [DownloadState]) -> DownloadState {
        if !states.isEmpty, states.allSatisfy({ $0 == .cached }) { return .cached }
        for state in [DownloadState.error, .verifying, .downloading, .queued] where states.contains(state) { return state }
        return states.contains(.cached) ? .stale : .remote
    }
}

/// Download speed and time left, from progress changes. Android's `rememberDownloadEstimate`.
nonisolated struct DownloadEstimate: Sendable {
    private var lastBytes: Int64 = 0
    private var lastTime: TimeInterval = 0
    private(set) var bytesPerSecond: Double = 0
    private(set) var secondsLeft: Int?

    /// Feeds one progress value. A sample counts once 750 ms passed and bytes grew. Speed is
    /// smoothed 75 to 25. Bytes going backwards start over.
    mutating func update(bytes: Int64, total: Int64, now: TimeInterval = Date().timeIntervalSinceReferenceDate) {
        if bytes < lastBytes || lastTime == 0 {
            self = DownloadEstimate()
            lastBytes = bytes
            lastTime = now
            return
        }
        guard now - lastTime >= 0.75, bytes > lastBytes else { return }
        let sample = Double(bytes - lastBytes) / (now - lastTime)
        bytesPerSecond = bytesPerSecond == 0 ? sample : bytesPerSecond * 0.75 + sample * 0.25
        secondsLeft = bytesPerSecond > 0 ? Int((Double(max(total - bytes, 0)) / bytesPerSecond).rounded()) : nil
        lastBytes = bytes
        lastTime = now
    }

    /// "1.7 MB/s · 9 min left", or nil before the first sample.
    var text: String? {
        guard bytesPerSecond > 0, let secondsLeft else { return nil }
        return Self.format(bytesPerSecond: bytesPerSecond, secondsLeft: secondsLeft)
    }

    static func format(bytesPerSecond: Double, secondsLeft: Int) -> String {
        let speed = bytesPerSecond >= 1_000_000 ? String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
            : "\(max(1, Int(bytesPerSecond / 1000))) KB/s"
        let left: String
        if secondsLeft < 60 {
            left = "\(max(1, secondsLeft)) sec left"
        } else if secondsLeft < 3600 {
            left = "\(Int((Double(secondsLeft) / 60).rounded(.up))) min left"
        } else {
            let hours = secondsLeft / 3600
            let minutes = Int((Double(secondsLeft % 3600) / 60).rounded(.up))
            left = minutes == 0 ? "\(hours) hr left" : "\(hours) hr \(minutes) min left"
        }
        return "\(speed) · \(left)"
    }
}
