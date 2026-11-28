import CryptoKit
import Foundation

// Game save primitives shared with Android's feature/sync. Names, slots and identities must
// stay byte-for-byte compatible so a record made on either device means the same thing.

nonisolated enum ContentIdentity {
    nonisolated struct Part: Hashable, Sendable {
        let role: String
        let ordinal: Int
        let path: String
        let size: Int64
        let sha256: String
    }

    /// Version 1: every launch-package file, sorted by ordinal then UTF-8 path bytes.
    /// Strings carry a big-endian 32-bit byte length; integers are big-endian.
    static func v1(_ parts: [Part]) -> String {
        let sorted = parts.sorted {
            $0.ordinal != $1.ordinal ? $0.ordinal < $1.ordinal : Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8))
        }
        var body = Data()
        func field(_ text: String) {
            let bytes = Data(text.utf8)
            withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { body.append(contentsOf: $0) }
            body.append(bytes)
        }
        field("cloudshelf-content-v1")
        for part in sorted {
            field(part.role)
            withUnsafeBytes(of: Int32(part.ordinal).bigEndian) { body.append(contentsOf: $0) }
            field(part.path)
            withUnsafeBytes(of: part.size.bigEndian) { body.append(contentsOf: $0) }
            field(part.sha256)
        }
        return SHA256.hex(body)
    }

    /// The identity of a catalog game package, from the download-verified catalog metadata.
    static func of(_ item: MediaItem) -> String {
        v1(item.files.map { Part(role: $0.role, ordinal: $0.order, path: $0.relativePath, size: $0.size, sha256: $0.sha256.lowercased()) })
    }
}

nonisolated enum SaveRole: String, Codable, Sendable {
    case state, battery, memoryCard = "memory-card", rtc, thumbnail

    /// Battery, card and clock data move between devices on an explicit choice. States do not,
    /// unless the producing emulator build is the same.
    var isPortable: Bool { self == .battery || self == .memoryCard || self == .rtc }
}

nonisolated struct SaveMapping: Hashable, Sendable {
    let path: String
    let slot: String
    let role: SaveRole
    var statePath: String?
}

nonisolated enum SaveMappings {
    /// Same rule as the server and Android: a logical path, never an absolute or ambiguous one.
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path.count <= 512 else { return false }
        if path.unicodeScalars.contains(where: { "\\:\u{0}<>\"|?*".unicodeScalars.contains($0) || $0.value < 32 || $0.value == 127 }) { return false }
        for part in path.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." || part == ".." || part.trimmingCharacters(in: .whitespaces) != part || part.hasSuffix(".") { return false }
            let stem = part.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map { String($0).uppercased() } ?? ""
            if ["CON", "PRN", "AUX", "NUL"].contains(stem) { return false }
            if stem.count == 4, stem.hasPrefix("COM") || stem.hasPrefix("LPT"), stem.last!.isNumber { return false }
        }
        return true
    }

    /// First 16 hex digits of SHA-256(basename): keeps slots of different basenames apart.
    static func namespace(_ basename: String) -> String {
        String(SHA256.hex(Data(basename.utf8)).prefix(16))
    }

    /// Android's conservative discovery: only known RetroArch suffixes of this exact basename.
    static func discover(paths: [String], folder: String, basename: String) -> [SaveMapping] {
        let prefix = "\(folder)/\(basename)"
        var result: [SaveMapping] = []
        for path in paths where path.hasPrefix(prefix) && isSafe(path) {
            let suffix = String(path.dropFirst(prefix.count))
            switch suffix {
            case ".state.auto": result.append(SaveMapping(path: path, slot: "auto", role: .state))
            case ".state": result.append(SaveMapping(path: path, slot: "manual", role: .state))
            case ".srm", ".sav": result.append(SaveMapping(path: path, slot: "battery-\(suffix.dropFirst())", role: .battery))
            case ".rtc": result.append(SaveMapping(path: path, slot: "rtc", role: .rtc))
            default:
                if suffix.hasPrefix(".state"), !suffix.dropFirst(6).isEmpty, suffix.dropFirst(6).allSatisfy(\.isASCIIDigit) {
                    result.append(SaveMapping(path: path, slot: "number-\(suffix.dropFirst(6))", role: .state))
                }
            }
        }
        for state in result where state.role == .state && paths.contains(state.path + ".png") {
            result.append(SaveMapping(path: state.path + ".png", slot: state.slot, role: .thumbnail, statePath: state.path))
        }
        return result.sorted { $0.path < $1.path }
    }

    /// The game's mappings as Android names them: states from the state folder, battery and clock
    /// from the save folder, slots namespaced by basename, and PlayStation `.srm` as a memory card.
    static func gameMappings(stateFiles: [String], saveFiles: [String], basename: String, platform: String?) -> [SaveMapping] {
        let states = discover(paths: stateFiles.map { "states/\($0)" }, folder: "states", basename: basename)
            .filter { $0.role == .state || $0.role == .thumbnail }
        let saves = discover(paths: saveFiles.map { "saves/\($0)" }, folder: "saves", basename: basename)
            .filter { $0.role == .battery || $0.role == .rtc }
        let namespace = namespace(basename)
        return (states + saves).map { mapping in
            let role: SaveRole = platform == "psx" && mapping.role == .battery && mapping.path.hasSuffix(".srm") ? .memoryCard : mapping.role
            return SaveMapping(path: mapping.path, slot: "\(namespace)-\(mapping.slot)", role: role, statePath: mapping.statePath)
        }
        .sorted { $0.path < $1.path }
    }
}

