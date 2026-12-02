import SwiftUI
import UIKit

// Pieces both readers draw the same way, ports of Android's `feature/reader/ReaderParts.kt`,
// `ReaderControls.kt` and `ReaderSearchPanel.kt`: the Pages choice, the Reading layout choice, the
// search panel, the card for a long-pressed paragraph, and a zoomed picture.

/// How many pages share the screen, in the Page layout group of Display (`ReaderPagesChoice`).
struct ReaderPagesChoice: View {
    let pages: PageSpread
    let onPages: (PageSpread) -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        HStack(spacing: 8) {
            Text("Pages").shelfText(.labelLarge).frame(width: 52, alignment: .leading)
            ForEach(PageSpread.allCases) { choice in
                ReaderChip(label: choice.label, selected: pages == choice, description: "Pages \(choice.label)") { onPages(choice) }
                    .accessibilityIdentifier("pages-\(choice.rawValue.lowercased())")
            }
        }
        if pages == .auto {
            Text("Two pages when the screen is wide enough for both at full size.")
                .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
        }
    }
}

/// The choice a PDF with real text has that nothing else does: its pages as printed, or its text
/// reflowed (`ReadingLayoutGroup`).
struct ReadingLayoutGroup: View {
    let reflowed: Bool
    let onOriginal: () -> Void
    let onReflowed: () -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        ReaderControlGroup(title: "Reading layout") {
            HStack(spacing: 8) {
                ReaderChip(label: "Original pages", selected: !reflowed, fill: true) { if reflowed { onOriginal() } }
                ReaderChip(label: "Reflowed text", selected: reflowed, fill: true) { if !reflowed { onReflowed() } }
            }
            Text(reflowed ? "The PDF's text in your font and size. Charts and pictures stay as images."
                 : "The PDF as printed. Reflowed text lets you choose the font and size.")
                .shelfText(.bodySmall).foregroundStyle(colors.onSurfaceVariant)
        }
    }
}

/// One result as the list shows it: where it is ("Page 12", a chapter's name) and the words around it.
struct ReaderSearchResult: Equatable {
    let place: String
    let snippet: String
}

/// The search bar and, under it, the results (`ReaderSearchPanel`): a field across the top of the
/// page, the count with previous and next, and the list. Choosing a result jumps to it and folds the
/// list away. The search runs when the keyboard's Search key is pressed, not as you type.
struct ReaderSearchPanel: View {
    let query: String
    let searching: Bool
    let results: [ReaderSearchResult]
    let current: Int
    let message: String?
    let placeholder: String
    let onClose: () -> Void
    let onSearch: (String) -> Void
    let onResult: (Int) -> Void
    let onStep: (Int) -> Void

    @State private var text = ""
    @State private var resultsOpen = true
    @FocusState private var focused: Bool
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 17, weight: .medium)).frame(width: 48, height: 48) }
                    .accessibilityLabel("Close search").accessibilityIdentifier("search-close")
                TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(colors.onSurfaceVariant))
                    .shelfText(.bodyLarge)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($focused)
                    .onSubmit {
                        resultsOpen = true
                        onSearch(text)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("search-field")
                if searching { ProgressView().controlSize(.small).padding(.horizontal, 12) }
                if !results.isEmpty {
                    Button(current >= 0 ? "\(current + 1) of \(results.count)" : "\(results.count) found") { resultsOpen.toggle() }
                        .shelfText(.labelLarge).foregroundStyle(colors.primary).padding(.horizontal, 8)
                        .accessibilityIdentifier("search-count")
                    Button { resultsOpen = false; onStep(-1) } label: { Image(systemName: "chevron.up").frame(width: 44, height: 44) }
                        .accessibilityLabel("Previous match").accessibilityIdentifier("search-previous")
                    Button { resultsOpen = false; onStep(1) } label: { Image(systemName: "chevron.down").frame(width: 44, height: 44) }
                        .accessibilityLabel("Next match").accessibilityIdentifier("search-next")
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .frame(minHeight: 56)
            .background(colors.surface)
            if let message {
                Text(message).shelfText(.bodyMedium).foregroundStyle(colors.onSurface.opacity(0.78))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(colors.surface)
                    .accessibilityIdentifier("search-message")
            }
            if resultsOpen && !results.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.offset) { index, result in
                            Button {
                                focused = false
                                resultsOpen = false
                                onResult(index)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(result.place).shelfText(.labelLarge).foregroundStyle(colors.primary).lineLimit(1)
                                    Text(Self.marked(result.snippet, query: query, bold: index == current))
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20).padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search-result-\(index)")
                        }
                    }
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: results.count < 6)
                .background(colors.surface.opacity(0.97))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(colors.onSurface)
        .onAppear {
            text = query
            if query.isEmpty { focused = true }
        }
        // A chosen or stepped-to result folds the list away so its page shows.
        .onChange(of: current) { if current >= 0 { resultsOpen = false } }
    }

    /// The snippet with every place the query appears marked, matched the way the readers search.
    static func marked(_ snippet: String, query: String, bold: Bool) -> AttributedString {
        var text = AttributedString(snippet)
        text.font = .system(size: 13, weight: bold ? .semibold : .regular)
        for range in SearchText.matchRanges(snippet, query) {
            let start = String.Index(utf16Offset: range.lowerBound, in: snippet), end = String.Index(utf16Offset: range.upperBound, in: snippet)
            guard let lower = AttributedString.Index(start, within: text), let upper = AttributedString.Index(end, within: text) else { continue }
            text[lower..<upper].font = .system(size: 13, weight: .semibold)
            text[lower..<upper].backgroundColor = Color(hex: "#FFC94D").opacity(0.55)
            text[lower..<upper].foregroundColor = Color(hex: "#1D1B16")
        }
        return text
    }
}

