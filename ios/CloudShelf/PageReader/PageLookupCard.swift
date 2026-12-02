import SwiftUI

/// Lookup for one text box of a manga page, drawn as a card beside the bubble (`TextLookupCard.kt`):
/// the line with readings over kanji, the tapped word's gloss underneath, and chevrons that step
/// through the page in reading order. The first dictionary word starts selected.
struct PageLookupCard: View {
    static let maxSenses = 6

    let page: TextLayerPage
    let boxIndex: Int
    let onStep: (Int) -> Void
    let onDismiss: () -> Void

    @State private var selected = -1
    @State private var showAll = false
    @Environment(\.appColors) private var colors

    private var box: TextBox? { page.boxes.indices.contains(boxIndex) ? page.boxes[boxIndex] : nil }

    var body: some View {
        if let box {
            let content = box.tokens.indices.filter { box.tokens[$0].isContent }
            let position = page.readingOrder.firstIndex(of: boxIndex) ?? -1
            let previous = page.step(from: boxIndex, by: -1) != nil, next = page.step(from: boxIndex, by: 1) != nil
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 0) {
                        Text("\(position + 1) of \(page.boxes.count)").shelfText(.labelLarge).foregroundStyle(colors.onSurfaceVariant)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("lookup-position")
                        Button { onStep(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                            .disabled(!previous).opacity(previous ? 1 : 0.3)
                            .accessibilityLabel("Previous text box").accessibilityIdentifier("lookup-previous")
                        Button { onStep(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                            .disabled(!next).opacity(next ? 1 : 0.3)
                            .accessibilityLabel("Next text box").accessibilityIdentifier("lookup-next")
                        Button(action: onDismiss) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                            .accessibilityLabel("Close lookup").accessibilityIdentifier("lookup-close")
                    }
                    .buttonStyle(.plain)
                    line(box)
                    Rectangle().fill(colors.outlineVariant).frame(height: 1).padding(.trailing, 8)
                    if content.isEmpty {
                        Text("No dictionary words in this line.").shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant)
                    } else if showAll {
                        ForEach(content, id: \.self) { index in gloss(box.tokens[index], highlight: index == selected) }
                    } else if box.tokens.indices.contains(selected) {
                        gloss(box.tokens[selected], highlight: false)
                    }
                    if content.count > 1 {
                        Button(showAll ? "One word" : "All \(content.count) words") { showAll.toggle() }
                            .buttonStyle(.plain).shelfText(.labelLarge).foregroundStyle(colors.primary)
                            .padding(.horizontal, 4).frame(minHeight: 36)
                            .accessibilityIdentifier("lookup-all")
                    }
                }
                .padding(.leading, 16).padding(.trailing, 8).padding(.top, 4).padding(.bottom, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
            .foregroundStyle(colors.onSurface)
            .background(colors.surfaceContainerHigh.opacity(0.96), in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Text lookup")
            .accessibilityIdentifier("lookup-card")
            .onChange(of: box.id, initial: true) {
                selected = content.first ?? -1
                showAll = false
            }
        }
    }

    /// The line laid out sideways, wrapping by word, readings above kanji only. A tap picks a word.
    private func line(_ box: TextBox) -> some View {
        FlowLayout(spacing: 0, lineSpacing: 6) {
            ForEach(Array(box.tokens.enumerated()), id: \.offset) { index, token in
                let isSelected = index == selected
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(Array(token.ruby.enumerated()), id: \.offset) { _, segment in
                        VStack(spacing: 0) {
                            // Android's `headlineSmall` at 26 and `labelSmall` at 11: serif words, tracked readings.
                            Text(segment.rt ?? " ").font(ShelfTextStyle.labelSmall.font(size: 11)).tracking(ShelfTextStyle.labelSmall.tracking)
                                .foregroundStyle(colors.onSurfaceVariant).frame(height: 12)
                            Text(segment.text).font(ShelfTextStyle.headlineSmall.font(size: 26)).underline(token.unknown)
                                .foregroundStyle(token.unknown ? colors.error : token.gloss?.lexicon == true ? colors.tertiary
                                                 : token.isContent ? colors.onSurface : colors.onSurface.opacity(0.8))
                                .frame(minHeight: 32)
                        }
                    }
                }
                .padding(2)
                .background(isSelected ? colors.onSurface.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .onTapGesture {
                    guard token.isContent else { return }
                    selected = index
                    showAll = false
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(token.surface)
                .accessibilityAddTraits(token.isContent ? (isSelected ? [.isButton, .isSelected] : [.isButton]) : [])
                .accessibilityIdentifier("lookup-token-\(index)")
            }
        }
        .padding(.trailing, 8)
    }

    private func gloss(_ token: TextToken, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(token.surface).shelfText(.titleMedium).fontWeight(.semibold).foregroundStyle(highlight ? colors.primary : colors.onSurface)
                if let reading = token.reading, reading != token.surface {
                    Text(reading).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant)
                }
                if let headword = token.gloss?.headword, headword != token.surface {
                    Text(headword).shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant)
                }
            }
            if let entry = token.gloss {
                ForEach(Array(entry.glosses.prefix(Self.maxSenses).enumerated()), id: \.offset) { index, sense in
                    Text(entry.glosses.count > 1 ? "\(index + 1). \(sense)" : sense).shelfText(.bodyMedium)
                        .foregroundStyle(entry.lexicon ? colors.tertiary : colors.onSurface)
                }
            } else {
                Text(token.unknown ? "Not in the dictionary. Possibly an OCR misread or a cry." : "No dictionary entry.")
                    .shelfText(.bodyMedium).foregroundStyle(colors.onSurfaceVariant)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 8).padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lookup-gloss")
    }
}
