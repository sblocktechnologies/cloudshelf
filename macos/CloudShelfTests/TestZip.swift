import Foundation

/// Builds the small archives the tests read. The Mac runs /usr/bin/zip, so entries are deflated as in
/// real books. iOS has no processes to run, so the same files are written as stored entries.
enum TestZip {
    /// Zips `paths` (files or folders, relative to `directory`) into `archive`.
    static func make(_ archive: URL, in directory: URL, paths: [String], flags: [String] = []) throws {
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = directory
        process.arguments = ["-q"] + flags + ["-r", archive.path] + paths
        try process.run()
        process.waitUntilExit()
        #else
        var names: [String] = []
        for path in paths {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(path).path, isDirectory: &isDirectory)
            if isDirectory.boolValue {
                let inside = try FileManager.default.subpathsOfDirectory(atPath: directory.appendingPathComponent(path).path).sorted()
                names += inside.map { "\(path)/\($0)" }.filter { name in
                    var dir: ObjCBool = false
                    FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path, isDirectory: &dir)
                    return !dir.boolValue
                }
            } else {
                names.append(path)
            }
        }
        var body = Data(), central = Data()
        for name in names {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            let offset = body.count
            // Version, flags (UTF-8 names), stored, time, date, CRC, sizes, name length, extra length.
            var fields = Data()
            fields.append(le16: 20); fields.append(le16: 0x0800); fields.append(le16: 0); fields.append(le16: 0); fields.append(le16: 0x21)
            fields.append(le32: crc32(data)); fields.append(le32: UInt32(data.count)); fields.append(le32: UInt32(data.count))
            fields.append(le16: UInt16(name.utf8.count)); fields.append(le16: 0)
            body.append(le32: 0x04034b50); body.append(fields); body.append(Data(name.utf8)); body.append(data)
            central.append(le32: 0x02014b50); central.append(le16: 20); central.append(fields)
            // Comment length, disk, internal and external attributes, local header offset.
            central.append(le16: 0); central.append(le16: 0); central.append(le16: 0); central.append(le32: 0); central.append(le32: UInt32(offset))
            central.append(Data(name.utf8))
        }
        var end = Data()
        end.append(le32: 0x06054b50); end.append(le16: 0); end.append(le16: 0)
        end.append(le16: UInt16(names.count)); end.append(le16: UInt16(names.count))
        end.append(le32: UInt32(central.count)); end.append(le32: UInt32(body.count)); end.append(le16: 0)
        try (body + central + end).write(to: archive)
        #endif
    }

    #if !os(macOS)
    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xedb8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }
    #endif
}

#if !os(macOS)
private extension Data {
    mutating func append(le16 value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le32 value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
#endif