extension Character {
    nonisolated var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

/// The emulator build that produced a save. "unknown" metadata never authorizes a state restore.
nonisolated struct SaveCompatibility: Codable, Hashable, Sendable {
    var platform: String
    var disc: String
    var package: String
    var packageVersion: String
    var core: String
    var coreVersion: String
    var coreBuild: String
    var architecture: String

    static func unverified(platform: String) -> SaveCompatibility {
        SaveCompatibility(platform: platform, disc: "unverified-import", package: "unknown", packageVersion: "unknown",
                          core: "unknown", coreVersion: "unknown", coreBuild: "unknown", architecture: "unknown")
    }

    /// The exact same, fully known emulator, as Android's `verifiedFor`. `coreBuild` is left out: it
    /// carries the libretro version label (older records repeat the core hash there), and
    /// `coreVersion` already pins the exact binary.
    func verified(for other: SaveCompatibility) -> Bool {
        exactFields == other.exactFields && exactFields.allSatisfy(Self.known)
    }

    private var exactFields: [String] { [platform, disc, package, packageVersion, core, coreVersion, architecture] }

    static func known(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespaces).isEmpty && !["unknown", "unverified-import", "null"].contains(value.lowercased())
    }

    /// The core without its platform suffix: `mgba_libretro_android.so` and `mgba_libretro.dylib` are both `mgba`.
    var coreName: String? { Self.normalizedCoreName(core) }

    /// The libretro version label recorded in `coreBuild`, or nil when unknown.
    var versionLabel: String? {
        coreBuild.hasPrefix(Self.versionPrefix) && coreBuild.count > Self.versionPrefix.count ? coreBuild : nil
    }

    /// Same platform, core and core version on any device or operating system.
    func sameCoreRelease(_ other: SaveCompatibility) -> Bool {
        platform.lowercased() == other.platform.lowercased() && coreName != nil && coreName == other.coreName
            && versionLabel != nil && versionLabel == other.versionLabel
    }

    /// Save states depend on the emulator, so one restores only into the exact same build or the
    /// same core and version. Battery, memory card and clock files restore from any device.
    func stateRestorable(into local: SaveCompatibility) -> Bool {
        verified(for: local) || sameCoreRelease(local)
    }

    /// "mgba version 0.11-212-7a12d6d", as Android's `saveCoreDescription`.
    var coreDescription: String {
        let version = versionLabel.map { "version \($0.dropFirst(Self.versionPrefix.count))" } ?? "of an unknown version"
        return "\(coreName ?? "an unknown core") \(version)"
    }

    static let versionPrefix = "libretro-versions:"

    static func normalizedCoreName(_ core: String) -> String? {
        let name = (core as NSString).lastPathComponent.lowercased()
        guard known(name) else { return nil }
        let suffixes = ["_libretro_android.so", "_libretro.dylib", "_libretro.so", "_libretro.dll", ".so", ".dylib", ".dll"]
        let stem = suffixes.first(where: name.hasSuffix).map { String(name.dropLast($0.count)) } ?? name
        return stem.isEmpty ? nil : stem
    }

