import SwiftUI
import UIKit

/// What a hardware key asks of the rapid reader (Android's `handleRsvpKey`).
nonisolated enum RsvpKey: Hashable, Sendable {
    case toggle, back5, forward5, previousSentence, nextSentence, slower, faster
}

/// Where the three parts of the word go, in points from the left edge of the word area.
nonisolated struct RsvpWordLayout: Equatable, Sendable {
    let before: String
    let focus: String
    let after: String
    /// The fitted font size: the base size times `scale`, never under 1.
    let fontSize: Double
    let scale: Double
    /// The slot the text before the focus is right-aligned in. The focus grapheme starts where it ends.
    let beforeSlot: Double
    /// Widths at the fitted size.
    let beforeWidth: Double
    let focusWidth: Double
    let afterWidth: Double

    var focusCentre: Double { beforeSlot + focusWidth / 2 }
    var afterStart: Double { beforeSlot + focusWidth }
}

/// The screen's rules that need no view: the word's layout, the labels and the key map.
nonisolated enum RsvpScreenRules {
    /// Android's `narrationPlaybackSpeeds`.
    static let narrationSpeeds: [Double] = [0.5, 1.0, 1.5, 2.0, 2.5, 3.0]
    /// The sentence strip is always this many lines, so the word never moves up or down.
    static let sentenceLines = 3
    /// Android's body-medium line height.
    static let sentenceLineHeight: CGFloat = 18
    static let sentenceStripHeight = sentenceLineHeight * CGFloat(sentenceLines)
    static let sentenceFontSize: CGFloat = 13
    static let warningAboveWpm = 400
    static let wordLinkScheme = "cloudshelf-rsvp"

    /// The font the word is measured in. `Font.system(size:design:)` draws the same face.
    static func wordFont(size: Double, sansSerif: Bool) -> UIFont {
        let base = UIFont.systemFont(ofSize: size)
        guard !sansSerif, let serif = base.fontDescriptor.withDesign(.serif) else { return base }
        return UIFont(descriptor: serif, size: size)
    }

    static func textWidth(_ text: String, font: UIFont) -> Double {
        text.isEmpty ? 0 : Double((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Fits the word on one line with the centre of its focus grapheme at 30 percent of `width`
    /// (Android's `RsvpReaderScreen`: measure at the base size, scale, then place the focus by its fitted width).
    static func wordLayout(text: String, width: Double, sansSerif: Bool) -> RsvpWordLayout {
        let parts = RsvpMath.focusParts(text)
        let base = RsvpMath.baseFontSize(for: text)
        // Android scales once. The system font is a little wider for its size when it is small, so the
        // fit is checked again at the new size until both sides are inside.
        var scale = 1.0
        for _ in 0..<4 {
            let font = wordFont(size: max(base * scale, 1), sansSerif: sansSerif)
            let step = RsvpMath.wordScale(before: textWidth(parts.before, font: font),
                                          focus: textWidth(parts.focus, font: font),
                                          after: textWidth(parts.after, font: font),
                                          total: width)
            if step >= 1 { break }
            scale = max(scale * step, 0.01)
        }
        let size = max(base * scale, 1)
        let fitted = wordFont(size: size, sansSerif: sansSerif)
        let focusWidth = textWidth(parts.focus, font: fitted)
        return RsvpWordLayout(before: parts.before, focus: parts.focus, after: parts.after,
                              fontSize: size, scale: scale,
                              beforeSlot: max(width * RsvpMath.focusAnchor - focusWidth / 2, 0),
                              beforeWidth: textWidth(parts.before, font: fitted),
                              focusWidth: focusWidth,
                              afterWidth: textWidth(parts.after, font: fitted))
    }

    static func speedLabel(wpm: Int) -> String { "\(wpm) WPM" }

    static func narrationSpeedLabel(_ speed: Double) -> String {
        String(format: "%.1fx", locale: Locale(identifier: "en_US_POSIX"), speed)
    }

    /// The speed's place in the list. A value that is not in it counts as 1.0, as Android's
    /// `normalizedNarrationSpeed` has it.
    static func narrationSpeedIndex(_ speed: Double) -> Int {
        narrationSpeeds.firstIndex { abs($0 - speed) < 0.01 } ?? 1
    }

    /// One entry slower or faster, holding at the ends.
    static func steppedNarrationSpeed(_ speed: Double, by delta: Int) -> Double {
        narrationSpeeds[min(max(narrationSpeedIndex(speed) + delta, 0), narrationSpeeds.count - 1)]
    }

    static func playDescription(listening: Bool, playing: Bool) -> String {
        switch (listening, playing) {
        case (true, true): "Pause narration"
        case (true, false): "Resume narration"
        case (false, true): "Pause rapid reader"
        case (false, false): "Play rapid reader"
        }
    }

    static func wordDescription(_ token: RsvpToken?) -> String {
        token.map { "Current word \($0.text)" } ?? "Rapid reader is loading"
    }

    static func showsWarning(listening: Bool, wpm: Int) -> Bool { !listening && wpm > warningAboveWpm }

    /// Space and Return toggle; Left and Right move five words; Page Up and Page Down move a sentence;
    /// minus slows; plus and equals speed up.
    static func key(for character: Character) -> RsvpKey? {
        switch character {
        case KeyEquivalent.space.character, KeyEquivalent.return.character, "\n": .toggle
        case KeyEquivalent.leftArrow.character: .back5
        case KeyEquivalent.rightArrow.character: .forward5
        case KeyEquivalent.pageUp.character: .previousSentence
        case KeyEquivalent.pageDown.character: .nextSentence
        case "-": .slower
        case "+", "=": .faster
        default: nil
        }
    }

    static func wordLink(_ index: Int) -> URL? { URL(string: "\(wordLinkScheme):\(index)") }

    static func wordIndex(from url: URL) -> Int? {
        guard url.scheme == wordLinkScheme else { return nil }
        return Int(url.absoluteString.dropFirst(wordLinkScheme.count + 1))
    }
}

/// The rapid reader: one word at a time with its focus grapheme held at 30 percent of the width, the
/// sentence under it, and the transport and speed controls (Android's `RsvpReaderScreen`). It keeps no
/// state; the reader model drives it.
struct RsvpReaderScreen: View {
    let token: RsvpToken?
    let window: RsvpWindow?
    let wordsPerMinute: Int
    /// The reader's Font setting; serif otherwise.
    let sansSerif: Bool
    let loading: Bool
    let playing: Bool
    let listening: Bool
    let narrationSpeed: Double
    let message: String?
    /// The surface is 82 percent opaque so the picture behind shows.
    let illustrated: Bool
    let onTogglePlayback: () -> Void
    let onMoveWords: (Int) -> Void
    /// True moves forward.
    let onMoveSentence: (Bool) -> Void
    /// Gets the new words per minute.
    let onChangeSpeed: (Int) -> Void
    /// Gets the new narration speed.
    let onChangeNarrationSpeed: (Double) -> Void
    let onKey: (RsvpKey) -> Bool

    @Environment(\.readerChromeTheme) private var theme
    @FocusState private var focused: Bool

    private var ready: Bool { token != nil && !loading }

    var body: some View {
        let colors = theme.chrome
        VStack(spacing: 0) {
            wordArea(colors)
            sentenceStrip(colors)
            HStack {
                RsvpTextButton(title: "Previous sentence", colors: colors) { onMoveSentence(false) }
                    .accessibilityIdentifier("rsvp-prev-sentence")
                Spacer(minLength: 0)
                RsvpTextButton(title: "Next sentence", colors: colors) { onMoveSentence(true) }
                    .accessibilityIdentifier("rsvp-next-sentence")
            }
            .disabled(!ready)
            .padding(.horizontal, 20)
            HStack(spacing: 16) {
                RsvpOutlinedButton(title: "−5 words", colors: colors) { onMoveWords(-5) }
                    .accessibilityIdentifier("rsvp-back5")
                Button(action: onTogglePlayback) {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 24))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(RsvpPlayButtonStyle(colors: colors))
                .accessibilityLabel(RsvpScreenRules.playDescription(listening: listening, playing: playing))
                .accessibilityIdentifier("rsvp-play")
                RsvpOutlinedButton(title: "+5 words", colors: colors) { onMoveWords(5) }
                    .accessibilityIdentifier("rsvp-forward5")
            }
            .disabled(!ready)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            speedRow
            if RsvpScreenRules.showsWarning(listening: listening, wpm: wordsPerMinute) {
                Text("Higher speeds can reduce comprehension.")
                    .shelfText(.bodySmall)
                    .foregroundStyle(Color(hex: colors.onSurfaceVariant))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
            }
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(theme.ink)
        .background(theme.page.opacity(illustrated ? 0.82 : 1))
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        // First press only: a held key does not repeat.
        .onKeyPress(phases: .down) { press in
            guard let key = RsvpScreenRules.key(for: press.key.character) else { return .ignored }
            return onKey(key) ? .handled : .ignored
        }
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rsvp-screen")
    }

    // MARK: The word

    /// The word fills the space above the strip. A tap anywhere on it toggles playback.
    private func wordArea(_ colors: ReaderChromeColors) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { if ready { onTogglePlayback() } }
                .accessibilityElement()
                .accessibilityLabel(RsvpScreenRules.wordDescription(token))
                .accessibilityValue(token?.text ?? "")
                .accessibilityAddTraits(ready ? .isButton : [])
                .accessibilityAction { if ready { onTogglePlayback() } }
                .accessibilityIdentifier("rsvp-word")
            Group {
                if loading {
                    ProgressView().controlSize(.large).tint(Color(hex: colors.primary))
                } else if let message {
                    Text(message)
                        .shelfText(.titleMedium)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                        .accessibilityIdentifier("rsvp-message")
                } else if let token {
                    GeometryReader { geometry in
                        word(token.text, width: geometry.size.width)
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
                    }
                    .accessibilityHidden(true)
                }
            }
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func word(_ text: String, width: CGFloat) -> some View {
        let layout = RsvpScreenRules.wordLayout(text: text, width: Double(width), sansSerif: sansSerif)
        let font = Font.system(size: layout.fontSize, design: sansSerif ? .default : .serif)
        return HStack(spacing: 0) {
            Text(layout.before).fixedSize()
                .frame(width: layout.beforeSlot, alignment: .trailing)
            Text(layout.focus).fixedSize()
                .foregroundStyle(theme.accent)
                .frame(width: layout.focusWidth)
            Text(layout.after).fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(font)
        .lineLimit(1)
    }

    // MARK: The sentence

    /// The current sentence, one link for each word. The paused word has the accent behind it.
    private func sentence(_ tokens: [RsvpToken], color: Color) -> AttributedString {
        var text = AttributedString()
        for (offset, value) in tokens.enumerated() {
            if offset > 0 { text += AttributedString(" ") }
            var word = AttributedString(value.text)
            word.link = RsvpScreenRules.wordLink(value.index)
            if !playing, value.index == token?.index { word.backgroundColor = theme.accent.opacity(0.32) }
            text += word
        }
        text.foregroundColor = color
        return text
    }

    private func sentenceStrip(_ colors: ReaderChromeColors) -> some View {
        let tokens = RsvpMath.sentenceTokens(window: window, token: token)
        let color = Color(hex: colors.onSurfaceVariant).opacity(0.62)
        let font = UIFont.systemFont(ofSize: RsvpScreenRules.sentenceFontSize)
        return Text(sentence(tokens, color: color))
            .shelfText(.bodyMedium)
            .lineSpacing(max(RsvpScreenRules.sentenceLineHeight - font.lineHeight, 0))
            .multilineTextAlignment(.center)
            .lineLimit(RsvpScreenRules.sentenceLines)
            .tint(color)
            .frame(maxWidth: .infinity)
            .frame(height: RsvpScreenRules.sentenceStripHeight)
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .environment(\.openURL, OpenURLAction { url in
                // The model pauses before it moves, as Android's advanceRsvp does.
                if let target = RsvpScreenRules.wordIndex(from: url), let token { onMoveWords(target - token.index) }
                return .handled
            })
            .accessibilityLabel(tokens.isEmpty ? "" : "Current sentence. Tap a word to pause and move to it.")
            .accessibilityValue(tokens.map(\.text).joined(separator: " "))
            .accessibilityHidden(tokens.isEmpty)
            .accessibilityIdentifier("rsvp-sentence")
    }

    // MARK: Speed

    private var speedRow: some View {
        HStack(spacing: 0) {
            if listening {
                let index = RsvpScreenRules.narrationSpeedIndex(narrationSpeed)
                Text("Listening speed").shelfText(.titleSmall).frame(maxWidth: .infinity, alignment: .leading)
                stepButton("−", enabled: index > 0) {
                    onChangeNarrationSpeed(RsvpScreenRules.steppedNarrationSpeed(narrationSpeed, by: -1))
                }
                .accessibilityIdentifier("rsvp-slower")
                speedValue(RsvpScreenRules.narrationSpeedLabel(narrationSpeed))
                stepButton("+", enabled: index < RsvpScreenRules.narrationSpeeds.count - 1) {
                    onChangeNarrationSpeed(RsvpScreenRules.steppedNarrationSpeed(narrationSpeed, by: 1))
                }
                .accessibilityIdentifier("rsvp-faster")
            } else {
                Text("Base speed").shelfText(.titleSmall).frame(maxWidth: .infinity, alignment: .leading)
                stepButton("−", enabled: wordsPerMinute > RsvpMath.minWpm) { onChangeSpeed(wordsPerMinute - RsvpMath.wpmStep) }
                    .accessibilityIdentifier("rsvp-slower")
                speedValue(RsvpScreenRules.speedLabel(wpm: wordsPerMinute))
                stepButton("+", enabled: wordsPerMinute < RsvpMath.maxWpm) { onChangeSpeed(wordsPerMinute + RsvpMath.wpmStep) }
                    .accessibilityIdentifier("rsvp-faster")
            }
        }
        .frame(minHeight: 52)
        .padding(.horizontal, 20)
    }

    private func speedValue(_ text: String) -> some View {
        Text(text).shelfText(.bodyLarge).lineLimit(1).frame(width: 88)
            .accessibilityIdentifier("rsvp-speed")
    }

    private func stepButton(_ glyph: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph).shelfText(.titleLarge).frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.38)
    }
}

/// Material's `TextButton`: a label in the primary colour, 40 points high.
private struct RsvpTextButton: View {
    let title: String
    let colors: ReaderChromeColors
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title).shelfText(.labelLarge).lineLimit(1)
                .foregroundStyle(enabled ? Color(hex: colors.primary) : Color(hex: colors.onSurface).opacity(0.38))
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Material's `OutlinedButton`: the same label inside a one point outline.
private struct RsvpOutlinedButton: View {
    let title: String
    let colors: ReaderChromeColors
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title).shelfText(.labelLarge).lineLimit(1)
                .foregroundStyle(enabled ? Color(hex: colors.primary) : Color(hex: colors.onSurface).opacity(0.38))
                .padding(.horizontal, 24)
                .frame(minHeight: 40)
                .background {
                    Capsule().strokeBorder(enabled ? Color(hex: colors.outline) : Color(hex: colors.onSurface).opacity(0.12), lineWidth: 1)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Material's `FilledIconButton` at 64 points: a primary disc with the icon in the on-primary colour.
private struct RsvpPlayButtonStyle: ButtonStyle {
    let colors: ReaderChromeColors
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color(hex: colors.onPrimary) : Color(hex: colors.onSurface).opacity(0.38))
            .frame(width: 64, height: 64)
            .background(enabled ? Color(hex: colors.primary) : Color(hex: colors.onSurface).opacity(0.12), in: Circle())
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
