import SwiftUI

/// The lookup card for one OCR text box: the line with furigana, the gloss of one word, and every
/// word's gloss on request. Chevrons step through the page's boxes in manga reading order.
struct TextLookupCard: View {
    let page: TextLayerPage
    let boxIndex: Int
    let step: (Int) -> Void
    let close: () -> Void

    @State private var selected: Int?
    @State private var showsAll = false

    static let width: CGFloat = 340
    static let maxHeight: CGFloat = 380

    private var box: TextBox { page.boxes[boxIndex] }

    /// The first dictionary word starts selected, as on Android.
    private var selectedToken: Int? {
        selected ?? box.tokens.indices.first { box.tokens[$0].isContent && box.tokens[$0].gloss != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(page.step(from: boxIndex, by: -1) == nil)
                    .help("Previous box in reading order")
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(page.step(from: boxIndex, by: 1) == nil)
                    .help("Next box in reading order")
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }.help("Close")
            }
            .buttonStyle(.borderless)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    FlowLayout(spacing: 2, lineSpacing: 6) {
                        ForEach(box.tokens.indices, id: \.self) { i in
                            tokenView(box.tokens[i], isSelected: i == selectedToken)
                                .onTapGesture { selected = i }
                        }
                    }
                    if let i = selectedToken {
                        GlossView(token: box.tokens[i])
                    }
                    let words = box.tokens.filter { $0.isContent && $0.gloss != nil }
                    if words.count > 1 {
                        DisclosureGroup("All words", isExpanded: $showsAll) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(words.indices, id: \.self) { GlossView(token: words[$0], compact: true) }
                            }
                            .padding(.top, 6)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: Self.maxHeight - 50)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: Self.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
        // Clicks inside the card never reach the reader, so they neither close it nor turn pages.
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private func tokenView(_ token: TextToken, isSelected: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(token.ruby.indices, id: \.self) { s in
                let segment = token.ruby[s]
                VStack(spacing: 0) {
                    Text(segment.rt ?? " ").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(segment.text).font(.system(size: 20))
                }
            }
        }
        .underline(token.unknown, color: .orange)
        .foregroundStyle(token.gloss?.lexicon == true ? Theme.gold : .primary)
        .padding(.horizontal, 2)
        .background(isSelected ? Theme.gold.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 4))
    }

    /// Places the card beside the box on the roomier side, or below or above it in a narrow
    /// window, always fully on screen.
    static func origin(for box: CGRect, in size: CGSize, margin: CGFloat = 12) -> CGPoint {
        let roomLeft = box.minX - margin, roomRight = size.width - box.maxX - margin
        var x: CGFloat
        var y: CGFloat
        if max(roomLeft, roomRight) >= width {
            x = roomRight >= roomLeft ? box.maxX + margin : box.minX - margin - width
            y = box.midY - maxHeight / 2
        } else {
            x = box.midX - width / 2
            y = size.height - box.maxY - margin >= maxHeight ? box.maxY + margin : box.minY - margin - maxHeight
        }
        x = min(max(x, margin), max(margin, size.width - width - margin))
        y = min(max(y, margin), max(margin, size.height - maxHeight - margin))
        return CGPoint(x: x, y: y)
    }
}

private struct GlossView: View {
    let token: TextToken
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(token.gloss?.headword ?? token.base).font(compact ? .headline : .title3.weight(.semibold))
                if let reading = token.gloss?.reading ?? token.reading { Text(reading).foregroundStyle(.secondary) }
                if token.gloss?.lexicon == true { Text("series term").font(.caption).foregroundStyle(Theme.gold) }
            }
            if let glosses = token.gloss?.glosses, !glosses.isEmpty {
                ForEach(Array(glosses.prefix(compact ? 2 : 6).enumerated()), id: \.offset) { n, gloss in
                    Text("\(n + 1). \(gloss)").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(token.unknown ? "Not in the dictionary" : "No gloss").font(.callout).foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)
    }
}

