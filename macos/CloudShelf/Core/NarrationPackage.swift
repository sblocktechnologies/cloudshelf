import CryptoKit
import Foundation

/// A narrated book's detached media as fetched from the server, checked and ready to download.
nonisolated struct PreparedNarrationPackage: Sendable {
    let itemID: String
    let sourceSha256: String
    let narration: NarrationManifest
    let illustrations: IllustrationManifest?

    /// Audio plus every illustration.
    var downloadBytes: Int64 { narration.audio.size + (illustrations?.images ?? []).reduce(0) { $0 + ($1.size ?? 0) } }
}

/// A narration package on this device. Its manifests point at local files, so the reader can
/// read along and show timed illustrations with no connection.
nonisolated struct LocalNarrationPackage: Sendable {
    let narration: NarrationManifest
    let illustrations: IllustrationManifest?
    /// `narration.audio` has no extension. Give the player `audioMediaType` as its MIME type.
    let audioFile: URL
    var audioMediaType: String { narration.audio.mediaType ?? "audio/mpeg" }
}

/// Owns a narrated book's audio and timed illustrations as one revision-bound package, with
/// Android's layout, marker and limits:
///
///     <item folder>/narration/<epub sha256>/<audio sha256>/package.json, narration.audio, 00000-<24 hex>.jpg
///
/// The marker `package.json` is written only after every member passed its size and SHA-256.
/// Members download into `.<audio sha256>.partial/` and resume there.
nonisolated enum NarrationPackages {
    static let markerFile = "package.json"
    static let audioFile = "narration.audio"
    static let maxMarkerBytes: Int64 = 8 << 20
    static let minFreeBytes: Int64 = 128 << 20
    static let maxAudioBytes: Int64 = 8 << 30
    static let maxImageBytes: Int64 = 32 << 20
    static let maxImagePackageBytes: Int64 = 1 << 30
    static let maxImages = 10_000
    static let maxChapters = 10_000
    static let maxWords = 5_000_000

    /// Android's `matches`: the whole value, so a trailing line break is refused too.
    static func validID(_ value: String) -> Bool { value.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil }
    static func validHash(_ value: String) -> Bool { value.range(of: #"\A[a-fA-F0-9]{64}\z"#, options: .regularExpression) != nil }

    static func root(in itemFolder: URL) -> URL { itemFolder.appendingPathComponent("narration", isDirectory: true) }

    static func imageFilename(_ index: Int, _ image: BookIllustration) -> String {
        let ext = image.mediaType == "image/jpeg" ? "jpg" : image.mediaType == "image/png" ? "png" : "webp"
        return String(format: "%05d-%@.%@", index, String(image.sha256.lowercased().prefix(24)), ext)
    }

    // MARK: Fetch and check

    /// Fetches the narration and illustration manifests and checks them against the book edition.
    /// No illustrations (404) is fine. Anything else that fails, fails the package.
    static func prepare(itemID: String, sourceSha256: String, client: APIClient) async throws -> PreparedNarrationPackage {
        guard validID(itemID), validHash(sourceSha256) else { throw DownloadFailure(message: "Invalid book identity") }
        let narration: NarrationManifest = try await client.get("/api/v1/items/\(APIClient.encodeSegment(itemID))/narration")
        guard narration.itemId == itemID, narration.sourceSha256.lowercased() == sourceSha256.lowercased() else {
            throw DownloadFailure(message: "Listening metadata does not match this book edition")
        }
        guard validate(narration) else { throw DownloadFailure(message: "Listening metadata is not valid") }
        var illustrations: IllustrationManifest?
        do {
            let fetched: IllustrationManifest = try await client.get("/api/v1/items/\(APIClient.encodeSegment(itemID))/illustrations")
            guard validate(fetched, narration: narration) else { throw DownloadFailure(message: "Illustration metadata is not valid") }
            illustrations = fetched
        } catch let error as APIError where error.statusCode == 404 {
            illustrations = nil
        }
        return PreparedNarrationPackage(itemID: itemID, sourceSha256: sourceSha256.lowercased(), narration: narration, illustrations: illustrations)
    }

    static func validate(_ value: NarrationManifest) -> Bool {
        let duration = value.audio.durationMs
        guard value.version == 1, validID(value.itemId), validHash(value.sourceSha256),
              value.audio.mediaType?.hasPrefix("audio/") == true, (1...maxAudioBytes).contains(value.audio.size),
              validHash(value.audio.sha256), duration > 0,
              !value.chapters.isEmpty, value.chapters.count <= maxChapters,
              Set(value.chapters.map(\.index)).count == value.chapters.count else { return false }
        var words = 0
        for chapter in value.chapters {
            let starts = chapter.wordStartsMs, ends = chapter.wordEndsMs
            guard !chapter.href.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, starts.count == ends.count else { return false }
            words += starts.count
            guard words <= maxWords else { return false }
            for index in starts.indices {
                guard starts[index] >= 0, starts[index] < duration, ends[index] >= starts[index], ends[index] <= duration,
                      index == 0 || starts[index] >= starts[index - 1] else { return false }
            }
            let sentences = chapter.sentenceEnds ?? []
            guard sentences.allSatisfy({ starts.indices.contains($0) }),
                  zip(sentences, sentences.dropFirst()).allSatisfy({ $0 < $1 }) else { return false }
        }
        return true
    }

    static func validate(_ value: IllustrationManifest, narration: NarrationManifest) -> Bool {
        guard value.version == 1, value.itemId == narration.itemId, value.sourceSha256.lowercased() == narration.sourceSha256.lowercased(),
              value.audioSha256.lowercased() == narration.audio.sha256.lowercased(), value.audioDurationMs == narration.audio.durationMs,
              (1...maxImages).contains(value.images.count),
              value.images.reduce(0, { $0 + ($1.size ?? 0) }) <= maxImagePackageBytes,
              Set(value.images.map(\.id)).count == value.images.count else { return false }
        let chapters = Set(narration.chapters.map(\.index))
        let each = value.images.allSatisfy { image in
            guard let type = image.mediaType, let size = image.size, let chapter = image.chapterIndex, let alt = image.alt else { return false }
            return validID(image.id) && ["image/jpeg", "image/png", "image/webp"].contains(type) && (1...maxImageBytes).contains(size)
                && validHash(image.sha256) && image.timeMs >= 0 && image.timeMs < narration.audio.durationMs && chapters.contains(chapter)
                && !alt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && alt.count <= 2_000
        }
        return each && zip(value.images, value.images.dropFirst()).allSatisfy { $0.timeMs < $1.timeMs }
    }

    // MARK: Marker

    /// `package.json`, with Android's fields. URLs are not stored: they are rebuilt from the folder.
    private struct Marker: Codable {
        struct Audio: Codable { let mediaType: String; let size: Int64; let sha256: String; let durationMs: Int64 }
        struct Chapter: Codable { let index: Int; let href: String; let title: String; let wordStartsMs: [Int64]; let wordEndsMs: [Int64]; let sentenceEnds: [Int] }
        struct Narration: Codable {
            let version: Int; let itemId: String; let sourceSha256: String; let title: String; let narrator: String
            let audio: Audio; let chapters: [Chapter]
        }
        struct Image: Codable { let id: String; let mediaType: String; let size: Int64; let sha256: String; let timeMs: Int64; let chapterIndex: Int; let alt: String }
        struct Illustrations: Codable {
            let version: Int; let itemId: String; let sourceSha256: String; let audioSha256: String
            let audioDurationMs: Int64; let title: String; let images: [Image]
        }
        let version: Int
        let itemId: String
        let sourceSha256: String
        let narration: Narration
        let illustrations: Illustrations?
    }

    private static func marker(_ value: PreparedNarrationPackage) throws -> Data {
        let narration = value.narration
        let marker = Marker(
            version: 1, itemId: value.itemID, sourceSha256: value.sourceSha256.lowercased(),
            narration: .init(version: 1, itemId: narration.itemId, sourceSha256: narration.sourceSha256.lowercased(),
                             title: narration.title ?? "", narrator: narration.narrator ?? "",
                             audio: .init(mediaType: narration.audio.mediaType ?? "", size: narration.audio.size,
                                          sha256: narration.audio.sha256.lowercased(), durationMs: narration.audio.durationMs),
                             chapters: narration.chapters.map {
                                 .init(index: $0.index, href: $0.href, title: $0.title ?? "", wordStartsMs: $0.wordStartsMs,
                                       wordEndsMs: $0.wordEndsMs, sentenceEnds: $0.sentenceEnds ?? [])
                             }),
            illustrations: value.illustrations.map { set in
                .init(version: 1, itemId: value.itemID, sourceSha256: set.sourceSha256.lowercased(), audioSha256: set.audioSha256.lowercased(),
                      audioDurationMs: set.audioDurationMs ?? narration.audio.durationMs, title: set.title ?? "",
                      images: set.images.map {
                          .init(id: $0.id, mediaType: $0.mediaType ?? "", size: $0.size ?? 0, sha256: $0.sha256.lowercased(),
                                timeMs: $0.timeMs, chapterIndex: $0.chapterIndex ?? 0, alt: $0.alt ?? "")
                      })
            })
        return try JSONEncoder().encode(marker)
    }

    /// The published package for exactly this book, EPUB hash and audio hash, or nil. Valid means
    /// the marker decodes and passes the limits, names all three, and every member file exists
    /// with its declared length. Members are not hashed again.
    static func load(itemFolder: URL, itemID: String, sourceSha256: String, audioSha256: String) -> LocalNarrationPackage? {
        guard validID(itemID), validHash(sourceSha256), validHash(audioSha256) else { return nil }
        let directory = root(in: itemFolder).appendingPathComponent(sourceSha256.lowercased()).appendingPathComponent(audioSha256.lowercased())
        let markerURL = directory.appendingPathComponent(markerFile)
        guard let length = fileSize(markerURL), (1...maxMarkerBytes).contains(length), let data = try? Data(contentsOf: markerURL),
              let marker = try? JSONDecoder().decode(Marker.self, from: data), marker.version == 1 else { return nil }
        let audioURL = directory.appendingPathComponent(audioFile)
        let stored = marker.narration
        let narration = NarrationManifest(
            itemId: stored.itemId, sourceSha256: stored.sourceSha256, narrator: stored.narrator,
            audio: NarrationAudio(mediaType: stored.audio.mediaType, size: stored.audio.size, sha256: stored.audio.sha256,
                                  durationMs: stored.audio.durationMs, url: audioURL),
            chapters: stored.chapters.map {
                NarrationChapter(index: $0.index, href: $0.href, title: $0.title, wordStartsMs: $0.wordStartsMs,
                                 wordEndsMs: $0.wordEndsMs, sentenceEnds: $0.sentenceEnds)
            },
            version: stored.version, title: stored.title)
        let illustrations = marker.illustrations.map { set in
            IllustrationManifest(sourceSha256: set.sourceSha256, audioSha256: set.audioSha256, images: set.images.enumerated().map { index, image in
                let placeholder = BookIllustration(id: image.id, sha256: image.sha256, timeMs: image.timeMs, chapterIndex: image.chapterIndex,
                                                   alt: image.alt, url: directory, mediaType: image.mediaType, size: image.size)
                return BookIllustration(id: image.id, sha256: image.sha256, timeMs: image.timeMs, chapterIndex: image.chapterIndex, alt: image.alt,
                                        url: directory.appendingPathComponent(imageFilename(index, placeholder)),
                                        mediaType: image.mediaType, size: image.size)
            }, version: set.version, itemId: set.itemId, audioDurationMs: set.audioDurationMs, title: set.title)
        }
        guard validate(narration), illustrations.map({ validate($0, narration: narration) }) ?? true,
              narration.itemId == itemID, narration.sourceSha256.lowercased() == sourceSha256.lowercased(),
              narration.audio.sha256.lowercased() == audioSha256.lowercased(), fileSize(audioURL) == narration.audio.size,
              (illustrations?.images ?? []).allSatisfy({ fileSize($0.url) == $0.size }) else { return nil }
        return LocalNarrationPackage(narration: narration, illustrations: illustrations, audioFile: audioURL)
    }

    private static func fileSize(_ url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { return nil }
        return values.fileSize.map(Int64.init)
    }

    private static func matches(_ local: LocalNarrationPackage, _ prepared: PreparedNarrationPackage) -> Bool {
        guard local.narration.sourceSha256.lowercased() == prepared.sourceSha256.lowercased(),
              local.narration.audio.sha256.lowercased() == prepared.narration.audio.sha256.lowercased(),
              local.narration.audio.size == prepared.narration.audio.size else { return false }
        let mine = local.illustrations?.images ?? [], theirs = prepared.illustrations?.images ?? []
        return mine.count == theirs.count && zip(mine, theirs).allSatisfy {
            $0.id == $1.id && $0.sha256.lowercased() == $1.sha256.lowercased() && $0.size == $1.size && $0.timeMs == $1.timeMs
                && $0.chapterIndex == $1.chapterIndex
        }
    }

    // MARK: Download

    /// Downloads and publishes the package, or returns the one already here when it is the same.
    ///
    /// A package with the same audio but other illustrations is upgraded in place: only the missing
    /// images are fetched into the published folder, a temporary marker replaces `package.json` in
    /// one step, and files that are no longer members are removed. The audio is never fetched twice.
    /// Needs the bytes still missing plus 128 MiB free.
    static func download(_ prepared: PreparedNarrationPackage, itemFolder: URL, transport: any FileTransport,
                         authorization: @Sendable (URL) -> [String: String]?, freeBytes: Int64,
                         progress: @escaping @Sendable (Int64) -> Void) async throws -> LocalNarrationPackage {
        let fm = FileManager.default
        let audioHash = prepared.narration.audio.sha256.lowercased()
        let existing = load(itemFolder: itemFolder, itemID: prepared.itemID, sourceSha256: prepared.sourceSha256, audioSha256: audioHash)
        if let existing, matches(existing, prepared) { return existing }
        let itemRoot = root(in: itemFolder).appendingPathComponent(prepared.sourceSha256.lowercased(), isDirectory: true)
        let final = itemRoot.appendingPathComponent(audioHash, isDirectory: true)
        let staging = itemRoot.appendingPathComponent(".\(audioHash).partial", isDirectory: true)
        let upgrading = existing != nil
        let destination = upgrading ? final : staging
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)

        struct Member { let url: URL; let size: Int64; let sha256: String; let file: URL }
        var members = [Member(url: prepared.narration.audio.url, size: prepared.narration.audio.size, sha256: audioHash,
                              file: destination.appendingPathComponent(audioFile))]
        for (index, image) in (prepared.illustrations?.images ?? []).enumerated() {
            members.append(Member(url: image.url, size: image.size ?? 0, sha256: image.sha256.lowercased(),
                                  file: destination.appendingPathComponent(imageFilename(index, image))))
        }
        let expected = Set(members.map(\.file.lastPathComponent) + [markerFile])
        if !upgrading {
            for name in (try? fm.contentsOfDirectory(atPath: staging.path)) ?? [] where !expected.contains(name) {
                try? fm.removeItem(at: staging.appendingPathComponent(name))
            }
        }
        var trusted: [String: URL] = [:]
        if let existing {
            trusted[existing.narration.audio.sha256.lowercased()] = existing.audioFile
            for image in existing.illustrations?.images ?? [] { trusted[image.sha256.lowercased()] = image.url }
        }
        let required = members.reduce(0) { $0 + $1.size }
        let present = members.reduce(Int64(0)) { $0 + min(fileSize($1.file) ?? 0, $1.size) }
        guard freeBytes >= max(required - present, 0) + minFreeBytes else { throw DownloadFailure.lowPackageStorage }

        var completed: Int64 = 0
        for member in members {
            try Task.checkCancellation()
            let isTrusted = trusted[member.sha256]?.standardizedFileURL == member.file.standardizedFileURL && fileSize(member.file) == member.size
            if !isTrusted {
                guard var headers = authorization(member.url) else {
                    throw DownloadFailure(message: "Offline media URL does not match the configured authenticated server")
                }
                // A changed recording must not be joined to the bytes already here.
                headers["If-Match"] = "\"sha256-\(member.sha256)\""
                if let size = fileSize(member.file), size == member.size, try await hash(member.file) != member.sha256 {
                    try? fm.removeItem(at: member.file)
                }
                let base = completed
                let request = TransferRequest(key: "\(prepared.itemID)/narration/\(member.sha256)", url: member.url, headers: headers,
                                              size: member.size, partial: member.file)
                do {
                    try await transport.fetch(request) { progress(base + $0) }
                } catch let error as TransferError {
                    switch error {
                    case .status(let code): throw DownloadFailure(message: "Offline media download returned HTTP \(code)", retries: DownloadFailure.status(code).retries)
                    case .invalidRange, .unexpectedRange, .tooLong: throw DownloadFailure(message: "Offline media returned an invalid byte range", retries: true)
                    case .interrupted: throw DownloadFailure(message: "Offline media download was interrupted", retries: true)
                    }
                }
                guard try await hash(member.file) == member.sha256 else {
                    try? fm.removeItem(at: member.file)
                    throw DownloadFailure(message: "Offline media checksum did not match", retries: true)
                }
            }
            completed += member.size
            progress(completed)
        }

        let marker = try marker(prepared)
        if upgrading {
            // The old marker stays valid until the new one replaces it in one step.
            let temporary = final.appendingPathComponent(".\(markerFile).tmp")
            try marker.write(to: temporary)
            _ = try fm.replaceItemAt(final.appendingPathComponent(markerFile), withItemAt: temporary)
            for name in (try? fm.contentsOfDirectory(atPath: final.path)) ?? [] where !expected.contains(name) {
                try? fm.removeItem(at: final.appendingPathComponent(name))
            }
            try? fm.removeItem(at: staging)
        } else {
            try marker.write(to: staging.appendingPathComponent(markerFile))
            try? fm.removeItem(at: final)
            try fm.moveItem(at: staging, to: final)
            for name in (try? fm.contentsOfDirectory(atPath: itemRoot.path)) ?? [] where name != audioHash {
                try? fm.removeItem(at: itemRoot.appendingPathComponent(name))
            }
        }
        guard let published = load(itemFolder: itemFolder, itemID: prepared.itemID, sourceSha256: prepared.sourceSha256, audioSha256: audioHash) else {
            throw DownloadFailure(message: "Offline listening package failed its publication check")
        }
        // Packages for other editions of this book go.
        for name in (try? fm.contentsOfDirectory(atPath: root(in: itemFolder).path)) ?? [] where name != prepared.sourceSha256.lowercased() {
            try? fm.removeItem(at: root(in: itemFolder).appendingPathComponent(name))
        }
        return published
    }

    @concurrent
    private static func hash(_ url: URL) async throws -> String { try Downloads.sha256(of: url).1 }
}
