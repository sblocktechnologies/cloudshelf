import SwiftUI

/// The bar at the foot of every reader: the place and a slider through the whole book or document.
/// Dragging shows where the slider would land; the reader goes there on release, as on Android.
/// It runs the way the pages turn: right to left for manga and vertical Japanese.
struct ReaderPlaceBar: View {
    /// The current place, from 0.
    let value: Int
    /// The last place, from 0.
    let last: Int
    var rightToLeft = false
    var offline = false
    /// The page number shown for a place, such as "12 / 300" or "3–4 / 300".
    let label: (Int) -> String
    /// A short line before the number, such as the chapter, for a place.
    var caption: ((Int) -> String?)? = nil
    let onCommit: (Int) -> Void

    @State private var target: Double?
    @State private var editing = false

    var body: some View {
        let shown = target.map { Int($0.rounded()) } ?? value
        HStack(spacing: 14) {
            if offline {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.offline).help("Reading the copy on this \(Platform.device)")
            }
            if let caption, let text = caption(shown) {
                Text(text).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary).frame(maxWidth: 220, alignment: .leading)
            }
            Text(label(shown)).monospacedDigit().frame(minWidth: 70)
            if last > 0 {
                Slider(value: Binding(get: { target ?? Double(value) }, set: { newValue in
                    target = newValue
                    // A key press on the focused slider has no drag to finish: go at once.
                    if !editing { commit() }
                }), in: 0...Double(last)) { isEditing in
                    editing = isEditing
                    if !isEditing { commit() }
                }
                .scaleEffect(x: rightToLeft ? -1 : 1)
                .accessibilityLabel("Page slider")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.horizontal, 60)
        .padding(.vertical, 8)
        .frame(maxWidth: 760)
    }

    private func commit() {
        guard let target else { return }
        self.target = nil
        let page = min(max(Int(target.rounded()), 0), last)
        if page != value { onCommit(page) }
    }
}

/// Search results beside the page, as Preview lists them: grouped by where they are (a chapter, a PDF
/// page), each with the words around the match and the match marked. A click jumps to it.
struct ReaderSearchResults: View {
    let search: ReaderSearch
    /// Where a section is: "Chapter 3", "Page 12".
    let sectionTitle: (Int) -> String
    let onSelect: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(summary).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if search.searching { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
            ScrollViewReader { proxy in
                List(selection: Binding(get: { search.current }, set: { if let index = $0 { onSelect(index) } })) {
                    ForEach(groups, id: \.section) { group in
                        Section(sectionTitle(group.section)) {
                            ForEach(group.indices, id: \.self) { index in
                                Text(Self.marked(search.hits[index].snippet, query: search.lastQuery))
                                    .font(.callout)
                                    .lineLimit(3)
                                    .tag(index)
                                    .id(index)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: search.current) { if let current = search.current { proxy.scrollTo(current) } }
            }
        }
        .frame(minWidth: 240, idealWidth: 300)
    }

    private var summary: String {
        if search.lastQuery.isEmpty { return "Type to search" }
        if search.hits.isEmpty { return search.searching ? "Searching" : "No matches" }
        let more = search.hits.count >= ReaderSearch.maxHits ? "+" : ""
        return "\(search.hits.count)\(more) \(search.hits.count == 1 ? "match" : "matches")"
    }

    private var groups: [(section: Int, indices: [Int])] {
        var result: [(section: Int, indices: [Int])] = []
        for (index, hit) in search.hits.enumerated() {
            if result.last?.section == hit.section { result[result.count - 1].indices.append(index) }
            else { result.append((hit.section, [index])) }
        }
        return result
    }

    /// The snippet with every match of the query in bold on a tinted ground.
    static func marked(_ snippet: String, query: String) -> AttributedString {
        var text = AttributedString(snippet)
        for range in SearchText.matchRanges(snippet, query) {
            let start = String.Index(utf16Offset: range.lowerBound, in: snippet)
            let end = String.Index(utf16Offset: range.upperBound, in: snippet)
            guard let lower = AttributedString.Index(start, within: text), let upper = AttributedString.Index(end, within: text) else { continue }
            text[lower..<upper].font = .callout.bold()
            text[lower..<upper].backgroundColor = Color.yellow.opacity(0.35)
        }
        return text
    }
}

/// One search over a book or a PDF: the query, the hits found so far, and the current one. The search
/// runs off the main thread, section by section (chapters or PDF pages), and lists hits as it finds them,
/// up to 500, as Android does.
@Observable
final class ReaderSearch {
    static let maxHits = 500

    var query = ""
    private(set) var hits: [ReaderSearchHit] = []
    var current: Int?
    private(set) var searching = false
    /// The query the hits are for.
    private(set) var lastQuery = ""
    var showsResults = false
    private var task: Task<Void, Never>?

    var isActive: Bool { !lastQuery.isEmpty }

    /// Searches `sections` sections with `find`, which returns one section's hits for a folded needle.
    func start(sections: Int, find: @escaping @Sendable (Int, [UInt16], Int) -> [ReaderSearchHit]) {
        task?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let needle = SearchText.foldQuery(text)
        hits = []
        current = nil
        lastQuery = SearchText.searchable(needle) ? text : ""
        guard !lastQuery.isEmpty else { searching = false; return }
        searching = true
        showsResults = true
        task = Task { [weak self] in
            var total = 0
            for section in 0..<sections {
                if Task.isCancelled { return }
                let limit = Self.maxHits - total
                let found = await Task.detached(priority: .userInitiated) { find(section, needle, limit) }.value
                if Task.isCancelled { return }
                guard !found.isEmpty else { continue }
                total += found.count
                self?.hits.append(contentsOf: found)
                if total >= Self.maxHits { break }
            }
            self?.searching = false
        }
    }

    func clear() {
        task?.cancel()
        query = ""
        lastQuery = ""
        hits = []
        current = nil
        searching = false
        showsResults = false
    }

    /// The next or previous hit, wrapping; the first (or last) when none is current yet.
    func step(_ delta: Int) -> Int? {
        guard !hits.isEmpty else { return nil }
        let next = current.map { (($0 + delta) % hits.count + hits.count) % hits.count } ?? (delta < 0 ? hits.count - 1 : 0)
        current = next
        return next
    }
}

/// The search field's count with previous and next (Command G, Shift-Command G), for the toolbar.
struct ReaderSearchControls: View {
    let search: ReaderSearch
    let onStep: (Int) -> Void

    var body: some View {
        if search.isActive {
            ControlGroup {
                Button { onStep(-1) } label: { Label("Previous Match", systemImage: "chevron.up") }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button { onStep(1) } label: { Label("Next Match", systemImage: "chevron.down") }
                    .keyboardShortcut("g")
            }
            .disabled(search.hits.isEmpty)
            Text(search.hits.isEmpty ? (search.searching ? "Searching" : "No matches")
                 : "\((search.current ?? -1) + 1) of \(search.hits.count)\(search.hits.count >= ReaderSearch.maxHits ? "+" : "")")
                .monospacedDigit().foregroundStyle(.secondary)
            Button { search.showsResults.toggle() } label: {
                Label(search.showsResults ? "Hide Search Results" : "Show Search Results", systemImage: "sidebar.right")
            }
            .help(search.showsResults ? "Hide the list of matches" : "Show the list of matches")
        }
    }
}
