import AppKit
import SwiftUI
import WebKit

/// A text selection reported by the shared engine: whole words plus where it sits in the viewport.
struct SelectionAnchor: Equatable {
    let startToken: Int
    let endToken: Int
    let quote: String
    let rect: CGRect

    init?(_ body: Any?) {
        guard let body = body as? [String: Any],
              let start = (body["startToken"] as? NSNumber)?.intValue,
              let end = (body["endToken"] as? NSNumber)?.intValue,
              let quote = body["quote"] as? String, !quote.isEmpty else { return nil }
        let rect = body["rect"] as? [String: Any]
        func number(_ key: String) -> CGFloat { CGFloat((rect?[key] as? NSNumber)?.doubleValue ?? 0) }
        self.startToken = start
        self.endToken = end
        self.quote = quote
        self.rect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
    }
}

enum AnnotationScripts {
    /// Mac-only glue: after a mouse selection, report it; after a plain click on a highlight, report
    /// which one. The work itself is in the shared engine (selectionAnchor, wordAtPoint, annotationsAt).
    static let listener = WKUserScript(source: """
        (function() {
          if (window.__csAnnotationListener) return;
          window.__csAnnotationListener = true;
          const post = (message) => window.webkit.messageHandlers.reader.postMessage(message);
          document.addEventListener('mouseup', (event) => {
            setTimeout(() => {
              if (!window.CloudShelfReader) return;
              const selection = window.getSelection();
              if (selection && !selection.isCollapsed) {
                post({ event: 'selection', anchor: CloudShelfReader.selectionAnchor() });
                return;
              }
              const word = CloudShelfReader.wordAtPoint(event.clientX, event.clientY);
              const ids = word >= 0 ? CloudShelfReader.annotationsAt(word) : [];
              post(ids.length ? { event: 'annotation', id: ids[0], x: event.clientX, y: event.clientY }
                              : { event: 'selection', anchor: null });
            }, 0);
          });
        })();
        """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
}

/// The floating bar over a selection (Highlight, Note, Copy) or over a clicked highlight (colors,
/// note, delete).
struct AnnotationBar: View {
    enum Mode: Equatable {
        case selection(SelectionAnchor)
        case existing(BookAnnotation)
    }

    let mode: Mode
    let onColor: (AnnotationColor) -> Void
    let onNote: () -> Void
    let onCopy: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AnnotationColor.allCases) { color in
                Button { onColor(color) } label: { AnnotationSwatch(color: color, selected: selected == color) }
                    .buttonStyle(.plain)
                    .help(color == .underline ? "Underline" : "Highlight \(color.label.lowercased())")
            }
            Divider().frame(height: 18)
            Button(hasNote ? "Edit Note" : "Note", action: onNote)
            Button("Copy", action: onCopy)
            if case .existing = mode {
                Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }.help("Delete")
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }

    private var selected: AnnotationColor? {
        if case .existing(let annotation) = mode { return annotation.color }
        return nil
    }

    private var hasNote: Bool {
        if case .existing(let annotation) = mode { return !(annotation.note ?? "").isEmpty }
        return false
    }
}

struct AnnotationSwatch: View {
    let color: AnnotationColor
    var selected = false

    var body: some View {
        Group {
            if color == .underline {
                Image(systemName: "underline").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.gold)
                    .frame(width: 18, height: 18)
            } else {
                Circle().fill(Self.fill(color)).frame(width: 16, height: 16)
            }
        }
        .overlay(Circle().strokeBorder(selected ? Color.primary : .clear, lineWidth: 1.5).frame(width: 20, height: 20))
    }

    static func fill(_ color: AnnotationColor) -> Color {
        switch color {
        case .yellow: Color(red: 0.98, green: 0.80, blue: 0.08)
        case .green: Color(red: 0.29, green: 0.87, blue: 0.50)
        case .blue: Color(red: 0.38, green: 0.65, blue: 0.98)
        case .pink: Color(red: 0.96, green: 0.45, blue: 0.71)
        case .underline: Theme.gold
        }
    }
}

struct AnnotationNoteEditor: View {
    let quote: String
    @State var text: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("“\(quote)”").font(.callout.italic()).foregroundStyle(.secondary).lineLimit(4)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 120)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(text); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 420)
    }
}

/// Every annotation in the book by chapter. Those made on another edition of the file are listed
/// with their quote but cannot be placed, because word ordinals belong to one exact edition.
struct AnnotationsPanel: View {
    let book: EpubBook
    let annotations: [BookAnnotation]
    let currentSha: String
    let onJump: (BookAnnotation) -> Void
    let onDelete: (BookAnnotation) -> Void

    var body: some View {
        let current = annotations.filter { $0.contentSha256 == currentSha.lowercased() }
        let older = annotations.filter { $0.contentSha256 != currentSha.lowercased() }
        let chapters = Dictionary(grouping: current, by: \.chapterHref)
        let order = book.spine.filter { chapters[$0] != nil } + chapters.keys.filter { !book.spine.contains($0) }.sorted()
        List {
            if annotations.isEmpty {
                Text("Select text in the book to highlight it or add a note.").foregroundStyle(.secondary)
            }
            ForEach(order, id: \.self) { href in
                Section(chapterTitle(href)) {
                    ForEach(chapters[href] ?? []) { annotation in
                        row(annotation)
                            .contentShape(Rectangle())
                            .onTapGesture { onJump(annotation) }
                            .contextMenu { Button("Delete", role: .destructive) { onDelete(annotation) } }
                    }
                }
            }
            if !older.isEmpty {
                Section("From an older edition") {
                    ForEach(older) { annotation in
                        row(annotation)
                            .opacity(0.7)
                            .contextMenu { Button("Delete", role: .destructive) { onDelete(annotation) } }
                    }
                }
            }
        }
        .frame(width: 360, height: 480)
    }

    private func row(_ annotation: BookAnnotation) -> some View {
        HStack(alignment: .top, spacing: 8) {
            AnnotationSwatch(color: annotation.color).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(annotation.quote).lineLimit(3)
                if let note = annotation.note, !note.isEmpty {
                    Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(4)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func chapterTitle(_ href: String) -> String {
        book.toc.first { $0.path == href }?.title ?? (href as NSString).lastPathComponent
    }
}