    /// A core's version label, byte for byte the same rule as Android's `libretroVersionLabel`: every
    /// version-like printable string (runs of 4 to 64 bytes in 0x21...0x7E), sorted by byte value and
    /// joined with commas, or its SHA-256 when long. Builds of the same core source give the same label
    /// on both platforms (mGBA: `0.11-212-7a12d6d`, Snes9x: `1.63,44.1`).
    static func libretroVersionLabel(_ binary: Data) -> String {
        var found = Set<String>()
        var start: Int?
        binary.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for index in 0...bytes.count {
                if index < bytes.count, (0x21...0x7e).contains(bytes[index]) {
                    if start == nil { start = index }
                    continue
                }
                if let begin = start {
                    let length = index - begin
                    if (4...64).contains(length) {
                        let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[begin..<index]), as: UTF8.self)
                        if text.wholeMatch(of: versionPattern) != nil { found.insert(text) }
                    }
                    start = nil
                }
            }
        }
        guard !found.isEmpty else { return "unknown" }
        let joined = found.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }.joined(separator: ",")
        if versionPrefix.count + joined.count <= 200 { return versionPrefix + joined }
        return versionPrefix + "sha256-" + SHA256.hex(Data(joined.utf8))
    }

    nonisolated(unsafe) private static let versionPattern = /v?(0|[1-9][0-9]*)\.[0-9]+([.+\-][0-9A-Za-z]+)*/
}

/// Where RetroArch for macOS keeps this game's saves, read from its own configuration.
nonisolated struct RetroArchSaveFolders: Equatable, Sendable {
    let states: URL
    let saves: URL

    nonisolated struct Environment: Sendable {
        /// `~/Library/Application Support/RetroArch`
        var supportDirectory: URL
        var configFile: URL

        static var standard: Environment {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("RetroArch", isDirectory: true)
            return Environment(supportDirectory: support, configFile: support.appendingPathComponent("config/retroarch.cfg"))
        }
    }

    static func parseConfig(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
            var value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 { value = String(value.dropFirst().dropLast()) }
            values[key] = value
        }
        return values
    }

    /// Follows RetroArch's redirect rules: an explicit directory or the platform default,
    /// optionally the content folder, then a content-folder subfolder, then a core subfolder.
    /// An existing core folder is matched the way Android matches it (letters and digits only).
    static func resolve(coreStem: String, contentDirectory: URL, environment: Environment = .standard) -> RetroArchSaveFolders {
        let config = (try? String(contentsOf: environment.configFile, encoding: .utf8)).map(parseConfig) ?? [:]
        func folder(directoryKey: String, defaultName: String, inContentKey: String, sortKey: String, sortByContentKey: String) -> URL {
            var base: URL
            if config[inContentKey] == "true" {
                base = contentDirectory
            } else if let value = config[directoryKey], !value.isEmpty, value != "default" {
                base = URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true)
            } else {
                base = environment.supportDirectory.appendingPathComponent(defaultName, isDirectory: true)
            }
            if config[sortByContentKey] == "true" {
                base = base.appendingPathComponent(contentDirectory.lastPathComponent, isDirectory: true)
            }
            if config[sortKey] == "true" {
                base = coreFolder(in: base, coreStem: coreStem)
                    ?? base.appendingPathComponent(libraryName(coreStem: coreStem, environment: environment), isDirectory: true)
            }
            return base
        }
        return RetroArchSaveFolders(
            states: folder(directoryKey: "savestate_directory", defaultName: "states", inContentKey: "savestates_in_content_dir",
                           sortKey: "sort_savestates_enable", sortByContentKey: "sort_savestates_by_content_enable"),
            saves: folder(directoryKey: "savefile_directory", defaultName: "saves", inContentKey: "savefiles_in_content_dir",
                          sortKey: "sort_savefiles_enable", sortByContentKey: "sort_savefiles_by_content_enable"))
    }

    /// `mgba_libretro.dylib` and `mgba_libretro_android.so` both name the `mgba` core folder.
    static func coreStem(_ core: String) -> String {
        let name = core.components(separatedBy: "_libretro").first ?? core
        return name.split(separator: ".").first.map(String.init) ?? name
    }

    /// RetroArch names a core folder after the core's library name, which its info file records.
    static func libraryName(coreStem: String, environment: Environment) -> String {
        let info = environment.supportDirectory.appendingPathComponent("info/\(coreStem)_libretro.info")
        if let text = try? String(contentsOf: info, encoding: .utf8), let name = parseConfig(text)["corename"],
           SaveMappings.isSafe(name), !name.contains("/") {
            return name
        }
        return coreStem
    }

    static func coreFolder(in parent: URL, coreStem: String) -> URL? {
        let wanted = normalized(coreStem)
        guard !wanted.isEmpty, let children = try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        return children.first { child in
            (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && normalized(child.lastPathComponent) == wanted
        }
    }

    private static func normalized(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)).lowercased()
    }
}

