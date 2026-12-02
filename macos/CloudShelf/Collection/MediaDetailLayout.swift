import SwiftUI

/// One thing a details page can do: the main button, a quiet icon button, or a row in the More menu.
struct DetailAction: Identifiable {
    let label: String
    let systemImage: String
    var enabled = true
    /// Removes something; shown as destructive in the More menu.
    var destructive = false
    let action: () -> Void
    var id: String { label }
}

/// What a download is doing now: one line under the actions, with a bar when progress is known.
struct DetailStatus {
    let text: String
    var progress: Double? = nil
    var isError = false
}

/// The one details page every kind uses, as on Android (`MediaDetailLayout.kt`). From the top: the
/// object, the title, one line about it, one main button with up to three quiet icon buttons and a More
/// menu, download status, the summary with Read more, a plain list of facts, the kind's own sections
/// (tracks, episodes, saves), related items, and the files, folded. A wide window puts the object on the
/// left and the same column on the right. A kind passes data and sections; it never lays out the page.
struct MediaDetailLayout<Object: View, More: View, Sections: View>: View {
    let title: String
    /// Who, when and what, in one line.
    let byline: String?
    /// The main action. Nil when nothing can be started here; say why in `unavailable`.
    let primary: DetailAction?
    var unavailable: String? = nil
    var status: DetailStatus? = nil
    /// At most three, each a quiet icon button with its label as help and accessibility label.
    var secondary: [DetailAction] = []
    var summary: String? = nil
    /// Facts as label and value. Blank values are left out.
    var facts: [(String, String)] = []
    var related: [ShelfEntry] = []
    var files: [MediaFile] = []
    var backdrop: URL? = nil
    @ViewBuilder let object: () -> Object
    /// The rare actions, as menu items. Leave it empty for no More button.
    @ViewBuilder let more: () -> More
    @ViewBuilder let sections: () -> Sections

    private let bodyMaxWidth: CGFloat = 640

    var body: some View {
        GeometryReader { geo in
            let twoPane = geo.size.width >= 840 || (geo.size.width > geo.size.height && geo.size.width >= 560)
            if twoPane {
                HStack(spacing: 0) {
                    stage.frame(width: geo.size.width * 0.44)
                    ScrollView {
                        column(centered: false)
                            .frame(maxWidth: bodyMaxWidth, alignment: .leading)
                            .padding(.leading, 8)
                            .padding(.trailing, 32)
                            .padding(.vertical, 28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        stage.frame(height: min(max(geo.size.height * 0.48, 232), 520))
                        column(centered: true)
                            .frame(maxWidth: bodyMaxWidth)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 32)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background { HeroBackdrop(url: backdrop) }
    }

    /// The object on a soft glow; the whole stage takes the drag so it has room to turn.
    private var stage: some View {
        ZStack {
            RadialGradient(colors: [Theme.gold.opacity(0.16), .clear], center: .center, startRadius: 0, endRadius: 360)
            object().padding(24)
        }
    }

    private func column(centered: Bool) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 0) {
            header(centered: centered)
            VStack(alignment: .leading, spacing: 0) {
                if let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DetailSummary(text: summary).padding(.top, 24)
                }
                let shown = facts.filter { !$0.1.trimmingCharacters(in: .whitespaces).isEmpty }
                if !shown.isEmpty {
                    DetailSection("Details") { DetailFacts(facts: shown) }
                }
                sections()
                if !related.isEmpty {
                    DetailSection("More from this collection") { RelatedShelf(entries: related) }
                }
                if !files.isEmpty { DetailFiles(files: files) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func header(centered: Bool) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 0) {
            Text(title)
                .font(.largeTitle.weight(.semibold))
                .multilineTextAlignment(centered ? .center : .leading)
                .lineLimit(3)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            if let byline, !byline.isEmpty {
                Text(byline).font(.title3).foregroundStyle(.secondary)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(2)
                    .padding(.top, 4)
            }
            HStack(spacing: 10) {
                if let primary {
                    Button(action: primary.action) {
                        Label(primary.label, systemImage: primary.systemImage).frame(minWidth: 120)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.gold)
                    .controlSize(.extraLarge)
                    .disabled(!primary.enabled)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Text(unavailable ?? "Nothing to open on this \(Platform.device).").font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: 260, alignment: .leading)
                }
                ForEach(secondary.prefix(3)) { action in
                    Button(action: action.action) { Image(systemName: action.systemImage).frame(width: 22, height: 22) }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.circle)
                        .controlSize(.extraLarge)
                        .disabled(!action.enabled)
                        .help(action.label)
                        .accessibilityLabel(action.label)
                }
                MoreMenu(content: more)
            }
            .padding(.top, 20)
            if let status {
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.text).font(.callout).foregroundStyle(status.isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    if let progress = status.progress {
                        ProgressView(value: min(max(progress, 0), 1)).tint(Theme.gold)
                    }
                }
                .frame(maxWidth: 420, alignment: .leading)
                .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }
}

/// The round More options button. It shows only when it has items.
private struct MoreMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if Content.self != EmptyView.self {
            Menu(content: content) { Image(systemName: "ellipsis").frame(width: 22, height: 22) }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.extraLarge)
                .fixedSize()
                .help("More options")
                .accessibilityLabel("More options")
        }
    }
}

