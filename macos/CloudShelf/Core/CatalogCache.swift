import Foundation

/// The last good library list and catalogs, so the shelf and offline items work without a connection.
nonisolated enum CatalogCache {
    static var directory: URL { ServerConfig.directory.appendingPathComponent("catalog", isDirectory: true) }

    struct Snapshot: Sendable {
        let libraries: [Library]
        let catalogs: [String: LibraryCatalog]
    }

    static func save(_ snapshot: Snapshot, in directory: URL = directory) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        for catalog in snapshot.catalogs.values {
            try encoder.encode(catalog).write(to: directory.appendingPathComponent(fileName(catalog.library.id)), options: .atomic)
        }
        // The library list is written last, so a crash mid-save never points at a missing catalog.
        try encoder.encode(snapshot.libraries).write(to: directory.appendingPathComponent("libraries.json"), options: .atomic)
        let keep = Set(snapshot.libraries.map { fileName($0.id) } + ["libraries.json"])
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] where !keep.contains(name) {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    static func load(from directory: URL = directory) -> Snapshot? {
        let decoder = JSONDecoder()
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("libraries.json")),
              let libraries = try? decoder.decode([Library].self, from: data) else { return nil }
        var catalogs: [String: LibraryCatalog] = [:]
        for library in libraries {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName(library.id))),
                  let catalog = try? decoder.decode(LibraryCatalog.self, from: data) else { continue }
            catalogs[library.id] = catalog
        }
        return Snapshot(libraries: libraries, catalogs: catalogs)
    }

    /// Library IDs are opaque, so they are percent-encoded rather than trusted as file names.
    private static func fileName(_ libraryID: String) -> String {
        "library-" + (libraryID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "unknown") + ".json"
    }
}
