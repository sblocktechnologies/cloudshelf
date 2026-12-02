import Foundation

/// One entry of the opened history, as Android's `RecentlyOpenedStore` keeps it. The title and
/// cover are copies from the time of the open, so a widget can draw an item that left the catalog.
nonisolated struct RecentlyOpenedItem: Equatable, Sendable {
    var id: String
    var title: String
    var coverUrl: String?
    /// Milliseconds since 1970.
    var openedAt: Int64
}

/// The history's rules, from `RecentlyOpenedStore.kt`. The history stays on the device.
nonisolated enum RecentlyOpened {
    static let historyLimit = 50
    static let untitled = "CloudShelf item"

    /// The opened item goes first. A known cover is kept when the new entry has none.
    static func update(_ existing: [RecentlyOpenedItem], opened: RecentlyOpenedItem) -> [RecentlyOpenedItem] {
        var resolved = opened
        if resolved.coverUrl == nil, let previous = existing.first(where: { $0.id == opened.id })?.coverUrl { resolved.coverUrl = previous }
        return newestFirst([resolved] + existing.filter { $0.id != opened.id })
    }

    static func encode(_ items: [RecentlyOpenedItem]) -> String {
        let array: [[String: Any]] = items.map { item in
            var object: [String: Any] = ["id": item.id, "title": item.title, "openedAt": item.openedAt]
            if let cover = item.coverUrl { object["coverUrl"] = cover }
            return object
        }
        return (try? JSONSerialization.data(withJSONObject: array)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    /// Bad JSON gives an empty list. An entry with a blank ID is skipped and a blank title replaced.
    static func decode(_ value: String?) -> [RecentlyOpenedItem] {
        guard let data = (value ?? "[]").data(using: .utf8), let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        var seen = Set<String>()
        var items: [RecentlyOpenedItem] = []
        for case let object as [String: Any] in array {
            guard let id = object["id"] as? String, !isBlank(id), seen.insert(id).inserted else { continue }
            let title = object["title"] as? String ?? ""
            let cover = object["coverUrl"] as? String
            items.append(RecentlyOpenedItem(id: id, title: isBlank(title) ? untitled : title,
                                            coverUrl: cover.flatMap { isBlank($0) ? nil : $0 },
                                            openedAt: (object["openedAt"] as? NSNumber)?.int64Value ?? 0))
        }
        return newestFirst(items)
    }

    /// A stable sort, as Kotlin's: entries opened at the same time keep their order.
    private static func newestFirst(_ items: [RecentlyOpenedItem]) -> [RecentlyOpenedItem] {
        Array(items.enumerated().sorted { ($0.element.openedAt, $1.offset) > ($1.element.openedAt, $0.offset) }.map(\.element).prefix(historyLimit))
    }

    private static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }
}
