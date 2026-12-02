import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CloudShelf

/// Writes ZIP archives byte by byte, so the tests can make the ones no tool writes on demand: a
/// wrong CRC, a name listed twice, and ZIP64 records in a small file.
enum ZipBytes {
    struct File {
        var name: String
        var data: Data
        /// Written in place of the real CRC-32 when set.
        var crc: UInt32?
    }

    /// `zip64` writes every size, offset and count through the ZIP64 records, as an archive past
    /// 4 GiB or 65,535 entries has them.
    static func make(_ files: [File], zip64: Bool = false) -> Data {
        var body = Data(), central = Data()
        for file in files {
            let offset = body.count
            let crc = file.crc ?? ZipArchive.crc32(file.data)
            let size = UInt32(file.data.count)
            var local = Data()
            local.append(le32: 0x04034b50); local.append(le16: 20); local.append(le16: 0x0800); local.append(le16: 0); local.append(le16: 0); local.append(le16: 0x21)
            local.append(le32: crc); local.append(le32: size); local.append(le32: size)
            local.append(le16: UInt16(file.name.utf8.count)); local.append(le16: 0)
            body.append(local); body.append(Data(file.name.utf8)); body.append(file.data)

            var extra = Data()
            if zip64 {
                extra.append(le16: 0x0001); extra.append(le16: 24)
                extra.append(le64: UInt64(file.data.count)); extra.append(le64: UInt64(file.data.count)); extra.append(le64: UInt64(offset))
            }
            central.append(le32: 0x02014b50); central.append(le16: 45); central.append(le16: 45); central.append(le16: 0x0800); central.append(le16: 0)
            central.append(le16: 0); central.append(le16: 0x21); central.append(le32: crc)
            central.append(le32: zip64 ? 0xFFFF_FFFF : size); central.append(le32: zip64 ? 0xFFFF_FFFF : size)
            central.append(le16: UInt16(file.name.utf8.count)); central.append(le16: UInt16(extra.count)); central.append(le16: 0)
            central.append(le16: 0); central.append(le16: 0); central.append(le32: 0)
            central.append(le32: zip64 ? 0xFFFF_FFFF : UInt32(offset))
            central.append(Data(file.name.utf8)); central.append(extra)
        }
        var end = Data()
        if zip64 {
            let recordOffset = body.count + central.count
            end.append(le32: 0x06064b50); end.append(le64: 44); end.append(le16: 45); end.append(le16: 45); end.append(le32: 0); end.append(le32: 0)
            end.append(le64: UInt64(files.count)); end.append(le64: UInt64(files.count)); end.append(le64: UInt64(central.count)); end.append(le64: UInt64(body.count))
            end.append(le32: 0x07064b50); end.append(le32: 0); end.append(le64: UInt64(recordOffset)); end.append(le32: 1)
        }
        end.append(le32: 0x06054b50); end.append(le16: 0); end.append(le16: 0)
        end.append(le16: zip64 ? 0xFFFF : UInt16(files.count)); end.append(le16: zip64 ? 0xFFFF : UInt16(files.count))
        end.append(le32: zip64 ? 0xFFFF_FFFF : UInt32(central.count)); end.append(le32: zip64 ? 0xFFFF_FFFF : UInt32(body.count)); end.append(le16: 0)
        return body + central + end
    }
}

private extension Data {
    mutating func append(le16 value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le32 value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le64 value: UInt64) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}

@Suite struct ZipArchiveTests {
    @Test func crc32IsTheStandardOne() {
        #expect(ZipArchive.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(ZipArchive.crc32(Data()) == 0)
    }

    @Test func anEntryIsCheckedAgainstItsCRCWhenAsked() throws {
        let good = try ZipArchive(data: ZipBytes.make([.init(name: "a.txt", data: Data("hello".utf8))]))
        #expect(try good.read("a.txt", verify: true) == Data("hello".utf8))
        let bad = try ZipArchive(data: ZipBytes.make([.init(name: "a.txt", data: Data("hello".utf8), crc: 7)]))
        // An EPUB reads as before; only a caller that asks is refused.
        #expect(try bad.read("a.txt") == Data("hello".utf8))
        #expect(throws: ZipArchive.ZipError.self) { try bad.read("a.txt", verify: true) }
    }

    @Test func theDirectoryCountsEntriesNamesAndRepeats() throws {
        let archive = try ZipArchive(data: ZipBytes.make([
            .init(name: "one.png", data: Data([1])), .init(name: "two.png", data: Data([2])), .init(name: "one.png", data: Data([3])),
        ]))
        #expect(archive.directory.count == 3)
        #expect(archive.directory.duplicate == "one.png")
        #expect(archive.directory.nameBytes == 21)
        #expect(archive.directory.longestNameBytes == 7)
        #expect(archive.entries.count == 2)
        let plain = try ZipArchive(data: ZipBytes.make([.init(name: "one.png", data: Data([1]))]))
        #expect(plain.directory.duplicate == nil)
    }

    @Test func aZip64ArchiveOpens() throws {
        let files = (0..<3).map { ZipBytes.File(name: "page-\($0).png", data: Data(repeating: UInt8($0), count: 10 + $0)) }
        let archive = try ZipArchive(data: ZipBytes.make(files, zip64: true))
        #expect(archive.directory.count == 3)
        for file in files {
            #expect(archive.entries[file.name]?.size == file.data.count)
            #expect(try archive.read(file.name, verify: true) == file.data)
        }
    }

    @Test func aZip64ArchiveWithoutItsRecordsIsRefused() {
        var data = ZipBytes.make([.init(name: "a", data: Data([1]))], zip64: true)
        // Break the locator's signature: the 32-bit fields alone say nothing.
        let locator = data.count - 22 - 20
        data[locator] = 0
        #expect(throws: ZipArchive.ZipError.self) { try ZipArchive(data: data) }
    }
}

@Suite struct ReaderSharedFixTests {
    @Test func textEditionFailuresReadAsOnAndroid() {
        #expect(PDFTextEditionError(status: 404).errorDescription == "This PDF has no text to reflow.")
        #expect(PDFTextEditionError(status: 503).errorDescription == "The server cannot read PDF text yet.")
        #expect(PDFTextEditionError(status: 500).errorDescription == "Text view request failed with HTTP 500")
        #expect(PDFTextEditionError.tooLarge.errorDescription == "Text edition is too large")
        #expect(PDFTextEdition.maxBytes == 256 * 1024 * 1024)
    }

    @Test func aPDFIsKnownByItsMediaTypeInAnyCase() throws {
        let json = #"{"id":"f","role":"primary","order":0,"relativePath":"a.bin","name":"a.bin","mediaType":"Application/PDF","size":1,"sha256":"x","contentUrl":"https://shelf.example/a"}"#
        #expect(try JSONDecoder().decode(MediaFile.self, from: Data(json.utf8)).isPDF)
    }

    /// A narration package's pictures are files on this device.
    @Test func theImageLoaderReadsAFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("image-loader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("00000-abc.png")
        let context = CGContext(data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 4))
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))

        let loader = ImageLoader(client: APIClient(config: ServerConfig(baseURL: URL(string: "http://127.0.0.1:9")!, token: "t")))
        let image = try await loader.image(file, maxPixel: 100)
        #expect(image.size.width > 0 && image.size.width / image.size.height == 1.5)
    }
}