nonisolated struct CapturedSave: Hashable, Sendable {
    let mapping: SaveMapping
    let sha256: String
    let size: Int64
    var stateSha256: String?
}

nonisolated enum SaveCaptureError: LocalizedError {
    case changing, tooLarge(String), unreadable(String)

    var errorDescription: String? {
        switch self {
        case .changing: "The emulator was still writing its saves, so nothing was backed up."
        case .tooLarge(let path): "\(path) is larger than the 64 MB save limit."
        case .unreadable(let path): "\(path) could not be read."
        }
    }
}

/// Reads a game's mapped save files twice and accepts them only if nothing changed in between.
nonisolated struct SaveCapture: Sendable {
    let files: [CapturedSave]
    let bytes: [String: Data]

    var hashes: [String: String] { Dictionary(uniqueKeysWithValues: files.map { ($0.mapping.path, $0.sha256) }) }

    static let maxFileBytes = 64 << 20

    static func listing(_ folders: RetroArchSaveFolders) -> (states: [String], saves: [String]) {
        func names(_ url: URL) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .map(\.lastPathComponent)
        }
        return (names(folders.states), names(folders.saves))
    }

    static func url(for path: String, in folders: RetroArchSaveFolders) -> URL {
        let name = String(path.split(separator: "/", maxSplits: 1).last ?? "")
        return (path.hasPrefix("states/") ? folders.states : folders.saves).appendingPathComponent(name)
    }

    static func mappings(_ folders: RetroArchSaveFolders, basename: String, platform: String?) -> [SaveMapping] {
        let listed = listing(folders)
        return SaveMappings.gameMappings(stateFiles: listed.states, saveFiles: listed.saves, basename: basename, platform: platform)
    }

    /// `betweenPasses` runs after the first read; tests use it to simulate a concurrent write.
    static func stable(_ folders: RetroArchSaveFolders, basename: String, platform: String?,
                       betweenPasses: () -> Void = {}) throws -> SaveCapture {
        func read(_ mappings: [SaveMapping]) throws -> [String: Data] {
            var result: [String: Data] = [:]
            for mapping in mappings {
                let url = url(for: mapping.path, in: folders)
                guard let data = try? Data(contentsOf: url) else { throw SaveCaptureError.unreadable(mapping.path) }
                guard data.count <= maxFileBytes else { throw SaveCaptureError.tooLarge(mapping.path) }
                result[mapping.path] = data
            }
            return result
        }
        let before = mappings(folders, basename: basename, platform: platform)
        let first = try read(before)
        betweenPasses()
        let after = mappings(folders, basename: basename, platform: platform)
        let second = try read(after)
        guard before == after, first.mapValues(SHA256.hex) == second.mapValues(SHA256.hex) else { throw SaveCaptureError.changing }
        let hashes = first.mapValues(SHA256.hex)
        let files = before.map { mapping in
            CapturedSave(mapping: mapping, sha256: hashes[mapping.path]!, size: Int64(first[mapping.path]!.count),
                         stateSha256: mapping.statePath.flatMap { hashes[$0] })
        }
        return SaveCapture(files: files, bytes: first)
    }
}

/// Content-addressed identity of the RetroArch build that will run a game on this Mac.
nonisolated enum MacEmulatorIdentity {
    static var architecture: String {
        #if arch(arm64)
        "arm64-macos"
        #else
        "x86_64-macos"
        #endif
    }

    static func compatibility(platform: String, disc: String, appURL: URL?, coreURL: URL?) -> SaveCompatibility {
        var value = SaveCompatibility(platform: platform, disc: disc, package: "unknown", packageVersion: "unknown",
                                      core: coreURL?.lastPathComponent ?? "unknown", coreVersion: "unknown", coreBuild: "unknown",
                                      architecture: "unknown")
        guard let appURL, let coreURL,
              let bundle = Bundle(url: appURL), let identifier = bundle.bundleIdentifier, let executable = bundle.executableURL,
              let app = try? Data(contentsOf: executable, options: .mappedIfSafe),
              let core = try? Data(contentsOf: coreURL, options: .mappedIfSafe) else { return value }
        let coreHash = SHA256.hex(core)
        value.package = identifier
        value.packageVersion = "executable-sha256:\(SHA256.hex(app))"
        value.coreVersion = "binary-sha256:\(coreHash)"
        // The cross-platform version label; coreVersion pins the exact binary.
        value.coreBuild = SaveCompatibility.libretroVersionLabel(core)
        value.architecture = architecture
        return value
    }
}