/// A titled block below the header. Every list on a details page sits in one of these.
struct DetailSection<Trailing: View, Content: View>: View {
    let title: String
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                trailing()
            }
            .padding(.top, 28)
            content()
        }
    }
}

/// A quiet label inside a section, such as a season above its episodes.
struct DetailSubheading: View {
    let text: String
    var body: some View {
        Text(text).font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 14).padding(.bottom, 2)
    }
}

/// A few lines of the description. Read more shows the rest; Show less folds it again.
struct DetailSummary: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        let styled = summaryText(text)
        VStack(alignment: .leading, spacing: 6) {
            Text(styled).font(.body).foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : 4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if Self.isLong(String(styled.characters)) {
                Button(expanded ? "Show less" : "Read more") { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } }
                    .buttonStyle(.platformLink)
                    .foregroundStyle(Theme.gold)
            }
        }
    }

    /// About four lines of the column, or more than one paragraph.
    static func isLong(_ text: String) -> Bool { text.count > 300 || text.split(separator: "\n").count > 2 }
}

/// Facts as label and value, one per line, in two plain columns.
struct DetailFacts: View {
    let facts: [(String, String)]

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 8) {
            ForEach(facts.indices, id: \.self) { i in
                GridRow {
                    Text(facts[i].0).foregroundStyle(.secondary).gridColumnAlignment(.leading).frame(minWidth: 110, alignment: .leading)
                    Text(facts[i].1).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.callout)
    }
}

/// One row of a list on a details page: a short lead (a number), a title, a second line, and an end.
struct DetailListRow<Trailing: View>: View {
    let title: String
    var leading: String? = nil
    var supporting: String? = nil
    var highlighted = false
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let leading {
                    Text(leading).monospacedDigit().foregroundStyle(highlighted ? Theme.gold : .secondary).frame(minWidth: 28, alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(highlighted ? Theme.gold : .primary).lineLimit(2)
                    if let supporting, !supporting.isEmpty {
                        Text(supporting).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                trailing()
            }
            .padding(.vertical, 8)
            Divider().opacity(0.5)
        }
        .contentShape(Rectangle())
    }
}

/// Related items on a small shelf. A click opens their page, as on every Mac shelf.
struct RelatedShelf: View {
    let entries: [ShelfEntry]

    var body: some View {
        ZStack(alignment: .bottom) {
            ShelfLedge().frame(height: 10)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: 12) {
                    ForEach(entries) { entry in
                        EntryLink(entry: entry) { MediaCard(entry: entry, height: 120, showsTitle: false) }
                            .help(entry.title)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, 10)
                .padding(.bottom, 10)
            }
            .scrollClipDisabled()
        }
    }
}

/// The item's files, folded until asked for.
struct DetailFiles: View {
    let files: [MediaFile]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                HStack {
                    Text("Files").font(.title3.weight(.semibold))
                    Text("\(files.count) · \(ByteCountFormatter.string(fromByteCount: files.reduce(0) { $0 + $1.size }, countStyle: .file))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 24)
            .padding(.bottom, 4)
            .accessibilityLabel(expanded ? "Hide files" : "Show files")
            if expanded {
                ForEach(files) { file in
                    DetailListRow(title: file.name, supporting: file.role.replacingOccurrences(of: "-", with: " ").capitalized) {
                        Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                }
            }
        }
    }
}

/// Blurred artwork behind a details page, darkened so text stays readable.
struct HeroBackdrop: View {
    let url: URL?

