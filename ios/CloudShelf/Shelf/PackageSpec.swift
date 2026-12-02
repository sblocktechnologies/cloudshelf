import Foundation

// Android's PackageRecord.kt, PhysicalPackageSpec.kt and CatalogPackageRecords.kt. Presentation
// only: never used to choose a file, an emulator or a launch path.

nonisolated enum PackageProvenance: Int, Sendable, Comparable {
    case verifiedEdition, verifiedFormat, estimated

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    init?(name: String?) {
        switch name {
        case "VERIFIED_EDITION": self = .verifiedEdition
        case "VERIFIED_FORMAT": self = .verifiedFormat
        case "ESTIMATED": self = .estimated
        default: return nil
        }
    }
}

nonisolated enum CollectionPresentation: String, Sendable {
    case retail = "RETAIL", customDigital = "CUSTOM_DIGITAL", unverified = "UNVERIFIED", notebook = "NOTEBOOK"
}

nonisolated enum PackageMaterial: String, Sendable {
    case paper = "PAPER", carton = "CARTON", plastic = "PLASTIC", clearPlastic = "CLEAR_PLASTIC", collection = "COLLECTION"
}

/// Normalized bounds of a panel on a face, 0 to 1 from the top left.
nonisolated struct PackagePanel: Hashable, Sendable {
    var left = 0.0
    var top = 0.0
    var right = 1.0
    var bottom = 1.0

    static let full = PackagePanel()

    var width: Double { right - left }
    var height: Double { bottom - top }

    var isValid: Bool {
        [left, top, right, bottom].allSatisfy(\.isFinite) && left >= 0 && top >= 0 && right <= 1 && bottom <= 1
            && right > left && bottom > top
    }
}

nonisolated struct PackageRecord: Hashable, Sendable {
    var editionIdentity: String
    var format: String
    var widthMm: Double
    var heightMm: Double
    var depthMm: Double
    var material: PackageMaterial
    var provenance: PackageProvenance
    var source: String
    var region: String?
    var presentation: CollectionPresentation = .unverified
    var front = PackagePanel.full
    var spine = PackagePanel.full
    var back = PackagePanel.full

    /// Android's `require` checks: a record that fails them is not used.
    var isValid: Bool {
        !editionIdentity.trimmingCharacters(in: .whitespaces).isEmpty && !source.trimmingCharacters(in: .whitespaces).isEmpty
            && [widthMm, heightMm, depthMm].allSatisfy { $0.isFinite && $0 > 0 }
            && front.isValid && spine.isValid && back.isValid
    }
}

nonisolated enum PhysicalPackageKind: String, Sendable, CaseIterable {
    case boundBook = "BOUND_BOOK", comicBook = "COMIC_BOOK", notebookBound = "NOTEBOOK_BOUND", notebookSpiral = "NOTEBOOK_SPIRAL"
    case movieKeepCase = "MOVIE_KEEP_CASE", blurayBoxSet = "BLURAY_BOX_SET"
    case gameKeepCase = "GAME_KEEP_CASE", ndsKeepCase = "NDS_KEEP_CASE", ndsPokewalkerCarton = "NDS_POKEWALKER_CARTON"
    case ps2KeepCase = "PS2_KEEP_CASE", ps1JewelCase = "PS1_JEWEL_CASE", cdJewelCase = "CD_JEWEL_CASE"
    case gbaCarton = "GBA_CARTON", gbCarton = "GB_CARTON", gbcCarton = "GBC_CARTON", snesCarton = "SNES_CARTON", sfcCarton = "SFC_CARTON"
    case collectionSleeve = "COLLECTION_SLEEVE", generic = "GENERIC"

    var isPrint: Bool { [.boundBook, .comicBook, .notebookBound, .notebookSpiral].contains(self) }
    var isCarton: Bool {
        [.ndsPokewalkerCarton, .gbaCarton, .gbCarton, .gbcCarton, .snesCarton, .sfcCarton, .blurayBoxSet].contains(self)
    }
    var isJewelCase: Bool { self == .ps1JewelCase || self == .cdJewelCase }
    var isKeepCase: Bool { [.movieKeepCase, .gameKeepCase, .ndsKeepCase, .ps2KeepCase].contains(self) }
}