/// The paragraph picked with a long press, as real selectable text (`ReaderSelectionCard`): drag the
/// handles to copy part of it, or Copy all. `onReflow` is the page reader's "Reflow from here".
/// `highlight` adds the row that marks the paragraph, or the part selected in the card, as a synced
/// highlight or note.
struct ReaderSelectionCard: View {
    let place: String
    let description: String
    let text: String
    let onDismiss: () -> Void
    var onReflow: (() -> Void)? = nil
    var highlight: ((_ color: AnnotationColor, _ note: Bool, _ selection: NSRange?) -> Void)? = nil

    @State private var selection: NSRange?
    @Environment(\.appColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(place).shelfText(.labelLarge).foregroundStyle(colors.onSurface.opacity(0.62)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Copy all") {
                    UIPasteboard.general.string = text
                    onDismiss()
                }
                .shelfText(.labelLarge).foregroundStyle(colors.primary).padding(.horizontal, 12).frame(minHeight: 44)
                .accessibilityIdentifier("selection-copy")
                if let onReflow {
                    Button("Reflow from here", action: onReflow)
                        .shelfText(.labelLarge).foregroundStyle(colors.primary).padding(.horizontal, 12).frame(minHeight: 44)
                }
                Button(action: onDismiss) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .accessibilityLabel("Close selection").accessibilityIdentifier("selection-close")
            }
            .buttonStyle(.plain)
            SelectableText(text: text, color: UIColor(colors.onSurface), selection: $selection)
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, 10)
            if let highlight {
                HStack(spacing: 10) {
                    ForEach(AnnotationColor.allCases) { color in
                        Button { highlight(color, false, selection) } label: { AnnotationSwatch(color: color).frame(width: 36, height: 36) }
                            .accessibilityLabel(color == .underline ? "Underline" : "Highlight \(color.label.lowercased())")
                            .accessibilityIdentifier("highlight-\(color.rawValue)")
                    }
                    Spacer()
                    Button("Note") { highlight(.yellow, true, selection) }
                        .shelfText(.labelLarge).foregroundStyle(colors.primary).padding(.horizontal, 12).frame(minHeight: 36)
                        .accessibilityIdentifier("highlight-note")
                }
                .buttonStyle(.plain)
                .padding(.top, 6).padding(.trailing, 10)
            }
        }
        .padding(.leading, 18).padding(.trailing, 8).padding(.top, 6).padding(.bottom, 10)
        .foregroundStyle(colors.onSurface)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
        .frame(maxWidth: 640)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(description)
        .accessibilityIdentifier("selection-card")
    }
}

/// Read-only text with real selection handles. SwiftUI's own selectable text copies only the whole.
private struct SelectableText: UIViewRepresentable {
    let text: String
    let color: UIColor
    @Binding var selection: NSRange?

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        // Android's `bodyLarge`.
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: ShelfTextStyle.bodyLarge.size))
        view.adjustsFontForContentSizeCategory = true
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityIdentifier = "selection-text"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
        view.textColor = color
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: min(fitted.height, proposal.height ?? 220, 220))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        let selection: Binding<NSRange?>
        init(selection: Binding<NSRange?>) { self.selection = selection }

        func textViewDidChangeSelection(_ textView: UITextView) {
            let range = textView.selectedRange
            selection.wrappedValue = range.length > 0 ? range : nil
        }
    }
}

/// A picture opened from the text, over the whole screen in the theme's page colour (`ZoomedImage`):
/// pinch to zoom up to eight times, drag to pan, double tap for 250% and back. A single tap closes it.
struct ReaderZoomedImage: View {
    let image: UIImage
    let description: String
    let onClose: () -> Void
    @Environment(\.appColors) private var colors

    var body: some View {
        ZoomSurface(image: image, description: description, onClose: onClose)
            .padding(8)
            .background(colors.background)
            .ignoresSafeArea()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Zoomed picture. Tap to close")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onClose() }
            .accessibilityIdentifier("zoomed-picture")
    }

    private struct ZoomSurface: UIViewRepresentable {
        let image: UIImage
        let description: String
        let onClose: () -> Void

        func makeUIView(context: Context) -> ZoomView {
            let view = ZoomView()
            view.onClose = onClose
            view.imageView.image = image
            view.imageView.accessibilityLabel = description
            return view
        }

        func updateUIView(_ view: ZoomView, context: Context) {
            view.onClose = onClose
            if view.imageView.image !== image { view.imageView.image = image }
        }
    }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        static let maxScale: CGFloat = 8
        static let doubleTapScale: CGFloat = 2.5
        let imageView = UIImageView()
        var onClose: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            minimumZoomScale = 1
            maximumZoomScale = Self.maxScale
            bouncesZoom = false
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            imageView.contentMode = .scaleAspectFit
            imageView.isAccessibilityElement = true
            addSubview(imageView)
            let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
            double.numberOfTapsRequired = 2
            let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
            single.require(toFail: double)
            addGestureRecognizer(double)
            addGestureRecognizer(single)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            if zoomScale == 1, imageView.frame.size != bounds.size {
                imageView.frame = CGRect(origin: .zero, size: bounds.size)
                contentSize = bounds.size
            }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc private func tapped() { onClose?() }

        @objc private func doubleTapped() {
            setZoomScale(zoomScale > 1 ? 1 : Self.doubleTapScale, animated: true)
        }
    }
}