    var body: some View {
        ZStack {
            Theme.background
            RemoteImage(url: url, maxPixel: 300, contentMode: .fill)
                .blur(radius: 60)
                .opacity(0.4)
            LinearGradient(colors: [.clear, Theme.background], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

/// The text under the actions: the long description when there is one, led by the short summary if it
/// says something else (Android's `detailSummary`).
func detailSummary(summary: String?, description: String?) -> String? {
    let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    let description = description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    guard let description else { return summary }
    guard let summary else { return description }
    let head = String(summary.trimmingCharacters(in: CharacterSet(charactersIn: ".… ")).prefix(60))
    return description.contains(head) ? description : "\(summary)\n\(description)"
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// A description as readable text. Publishers (Standard Ebooks among them) send HTML: paragraphs and
/// line breaks are kept, italics and bold become emphasis, entities are decoded, other tags are dropped.
/// Plain text passes through unchanged.
func summaryText(_ raw: String) -> AttributedString {
    guard raw.contains(/<\/?[A-Za-z][^>]*>/) || raw.contains(/&#?[A-Za-z0-9]+;/) else { return AttributedString(raw) }
    var out = AttributedString()
    var italic = 0, bold = 0
    var pendingSpace = false
    func breakLine(_ newlines: String) {
        pendingSpace = false
        let text = String(out.characters)
        guard !text.isEmpty else { return }
        let trailing = text.reversed().prefix { $0 == "\n" }.count
        if trailing < newlines.count { out += AttributedString(String(newlines.dropFirst(trailing))) }
    }
    func append(_ chunk: String) {
        let decoded = decodeHTMLEntities(chunk)
        for (index, word) in decoded.split(omittingEmptySubsequences: false, whereSeparator: { $0.isWhitespace && $0 != "\u{00A0}" }).enumerated() {
            if index > 0 { pendingSpace = true }
            guard !word.isEmpty else { continue }
            if pendingSpace, let last = out.characters.last, last != "\n" { out += AttributedString(" ") }
            pendingSpace = false
            var piece = AttributedString(String(word))
            var intent: InlinePresentationIntent = []
            if italic > 0 { intent.insert(.emphasized) }
            if bold > 0 { intent.insert(.stronglyEmphasized) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            out += piece
        }
    }
    let tag = /<(\/?)([A-Za-z][A-Za-z0-9]*)[^>]*>/
    var rest = raw[...]
    while let match = rest.firstMatch(of: tag) {
        append(String(rest[..<match.range.lowerBound]))
        let closing = !match.output.1.isEmpty
        switch match.output.2.lowercased() {
        case "p", "div", "blockquote", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6": breakLine("\n\n")
        case "br", "li": breakLine("\n")
        case "i", "em", "cite": italic = max(0, italic + (closing ? -1 : 1))
        case "b", "strong": bold = max(0, bold + (closing ? -1 : 1))
        default: break
        }
        rest = rest[match.range.upperBound...]
    }
    append(String(rest))
    while let last = out.characters.last, last.isWhitespace {
        out.removeSubrange(out.characters.index(before: out.endIndex)..<out.endIndex)
    }
    return out
}

func decodeHTMLEntities(_ text: String) -> String {
    guard text.contains("&") else { return text }
    let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
                                   "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’",
                                   "ldquo": "“", "rdquo": "”"]
    return text.replacing(/&(#[xX][0-9A-Fa-f]+|#[0-9]+|[A-Za-z]+);/) { match in
        let name = String(match.output.1)
        if name.hasPrefix("#") {
            let hex = name.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
            let digits = name.dropFirst(hex ? 2 : 1)
            if let value = UInt32(digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(value) { return String(Character(scalar)) }
            return String(match.output.0)
        }
        return named[name] ?? String(match.output.0)
    }
}

/// A publication date as a reader expects it: "May 25, 2014" from an ISO date or timestamp.
/// A bare year or anything else is shown as it came.
func displayPublished(_ raw: String?) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else { return nil }
    let utc = TimeZone(identifier: "UTC")!
    var date: Date?
    if let full = try? Date.ISO8601FormatStyle(timeZone: utc).parse(raw) {
        date = full
    } else if let day = try? Date.ISO8601FormatStyle(timeZone: utc).year().month().day().parse(String(raw.prefix(10))), raw.count == 10 {
        date = day
    }
    guard let date else { return raw }
    var style = Date.FormatStyle(date: .long, time: .omitted)
    style.timeZone = utc
    return date.formatted(style)
}

/// Subject lists from publishers run long and repeat themselves. Keep the first few plain ones.
func displayGenres(_ genres: [String]?) -> String? {
    var seen = Set<String>()
    let kept = (genres ?? []).map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.contains("--") && seen.insert($0).inserted }
        .prefix(4)
    return kept.isEmpty ? nil : kept.joined(separator: ", ")
}