/// One closed solid and one panel contract in every view.
nonisolated struct PhysicalPackageSpec: Hashable, Sendable {
    var formatKind: PhysicalPackageKind
    var record: PackageRecord
    var coverColor: String?
    var coverStyle: String?
    var bindingStyle: String?

    /// The material can change how the object is built. It never changes the declared size.
    var kind: PhysicalPackageKind {
        switch record.material {
        case .paper: formatKind.isPrint ? formatKind : .boundBook
        case .carton: formatKind.isCarton ? formatKind : .gbaCarton
        case .clearPlastic: formatKind.isJewelCase ? formatKind : .cdJewelCase
        case .collection: .collectionSleeve
        case .plastic: formatKind.isKeepCase ? formatKind : .generic
        }
    }

    var faceRatio: Double { record.widthMm / record.heightMm }
    var depthRatio: Double { record.depthMm / record.heightMm }
    var frontArtworkInset: Double { record.front.left }
}

nonisolated enum PackageSpecs {
    private static let legacySource = "Legacy format proportions with nominal height; physical dimensions not measured"

    /// The server's record if it is for this edition, or the local registry's, whichever has the
    /// stronger provenance (the server's wins a tie). With neither, the per-format estimate.
    static func spec(for item: ShelfItem) -> PhysicalPackageSpec {
        let supplied = item.packageRecord.flatMap { $0.editionIdentity == item.editionIdentity && $0.isValid ? $0 : nil }
        var record = supplied
        if let local = catalogRecord(item), record == nil || local.provenance < record!.provenance { record = local }
        let chosen = record ?? estimate(item)
        let kind = PhysicalPackageKind(rawValue: chosen.format) ?? .generic
        var notebook: ShelfDetails.Notebook?
        if case .notebook(let n) = item.details { notebook = n }
        return PhysicalPackageSpec(formatKind: kind, record: chosen, coverColor: notebook?.coverColor,
                                   coverStyle: notebook?.coverStyle, bindingStyle: notebook?.bindingStyle)
    }

    static func record(_ item: ShelfItem, _ kind: PhysicalPackageKind, height: Double, ratio: Double, depth: Double,
                       source: String = legacySource, provenance: PackageProvenance = .estimated, region: String? = nil,
                       presentation: CollectionPresentation = .retail) -> PackageRecord {
        let material: PackageMaterial =
            kind.isPrint ? .paper : kind.isCarton ? .carton : kind.isJewelCase ? .clearPlastic
            : kind == .collectionSleeve ? .collection : .plastic
        let front: PackagePanel =
            kind == .collectionSleeve ? PackagePanel(left: 0.03, top: 0.03, right: 0.97, bottom: 0.75)
            : kind.isJewelCase ? PackagePanel(left: 0.145, top: 0.02, right: 0.99, bottom: 0.98)
            : kind == .notebookSpiral ? PackagePanel(left: 0.07, top: 0.012, right: 0.988, bottom: 0.988)
            : .full
        return PackageRecord(editionIdentity: item.editionIdentity, format: kind.rawValue, widthMm: height * ratio,
                             heightMm: height, depthMm: depth, material: material, provenance: provenance, source: source,
                             region: region, presentation: presentation, front: front)
    }

    static func estimate(_ item: ShelfItem) -> PackageRecord {
        switch item.details {
        case .game(let d):
            switch d.platformId.lowercased() {
            case "ps2": return record(item, .ps2KeepCase, height: 190, ratio: 0.711, depth: 14.06)
            case "psx": return record(item, .ps1JewelCase, height: 125, ratio: 1.13, depth: 9.75)
            case "gba": return record(item, .gbaCarton, height: 100, ratio: 1.59, depth: 23)
            case "nds": return record(item, .ndsKeepCase, height: 124, ratio: 1.09, depth: 14.26)
            case "gb": return record(item, .gbCarton, height: 125, ratio: 0.79, depth: 22.5)
            case "gbc": return record(item, .gbcCarton, height: 125, ratio: 0.79, depth: 22.5)
            case "snes": return record(item, .snesCarton, height: 125, ratio: 1.38, depth: 31.875)
            case "sfc": return record(item, .sfcCarton, height: 190, ratio: 105.0 / 190.0, depth: 28)
            default: return record(item, .gameKeepCase, height: 190, ratio: 0.72, depth: 15.2)
            }
        case .comic(let d):
            let pages = Double(min(max(d.pageCount ?? 180, 80), 500))
            return record(item, .comicBook, height: 210, ratio: 0.66, depth: 210 * (0.055 + (pages - 80) / 420 * 0.07))
        case .book(let d):
            return record(item, .boundBook, height: 210, ratio: 0.67, depth: bookDepthMm(item, d))
        case .music:
            return record(item, .cdJewelCase, height: 125, ratio: 1.136, depth: 10.4,
                          source: "Standard jewel-case estimate; catalog package metadata may override it")
        case .notebook(let d):
            guard d.pageHeightMm > 0, d.pageWidthMm > 0 else { return collection(item, .unverified) }
            let pages = Double(min(max(d.pageCount, 1), 400))
            return record(item, d.bindingStyle == "spiral" ? .notebookSpiral : .notebookBound, height: d.pageHeightMm,
                          ratio: d.pageWidthMm / d.pageHeightMm, depth: d.pageHeightMm * (0.045 + pages / 400 * 0.105),
                          source: "Configured page size and binding; estimated binding thickness", presentation: .notebook)
        case .movie:
            return record(item, .movieKeepCase, height: 190, ratio: 0.675, depth: 13.3)
        case .anime:
            return record(item, .movieKeepCase, height: 190, ratio: 0.675, depth: 17.1)
        case .unknown:
            return collection(item, .unverified)
        }
    }

    static func collection(_ item: ShelfItem, _ presentation: CollectionPresentation) -> PackageRecord {
        record(item, .collectionSleeve, height: 125, ratio: 1, depth: 10.4,
               source: "Generated collection sleeve; not a claim of a physical retail edition", presentation: presentation)
    }

    /// Supplied spine art keeps the nominal 19.95 mm solid it was framed for. Without it, a book
    /// grows by about 0.058 mm per page around a 3 mm cover allowance.
    static func bookDepthMm(_ item: ShelfItem, _ book: ShelfDetails.Book) -> Double {
        guard let pages = book.pageCount, pages > 0, item.spineURL == nil else { return 19.95 }
        return 3 + Double(min(max(pages, 48), 1000)) * 0.058
    }

    /// Known editions, matched by identity and a file hash, never by title.
    static func catalogRecord(_ item: ShelfItem) -> PackageRecord? {
        let identity = item.editionIdentity
        let evidence = "Catalog artwork audit 2026-09-05; edition matched, nominal dimensions estimated"
        let fingerprint = Set(item.files.map(\.sha256))
        func matches(_ id: String, _ hash: String) -> Bool { identity == "games:\(id)" && fingerprint.contains(hash) }
        if matches("45f35e82758bbd520fa69fc6", "e912cb9bcd2a5f122deb1a660af15e4383d249d0a88ba8ed61f670832081d43a") {
            return record(item, .ndsPokewalkerCarton, height: 124, ratio: 1.09, depth: 124.0 * 171 / 640,
                          source: "\(evidence); printable spine panel 171 x 640 after removing scanned case gutter", region: "JP")
        }
        if matches("015dd2af4c12a5135a646351", "fdcc3c8c43813cf8731fc037d2a6d191bac75439c34b24ba1c27526e6acdc8a2") {
            return record(item, .gbcCarton, height: 125, ratio: 1, depth: 23.75, source: evidence, region: "US")
        }
        if matches("50b94948ba7e84f7211317dc", "80baf334496b7f3b32eeb89bdaa94aaa49fc60d9d437ea579d890fe7c49d0d96") {
            return record(item, .ps1JewelCase, height: 125, ratio: 1.13, depth: 125.0 * 68 / 1376,
                          source: "\(evidence); exact spine panel 68 x 1376", region: "JP")
        }
        if matches("b65c84f68ad084e081b6e10c", "4e443f9b03363900dda6fa308229a3b14631b0fedd14f1c2e4cc1d5b3224db68") {
            return record(item, .ndsKeepCase, height: 124, ratio: 1.09, depth: 124.0 * 183 / 1359,
                          source: "\(evidence); spine panel 183 x 1359", region: "US")
        }
        if matches("dac7afc5904243aedd43c03c", "794e040b02c7591b59ad8843b51e7c619b88f87cddc6083a8e7a4027b96a2271") {
            return record(item, .sfcCarton, height: 190, ratio: 283.0 / 512, depth: 28,
                          source: "Japanese SHVC-ZL front, 283 x 512; portrait carton; nominal dimensions estimated", region: "JP")
        }
        if matches("4159a514924a87fb1e1a868c", "55a26a3d4b5669ab50e36804b2975fcf598427df7e07341542f075b505daab0b") {
            return record(item, .ndsKeepCase, height: 124, ratio: 1.09, depth: 124.0 * 64 / 508,
                          source: "\(evidence); printable spine panel 64 x 508 after removing scanned case gutter", region: "JP")
        }
        let comics = [
            "294bd5524371e4c45e340283": "686676e50cc0174d348120b7f8c94509c44894a1918e849775891596a8914684",
            "1947a5d320b3991b3f27fc2d": "1ad6495b59ba0b51e462e9153bd7b16ca1d817d398ecb441b8ba2831835b09f1",
            "4f11cd43cbfe2737c2954195": "dbaa1faf6737423ae68b4c9b8f3e0af8262aa4468676ac9bd65c01d875d8f826",
            "66111df1e51ec954f7532ed2": "fe7f244df83158a3b86bacb1fdd0d68cd558fe00da2628db1cef9dbbb7da3451",
            "3377eaa5092472de0ed53bae": "c4ee199d8b241625c7152cfe0a53dd3b268779b9c0771a3059a8bf72557bacef",
        ]
        if item.libraryId == "comics", let hash = comics[item.id], fingerprint.contains(hash) {
            return record(item, .comicBook, height: 210, ratio: 0.69, depth: 17.85,
                          source: "\(evidence); full front 3450 x 5000 and spine 425 x 5000; thickness not measured", region: "JP")
        }
        if case .music = item.details, identity == "music:8e46c05f0cc7bb944cd48657" {
            return record(item, .cdJewelCase, height: 125, ratio: 1.136, depth: 10.4,
                          source: "Standard CD case; catalog artwork matched to MusicBrainz release 156a7344-89e1-49fb-b3d3-9525c1ee5a5f",
                          provenance: .verifiedFormat, region: "US")
        }
        return nil
    }
}

