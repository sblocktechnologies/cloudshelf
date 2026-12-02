import CryptoKit
import Foundation

// The iOS twin of Android's `SafSaveTree.kt`. Android holds a folder grant from its picker. Here
// the player picks the emulator's folder once in the document picker (for RetroArch, "On My
// iPhone > RetroArch") and the app keeps a security-scoped bookmark to it.

/// A folder the player chose, kept as bookmark data. `path` is what the bookmark pointed at when
/// it was made, for display and for comparing two folders.
nonisolated struct SaveFolderRef: Codable, Hashable, Sendable {
    var bookmark: Data
    var path: String

    /// A folder inside the app's own container needs no bookmark. Tests use this too.
    init(plain url: URL) {
        bookmark = Data()
        path = url.standardizedFileURL.path
    }

    init(bookmarking url: URL) throws {
        do {
            bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            throw SaveSafetyError("Folder access could not be saved. Choose the folder again.")
        }
        path = url.standardizedFileURL.path
    }

    /// The folder now. A folder that moved is found through its bookmark.
    func resolve() throws -> URL {
        guard !bookmark.isEmpty else { return URL(fileURLWithPath: path, isDirectory: true) }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            throw SaveSafetyError("Save folder access was revoked. Select the RetroArch folder again.")
        }
        return url
    }

    /// Runs `body` with the folder open for reading and writing.
    func access<T>(_ body: (URL) throws -> T) throws -> T {
        let url = try resolve()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }

    /// Lower-cased real path, for the overlap rules.
    var location: String { ((try? resolve()) ?? URL(fileURLWithPath: path)).resolvingSymlinksInPath().path.lowercased() }

    static func overlaps(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") }
}

/// The RetroArch folder the player picked, remembered for every game.
nonisolated enum RetroArchFolder {
    static let defaultsKey = "retroarch_folder_bookmark"

    static func remembered(_ defaults: UserDefaults = .standard) -> SaveFolderRef? {
        guard let data = defaults.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(SaveFolderRef.self, from: data)
    }

    /// Call only with a folder the player just picked. Android accepts one exact folder. Here the
    /// test is the layout: the folder must hold RetroArch's `saves` and `states` folders.
    @discardableResult
    static func persist(_ url: URL, defaults: UserDefaults = .standard, bookmarked: Bool = true) throws -> SaveFolderRef {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard (try? child(url, "states")) != nil, (try? child(url, "saves")) != nil else {
            throw SaveSafetyError("Choose the RetroArch folder, not a state or game folder.")
        }
        let ref = bookmarked ? try SaveFolderRef(bookmarking: url) : SaveFolderRef(plain: url)
        defaults.set(try JSONEncoder().encode(ref), forKey: defaultsKey)
        return ref
    }

    private static func directories(_ parent: URL) throws -> [URL] {
        guard let children = try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: []) else {
            throw SaveSafetyError("The RetroArch folder is unavailable.")
        }
        return children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private static func child(_ parent: URL, _ name: String) throws -> URL {
        let found = try directories(parent).filter { $0.lastPathComponent.lowercased() == name }
        guard found.count == 1 else { throw SaveSafetyError("RetroArch has no \(name) folder.") }
        return found[0]
    }

    /// Android's `core_<platformId>` setting, under the same name: the player's own core for a platform.
    static func coreKey(_ platformID: String) -> String { "core_\(platformID)" }

    /// The core whose folders hold a game's saves: the player's own for the platform, else the
    /// server's suggestion. RetroArch for iOS cannot be told which core to run, so the name only
    /// picks the save folders.
    static func core(for item: MediaItem, defaults: UserDefaults = .standard) -> String? {
        if let platform = item.media?.game?.platformId,
           let own = defaults.string(forKey: coreKey(platform))?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty {
            return own
        }
        return item.media?.game?.launch?.suggestedCore
    }

    /// Saves the player's core for a platform. An empty name goes back to the server's suggestion.
    static func setCore(_ name: String, platform: String, defaults: UserDefaults = .standard) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { defaults.removeObject(forKey: coreKey(platform)) } else { defaults.set(trimmed, forKey: coreKey(platform)) }
    }

    /// The core's name as Android reduces it: cut at `_libretro`, then at the first dot, letters and digits only.
    static func requestedCore(_ suggestedCore: String?) -> String {
        let name = (suggestedCore ?? "").components(separatedBy: "_libretro").first ?? ""
        let stem = name.split(separator: ".", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return String(stem.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)).lowercased()
    }

    /// The launch core's `states` and `saves` folders inside the RetroArch folder. RetroArch for
    /// iOS sorts saves into a folder per core by default, named for the core, as on Android.
    static func coreFolders(root: SaveFolderRef, suggestedCore: String?) throws -> (states: SaveFolderRef, saves: SaveFolderRef) {
        try root.access { url in
            let states = try child(url, "states")
            let saves = try child(url, "saves")
            let requested = requestedCore(suggestedCore)
            try saveCheck(!requested.isEmpty, "This game's RetroArch core is not configured.")
            func core(_ parent: URL) throws -> SaveFolderRef {
                let matches = try directories(parent).filter { requestedCore($0.lastPathComponent) == requested }
                guard matches.count == 1 else {
                    let name = (suggestedCore ?? "").components(separatedBy: "_libretro").first ?? ""
                    throw SaveSafetyError("RetroArch has no \(name) save folder yet.")
                }
                return root.bookmark.isEmpty ? SaveFolderRef(plain: matches[0]) : try SaveFolderRef(bookmarking: matches[0])
            }
            return (try core(states), try core(saves))
        }
    }
}

