import CryptoKit
import Foundation

// The private journal of the save engine, a port of Android's `SaveJournalFiles` (SaveSafety.kt).
// Every file here belongs to the app. Nothing in it is a catalog download or a shared cache.

/// A safety rule refused the step. The text is Android's and is shown to the player as is.
nonisolated struct SaveSafetyError: LocalizedError, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static let fallback = "Save access needs attention."
}

/// Android's `check` and `require`: stop with a message when a rule does not hold.
nonisolated func saveCheck(_ condition: @autoclosure () throws -> Bool,
                           _ message: @autoclosure () -> String = SaveSafetyError.fallback) throws {
    if try !condition() { throw SaveSafetyError(message()) }
}

nonisolated enum SaveHash {
    static func isHex64(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }

    /// A lower-case UUID in its canonical form, as `UUID.randomUUID().toString()` prints it.
    static func isCanonicalUUID(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString.lowercased() == value
    }

    static func newID() -> String { UUID().uuidString.lowercased() }
}

/// Writes are synced before they are published under their name. A JSON file is an envelope of
/// its payload text and the payload's SHA-256, so a damaged journal is seen and never trusted.
nonisolated final class SaveJournalFiles: Sendable {
    let directory: URL
    private let maxBytes: Int64

    init(_ directory: URL, maxBytes: Int64 = 1 << 30) throws {
        self.directory = directory
        self.maxBytes = maxBytes
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Android keeps this under `noBackupFilesDir`.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = directory
            try? folder.setResourceValues(values)
        } else {
            try saveCheck(isDirectory.boolValue)
        }
    }

    func file(_ name: String) throws -> URL {
        let allowed = name.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122) || scalar == "_" || scalar == "." || scalar == "-"
        }
        try saveCheck(!name.isEmpty && allowed && name != "." && name != "..")
        return directory.appendingPathComponent(name)
    }

    func names() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] }

    private func usedBytes() -> Int64 {
        names().reduce(0) { total, name in
            total + Int64((try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)[.size] as? Int) ?? 0)
        }
    }

    func write(_ name: String, _ data: Data) throws {
        let target = try file(name)
        try saveCheck(usedBytes() + Int64(data.count) <= maxBytes, "Private save storage is full. No saves were pruned.")
        let temp = directory.appendingPathComponent("pending-\(SaveHash.newID()).tmp")
        defer { try? FileManager.default.removeItem(at: temp) }
        let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        try saveCheck(descriptor >= 0)
        do {
            defer { close(descriptor) }
            try data.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let count = Darwin.write(descriptor, raw.baseAddress! + offset, raw.count - offset)
                    try saveCheck(count > 0)
                    offset += count
                }
            }
            try saveCheck(fsync(descriptor) == 0)
        }
        try saveCheck(rename(temp.path, target.path) == 0)
        // A directory that cannot be synced is a failure, not a durable acknowledgment.
        let folder = open(directory.path, O_RDONLY)
        try saveCheck(folder >= 0)
        defer { close(folder) }
        try saveCheck(fsync(folder) == 0)
    }

    /// True for anything at that name, a link included.
    func exists(_ name: String) -> Bool {
        guard let url = try? file(name) else { return false }
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// The file's bytes, or nil when nothing has that name. A link or a folder there is an error.
    func read(_ name: String, limit: Int = 64 << 20) throws -> Data? {
        let url = try file(name)
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw SaveSafetyError("Private save metadata cannot be read.")
        }
        try saveCheck((info.st_mode & S_IFMT) != S_IFLNK, "Private save metadata cannot be a symbolic link.")
        try saveCheck((info.st_mode & S_IFMT) == S_IFREG, "Private save metadata cannot be read.")
        try saveCheck(Int(info.st_size) <= limit, "Save exceeds the configured size limit. No saves were removed.")
        return try Data(contentsOf: url)
    }

    nonisolated private struct Envelope: Codable {
        let payload: String
        let sha256: String
    }

    func writeVerified<T: Encodable>(_ name: String, _ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = String(decoding: try encoder.encode(value), as: UTF8.self)
        let envelope = Envelope(payload: payload, sha256: SHA256.hex(Data(payload.utf8)))
        try write(name, try encoder.encode(envelope))
    }

    func verified<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T? {
        guard let data = try read(name, limit: 4 << 20) else { return nil }
        let envelope: Envelope
        do { envelope = try JSONDecoder().decode(Envelope.self, from: data) } catch {
            throw SaveSafetyError("Private save journal failed verification. Launch and restore remain blocked.")
        }
        try saveCheck(SHA256.hex(Data(envelope.payload.utf8)) == envelope.sha256,
                      "Private save journal failed verification. Launch and restore remain blocked.")
        do { return try JSONDecoder().decode(T.self, from: Data(envelope.payload.utf8)) } catch {
            throw SaveSafetyError("Private save journal failed verification. Launch and restore remain blocked.")
        }
    }

    /// Bytes of every regular file under a folder, for the storage caps.
    static func retainedBytes(under root: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }
}