/// Art placement rules from Android's PackageArtPlacement.kt.
nonisolated enum PackageArtPlacement {
    /// The whole source inside the target, one scale, no crop.
    static func fittedPanel(sourceRatio: Double, targetRatio: Double) -> PackagePanel {
        if sourceRatio > targetRatio {
            let inset = (1 - targetRatio / sourceRatio) / 2
            return PackagePanel(top: inset, bottom: 1 - inset)
        }
        let inset = (1 - sourceRatio / targetRatio) / 2
        return PackagePanel(left: inset, right: 1 - inset)
    }

    /// The part of the source that fills the target, cropped about the centre with one scale.
    static func croppedSource(sourceRatio: Double, targetRatio: Double) -> PackagePanel {
        if sourceRatio > targetRatio {
            let inset = (1 - targetRatio / sourceRatio) / 2
            return PackagePanel(left: inset, right: 1 - inset)
        }
        let inset = (1 - sourceRatio / targetRatio) / 2
        return PackagePanel(top: inset, bottom: 1 - inset)
    }

    /// A review signal only: the art's shape is more than 2 percent off the face's.
    static func geometryConflict(sourceRatio: Double, targetRatio: Double) -> Bool {
        abs(sourceRatio / targetRatio - 1) > 0.02
    }

    static let generatedLabelBackground: UInt32 = 0xFF17_2629
    static let generatedLabelForeground: UInt32 = 0xFFFF_FFFF
}