/// One game's save files in the two chosen folders. Reads and writes go through plain file
/// descriptors, inside the folder's security scope.
nonisolated final class FolderSaveTree: SaveTree {
    private let stateFolder: SaveFolderRef
    private let batteryFolder: SaveFolderRef
    private let basename: String
    private let explicitMappings: [SaveMapping]
    private let beforeWrite: () throws -> Void
    /// The root grant covers its children. It is held while a child is used.
    private let root: SaveFolderRef?

    // One listing serves every read of a pass. A new `list` refreshes it, so the engine's last
    // listing still sees a file added, removed or renamed during a capture.
    private var cachedFiles: [String: URL] = [:]
    private var cachedAllowed: Set<String> = []
    private var hasSnapshot = false

    init(states: SaveFolderRef, saves: SaveFolderRef, basename: String, explicitMappings: [SaveMapping] = [], root: SaveFolderRef? = nil,
         beforeWrite: @escaping () throws -> Void = { throw SaveSafetyError("A focused restore action must authorize source writes.") }) {
        stateFolder = states
        batteryFolder = saves
        self.basename = basename
        self.explicitMappings = explicitMappings
        self.root = root
        self.beforeWrite = beforeWrite
    }

    private func folder(_ prefix: String) -> SaveFolderRef { prefix == "states" ? stateFolder : batteryFolder }

    /// Runs `body` inside the scope of the root grant and of the folder itself.
    private func scoped<T>(_ prefix: String, _ body: (URL) throws -> T) throws -> T {
        let rootURL = try? root?.resolve()
        let rootScoped = rootURL?.startAccessingSecurityScopedResource() ?? false
        defer { if rootScoped { rootURL?.stopAccessingSecurityScopedResource() } }
        return try folder(prefix).access(body)
    }

    private func documents() throws -> [String: URL] {
        var result: [String: URL] = [:]
        for prefix in ["states", "saves"] {
            try scoped(prefix) { url in
                guard let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: []) else {
                    throw SaveSafetyError("The selected save folder is unavailable.")
                }
                var names: [String] = []
                for child in children {
                    let name = child.lastPathComponent
                    names.append(name)
                    if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
                    let path = "\(prefix)/\(name)"
                    if SaveMappings.isSafe(path) { result[path] = child }
                }
                try saveCheck(Set(names.map { $0.lowercased() }).count == names.count, "The provider has ambiguous save filenames.")
            }
        }
        return result
    }

    private func validateExplicit() throws {
        try saveCheck(explicitMappings.allSatisfy { mapping in
            let parts = mapping.path.split(separator: "/", omittingEmptySubsequences: false)
            return SaveMappings.isSafe(mapping.path) && parts.count == 2 && (parts[0] == "states" || parts[0] == "saves")
        })
        try saveCheck(Set(explicitMappings.map { $0.path.lowercased() }).count == explicitMappings.count)
    }

    func list() throws -> [SaveMapping] {
        let docs = try documents()
        let paths = Array(docs.keys)
        let discovered = SaveMappings.discover(paths: paths, folder: "states", basename: basename).filter { $0.role == .state || $0.role == .thumbnail }
            + SaveMappings.discover(paths: paths, folder: "saves", basename: basename).filter { $0.role == .battery || $0.role == .rtc }
        try validateExplicit()
        let explicit = explicitMappings.filter { docs[$0.path] != nil }
        let all = discovered.filter { found in !explicit.contains { $0.path == found.path } } + explicit
        let names = Set(all.map(\.path))
        cachedFiles = docs
        cachedAllowed = names.union(explicitMappings.map(\.path))
        hasSnapshot = true
        // Never claim that every save was captured when a matching file of unknown kind was left out.
        try saveCheck(!docs.keys.contains { Self.fileName($0).hasPrefix("\(basename).") && !names.contains($0) },
                      "This core has an unmapped save file. Add a verified core mapping before capture. No files were changed.")
        return all
    }

    func allowedMappings() throws -> [SaveMapping] {
        try validateExplicit()
        return try list().filter { found in !explicitMappings.contains { $0.path == found.path } } + explicitMappings
    }

    private static func fileName(_ path: String) -> String { path.split(separator: "/", maxSplits: 1).last.map(String.init) ?? path }
    private static func prefix(_ path: String) -> String { path.split(separator: "/", maxSplits: 1).first.map(String.init) ?? path }

    private func target(_ path: String) throws -> URL? {
        try saveCheck(SaveMappings.isSafe(path) && path.split(separator: "/", omittingEmptySubsequences: false).count == 2)
        if !hasSnapshot { _ = try allowedMappings() }
        try saveCheck(cachedAllowed.contains(path), "This file is not in the opted-in game mapping.")
        return cachedFiles[path]
    }

    func read(_ path: String) throws -> Data? {
        guard let url = try target(path) else { return nil }
        return try scoped(Self.prefix(path)) { _ in
            let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
            guard descriptor >= 0 else {
                if errno == ENOENT { return nil }
                throw SaveSafetyError("The save file could not be read.")
            }
            defer { close(descriptor) }
            return try Self.readAll(descriptor, check: {})
        }
    }

    private static func readAll(_ descriptor: Int32, check: () throws -> Void) throws -> Data {
        var info = stat()
        try saveCheck(fstat(descriptor, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && info.st_size >= 0 && info.st_size <= 64 << 20,
                      "The provider must expose a bounded regular file for recovery.")
        try saveCheck(lseek(descriptor, 0, SEEK_SET) == 0)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            try check()
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            try saveCheck(count >= 0)
            if count == 0 { break }
            data.append(buffer, count: count)
            try saveCheck(data.count <= 64 << 20, "Save exceeds the configured size limit. No saves were removed.")
        }
        return data
    }

    func replace(_ path: String, _ bytes: Data) throws { throw SaveSafetyError("A last-moment target hash is required.") }

    func replaceReviewed(_ path: String, _ bytes: Data, expected: String?) throws {
        try replaceWithCreationEvidence(path, bytes, expected: expected) { _ in }
    }

    func replaceWithCreationEvidence(_ path: String, _ bytes: Data, expected: String?, created: (CreationEvidence) throws -> Void) throws {
        try beforeWrite()
        let existing = try target(path)
        try saveCheck(existing != nil || expected == nil, "Restore target disappeared.")
        try saveCheck(existing == nil || expected != nil, "A new file appeared at the reviewed target.")
        let name = Self.fileName(path)
        try scoped(Self.prefix(path)) { folderURL in
            let descriptor: Int32
            var creationIdentity: (dev_t, ino_t)?
            if let existing {
                descriptor = open(existing.path, O_RDWR | O_NOFOLLOW)
                try saveCheck(descriptor >= 0, "The provider cannot replace this save safely.")
            } else {
                try saveCheck(explicitMappings.contains { $0.path == path }, "A new target needs explicit approval.")
                try beforeWrite()
                let url = folderURL.appendingPathComponent(name)
                descriptor = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
                try saveCheck(descriptor >= 0, "The provider could not create the reviewed target.")
                // The file's identity is durable in the journal before any byte is written. If the
                // receipt is lost, recovery must not conclude that this app made the file.
                var info = stat()
                guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size == 0 else {
                    close(descriptor)
                    throw SaveSafetyError("Creation identity could not be verified. Recovery needs review.")
                }
                creationIdentity = (info.st_dev, info.st_ino)
                do {
                    try created(CreationEvidence(path: path, name: name, device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino)))
                } catch {
                    close(descriptor)
                    throw error
                }
                cachedFiles[path] = url
                cachedAllowed.insert(path)
            }
            defer { close(descriptor) }
            try beforeWrite()
            var info = stat()
            try saveCheck(fstat(descriptor, &info) == 0)
            if let creationIdentity {
                try saveCheck(creationIdentity == (info.st_dev, info.st_ino), "The created object changed before writing. Recovery needs review.")
            }
            // The hash comes from the same open file that is about to be replaced.
            let current = try Self.readAll(descriptor, check: beforeWrite)
            try saveCheck(existing == nil ? current.isEmpty : SHA256.hex(current) == expected,
                          "The open target changed at the write boundary. No bytes were replaced.")
            try beforeWrite()
            try saveCheck(lseek(descriptor, 0, SEEK_SET) == 0 && ftruncate(descriptor, 0) == 0, "The provider cannot replace this target.")
            try bytes.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    try beforeWrite()
                    let count = Darwin.write(descriptor, raw.baseAddress! + offset, min(65536, raw.count - offset))
                    try saveCheck(count > 0)
                    offset += count
                }
            }
            try saveCheck(fsync(descriptor) == 0)
        }
    }

    func removeCreated(_ path: String, evidence: CreationEvidence, expected: String) throws {
        try beforeWrite()
        guard let url = try target(path) else { throw SaveSafetyError("The created target disappeared. Review recovery again.") }
        try saveCheck(evidence.path == path && evidence.name == url.lastPathComponent,
                      "Creation identity changed. The source was preserved; recovery remains unresolved.")
        try scoped(Self.prefix(path)) { _ in
            let descriptor = open(url.path, O_RDWR | O_NOFOLLOW)
            try saveCheck(descriptor >= 0, "Creation identity cannot be checked. The source was preserved.")
            defer { close(descriptor) }
            var info = stat()
            try saveCheck(fstat(descriptor, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
                          && UInt64(UInt32(bitPattern: info.st_dev)) == evidence.device && UInt64(info.st_ino) == evidence.inode,
                          "This is not the created file. The source was preserved; recovery remains unresolved.")
            try saveCheck(SHA256.hex(try Self.readAll(descriptor, check: beforeWrite)) == expected, "The recovery target changed.")
            try beforeWrite()
            try saveCheck(unlink(url.path) == 0, "The provider could not remove the verified created target.")
            cachedFiles[path] = nil
        }
    }

    func remove(_ path: String) throws { throw SaveSafetyError("The provider could not remove the recovery target.") }
}

