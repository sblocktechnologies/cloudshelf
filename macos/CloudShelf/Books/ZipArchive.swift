import Compression
import Foundation

/// Minimal read-only ZIP reader for EPUB packages. Entries are inflated on demand; nothing is extracted to disk.
nonisolated final class ZipArchive: @unchecked Sendable {
    nonisolated struct Entry: Sendable {
        let path: String
        let method: UInt16
        let compressedSize: Int
        let size: Int
        let localHeaderOffset: Int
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

    private let data: Data
    let entries: [String: Entry]
    private static let maxEntrySize = 256 << 20

    init(url: URL) throws {
        data = try Data(contentsOf: url, options: .mappedIfSafe)
        entries = try Self.readDirectory(data)
    }

    init(data: Data) throws {
        self.data = data
        entries = try Self.readDirectory(data)
    }

    func contains(_ path: String) -> Bool { entries[path] != nil }

    func read(_ path: String) throws -> Data {
        guard let entry = entries[path] else { throw ZipError.missing(path) }
        guard entry.size <= Self.maxEntrySize else { throw ZipError.tooLarge }
        let local = entry.localHeaderOffset
        guard data.u32(at: local) == 0x04034b50 else { throw ZipError.malformed }
        let start = local + 30 + Int(data.u16(at: local + 26)) + Int(data.u16(at: local + 28))
        guard start + entry.compressedSize <= data.count else { throw ZipError.malformed }
        let compressed = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + entry.compressedSize))
        switch entry.method {
        case 0:
            return compressed
        case 8:
            return try Self.inflate(compressed, size: entry.size)
        default:
            throw ZipError.unsupported(entry.method)
        }
    }

    private static func inflate(_ input: Data, size: Int) throws -> Data {
        if size == 0 { return Data() }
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

    private static func readDirectory(_ data: Data) throws -> [String: Entry] {
        // The end-of-central-directory record sits within the last 64 KiB plus 22 bytes.
        let minEnd = max(0, data.count - 65_557)
        var eocd = data.count - 22
        while eocd >= minEnd, data.u32(at: eocd) != 0x06054b50 { eocd -= 1 }
        guard eocd >= minEnd else { throw ZipError.malformed }
        let count = Int(data.u16(at: eocd + 10))
        var offset = Int(data.u32(at: eocd + 16))
        var entries: [String: Entry] = [:]
        for _ in 0..<count {
            guard offset + 46 <= data.count, data.u32(at: offset) == 0x02014b50 else { throw ZipError.malformed }
            let nameLength = Int(data.u16(at: offset + 28))
            let extraLength = Int(data.u16(at: offset + 30))
            let commentLength = Int(data.u16(at: offset + 32))
            guard offset + 46 + nameLength <= data.count else { throw ZipError.malformed }
            let nameData = data.subdata(in: (data.startIndex + offset + 46)..<(data.startIndex + offset + 46 + nameLength))
            let name = String(decoding: nameData, as: UTF8.self)
            entries[name] = Entry(path: name,
                                  method: data.u16(at: offset + 10),
                                  compressedSize: Int(data.u32(at: offset + 20)),
                                  size: Int(data.u32(at: offset + 24)),
                                  localHeaderOffset: Int(data.u32(at: offset + 42)))
            offset += 46 + nameLength + extraLength + commentLength
        }
        return entries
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
}
