import Compression
import Foundation
import zlib

/// Minimal read-only ZIP reader for EPUB packages and downloaded comics. Entries are inflated on
/// demand; nothing is extracted to disk. It reads ZIP64 archives: more than 65,535 entries, or sizes
/// and offsets past 4 GiB.
nonisolated final class ZipArchive: @unchecked Sendable {
    nonisolated struct Entry: Sendable {
        let path: String
        let method: UInt16
        let compressedSize: Int
        let size: Int
        let localHeaderOffset: Int
        var crc32: UInt32 = 0
    }

    nonisolated enum ZipError: LocalizedError {
        case malformed, unsupported(UInt16), missing(String), tooLarge

        var errorDescription: String? {
            switch self {
            case .malformed: "The book archive is damaged."
            case .unsupported(let m): "The book uses an unsupported compression method (\(m))."
            case .missing(let p): "The book is missing \(p)."
            case .tooLarge: "A file inside the book is too large."
            }
        }
    }

    /// What the central directory holds, beyond the entries by name.
    nonisolated struct Directory: Sendable {
        var entries: [String: Entry] = [:]
        /// Every record of the directory, directories and repeats included.
        var count = 0
        /// The UTF-8 bytes of every entry name, added up, and the longest one.
        var nameBytes = 0
        var longestNameBytes = 0
        /// A name the directory lists twice, if any. The later record is the one `entries` keeps.
        var duplicate: String?
    }

    private let data: Data
    let entries: [String: Entry]
    let directory: Directory
    private static let maxEntrySize = 256 << 20

    init(url: URL) throws {
        data = try Data(contentsOf: url, options: .mappedIfSafe)
        directory = try Self.readDirectory(data)
        entries = directory.entries
    }

    init(data: Data) throws {
        self.data = data
        directory = try Self.readDirectory(data)
        entries = directory.entries
    }

    func contains(_ path: String) -> Bool { entries[path] != nil }

    /// The entry's bytes. With `verify` they are also checked against the CRC-32 the archive records.
    func read(_ path: String, verify: Bool = false) throws -> Data {
        guard let entry = entries[path] else { throw ZipError.missing(path) }
        guard entry.size <= Self.maxEntrySize else { throw ZipError.tooLarge }
        let local = entry.localHeaderOffset
        guard data.u32(at: local) == 0x04034b50 else { throw ZipError.malformed }
        let start = local + 30 + Int(data.u16(at: local + 26)) + Int(data.u16(at: local + 28))
        guard entry.compressedSize >= 0, start + entry.compressedSize <= data.count else { throw ZipError.malformed }
        let compressed = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + entry.compressedSize))
        let result: Data
        switch entry.method {
        case 0:
            guard compressed.count == entry.size else { throw ZipError.malformed }
            result = compressed
        case 8:
            result = try Self.inflate(compressed, size: entry.size)
        default:
            throw ZipError.unsupported(entry.method)
        }
        if verify, Self.crc32(result) != entry.crc32 { throw ZipError.malformed }
        return result
    }

    static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { bytes in
            var crc = zlib.crc32(0, nil, 0)
            var offset = 0
            // zlib counts in 32 bits, so a long buffer goes in pieces.
            while offset < bytes.count {
                let step = min(bytes.count - offset, 1 << 30)
                crc = zlib.crc32(crc, bytes.bindMemory(to: UInt8.self).baseAddress! + offset, UInt32(step))
                offset += step
            }
            return UInt32(truncatingIfNeeded: crc)
        }
    }

    private static func inflate(_ input: Data, size: Int) throws -> Data {
        if size == 0 { return Data() }
        guard !input.isEmpty else { throw ZipError.malformed }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, input.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ZipError.malformed }
        return output
    }

    private static func readDirectory(_ data: Data) throws -> Directory {
        // The end-of-central-directory record sits within the last 64 KiB plus 22 bytes.
        let minEnd = max(0, data.count - 65_557)
        var eocd = data.count - 22
        while eocd >= minEnd, data.u32(at: eocd) != 0x06054b50 { eocd -= 1 }
        guard eocd >= minEnd else { throw ZipError.malformed }
        var count = Int(data.u16(at: eocd + 10))
        var offset = Int(data.u32(at: eocd + 16))
        // ZIP64: a field at its largest value means the real one is in the ZIP64 end record, which
        // the locator just before this record points at.
        if count == 0xFFFF || offset == 0xFFFF_FFFF || data.u32(at: eocd + 12) == 0xFFFF_FFFF {
            let locator = eocd - 20
            guard locator >= 0, data.u32(at: locator) == 0x07064b50, let end = data.u64(at: locator + 8),
                  data.u32(at: end) == 0x06064b50, let total = data.u64(at: end + 32), let start = data.u64(at: end + 48) else {
                throw ZipError.malformed
            }
            count = total
            offset = start
        }
        var directory = Directory()
        directory.count = count
        for _ in 0..<count {
            guard offset >= 0, offset + 46 <= data.count, data.u32(at: offset) == 0x02014b50 else { throw ZipError.malformed }
            let nameLength = Int(data.u16(at: offset + 28))
            let extraLength = Int(data.u16(at: offset + 30))
            let commentLength = Int(data.u16(at: offset + 32))
            guard offset + 46 + nameLength + extraLength <= data.count else { throw ZipError.malformed }
            let nameData = data.subdata(in: (data.startIndex + offset + 46)..<(data.startIndex + offset + 46 + nameLength))
            let name = String(decoding: nameData, as: UTF8.self)
            var compressedSize = Int(data.u32(at: offset + 20))
            var size = Int(data.u32(at: offset + 24))
            var localHeaderOffset = Int(data.u32(at: offset + 42))
            if compressedSize == 0xFFFF_FFFF || size == 0xFFFF_FFFF || localHeaderOffset == 0xFFFF_FFFF {
                // The ZIP64 extra field (id 1) holds, in this order, only the values that overflowed.
                var field = offset + 46 + nameLength
                let end = field + extraLength
                var found = false
                while field + 4 <= end {
                    let id = data.u16(at: field), length = Int(data.u16(at: field + 2))
                    guard field + 4 + length <= end else { throw ZipError.malformed }
                    if id == 0x0001 {
                        var cursor = field + 4
                        func next() throws -> Int {
                            guard cursor + 8 <= field + 4 + length, let value = data.u64(at: cursor) else { throw ZipError.malformed }
                            cursor += 8
                            return value
                        }
                        if size == 0xFFFF_FFFF { size = try next() }
                        if compressedSize == 0xFFFF_FFFF { compressedSize = try next() }
                        if localHeaderOffset == 0xFFFF_FFFF { localHeaderOffset = try next() }
                        found = true
                        break
                    }
                    field += 4 + length
                }
                guard found else { throw ZipError.malformed }
            }
            if directory.entries[name] != nil, directory.duplicate == nil { directory.duplicate = name }
            directory.nameBytes += nameLength
            directory.longestNameBytes = max(directory.longestNameBytes, nameLength)
            directory.entries[name] = Entry(path: name, method: data.u16(at: offset + 10), compressedSize: compressedSize, size: size,
                                            localHeaderOffset: localHeaderOffset, crc32: data.u32(at: offset + 16))
            offset += 46 + nameLength + extraLength + commentLength
        }
        return directory
    }
}

nonisolated private extension Data {
    func u16(at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        return UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }

    func u32(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        return UInt32(u16(at: offset)) | UInt32(u16(at: offset + 2)) << 16
    }

    /// A 64-bit field as an offset or a size, or nil when it is missing or too large to be either.
    func u64(at offset: Int) -> Int? {
        guard offset >= 0, offset + 8 <= count else { return nil }
        let value = UInt64(u32(at: offset)) | UInt64(u32(at: offset + 4)) << 32
        return value <= UInt64(Int.max) ? Int(value) : nil
    }
}