/// Android's `VerifiedGamePackage.kt`.
nonisolated enum GamePackage {
    /// The identity from the catalog's own metadata, which the download already verified.
    static func declared(_ files: [MediaFile]) throws -> String {
        try saveCheck(!files.isEmpty && files.allSatisfy { $0.order >= 0 && !$0.role.trimmingCharacters(in: .whitespaces).isEmpty
            && SaveHash.isHex64($0.sha256.lowercased()) && $0.size >= 0 && SaveMappings.isSafe($0.relativePath) })
        try saveCheck(Set(files.map(\.relativePath)).count == files.count)
        return ContentIdentity.v1(files.map { .init(role: $0.role, ordinal: $0.order, path: $0.relativePath, size: $0.size, sha256: $0.sha256.lowercased()) })
    }

    /// Reads every file of the package again. A CUE sheet's references are checked too, so a
    /// catalog entry that lacks a track fails closed.
    static func verified(_ files: [MediaFile], read: (MediaFile) throws -> Data?) throws -> String {
        try saveCheck(!files.isEmpty)
        try saveCheck(Set(files.map(\.relativePath)).count == files.count)
        let paths = Set(files.map(\.relativePath))
        var parts: [ContentIdentity.Part] = []
        for file in files {
            try Task.checkCancellation()
            try saveCheck(SaveMappings.isSafe(file.relativePath) && file.size >= 0 && file.order >= 0 && !file.role.trimmingCharacters(in: .whitespaces).isEmpty)
            let isCue = file.relativePath.lowercased().hasSuffix(".cue") || file.name.lowercased().hasSuffix(".cue")
            if isCue { try saveCheck(file.size <= 1 << 20, "The CUE descriptor is too large to verify safely.") }
            guard let data = try read(file) else { throw SaveSafetyError("A downloaded game file is unavailable.") }
            try saveCheck(Int64(data.count) <= file.size, "A downloaded game file changed size.")
            let hash = SHA256.hex(data)
            try saveCheck(Int64(data.count) == file.size && hash == file.sha256.lowercased(), "A downloaded game file changed. No save was captured.")
            if isCue { try checkCue(data, file: file, paths: paths) }
            parts.append(.init(role: file.role, ordinal: file.order, path: file.relativePath, size: Int64(data.count), sha256: hash))
        }
        return ContentIdentity.v1(parts)
    }

    private static func checkCue(_ data: Data, file: MediaFile, paths: Set<String>) throws {
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { $0.wholeMatch(of: /\s*(?i:FILE)(\s.*)?/) != nil }
        try saveCheck(!lines.isEmpty, "The CUE has no verified payload references.")
        var references: [String] = []
        for line in lines {
            guard let match = line.prefixMatch(of: /\s*(?i:FILE)\s+"([^"]+)"/) else {
                throw SaveSafetyError("An unsupported CUE reference needs review before save capture.")
            }
            let name = String(match.1).replacingOccurrences(of: "\\", with: "/")
            let clean = normalize(name)
            try saveCheck(!name.hasPrefix("/") && clean != ".." && !clean.hasPrefix("../") && SaveMappings.isSafe(clean), "The CUE has an unsafe payload reference.")
            let parent = file.relativePath.lastIndex(of: "/").map { String(file.relativePath[..<$0]) } ?? ""
            let path = parent.isEmpty ? clean : "\(parent)/\(clean)"
            try saveCheck(paths.contains(path) && !path.lowercased().hasSuffix(".cue"), "The complete CUE package is not downloaded (\(path) is missing).")
            references.append(path)
        }
        try saveCheck(Set(references).count == references.count, "The CUE has duplicate payload references.")
    }

    /// Java's `Paths.get(name).normalize()` for a relative path.
    private static func normalize(_ name: String) -> String {
        var parts: [Substring] = []
        for part in name.split(separator: "/") where part != "." {
            if part == "..", let last = parts.last, last != ".." { parts.removeLast() } else { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }
}
