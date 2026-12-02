import SwiftUI
import WebKit

nonisolated struct RsvpToken: Codable, Hashable, Sendable {
    let index: Int
    let text: String
    let sentenceStart: Int
    let sentenceEnd: Int
    let pauseWeight: Int
    let page: Int
    let visualBreak: Bool?
}

nonisolated struct RsvpWindow: Codable, Sendable {
    let total: Int
    let start: Int
    let tokens: [RsvpToken]

    func token(_ index: Int) -> RsvpToken? {
        let offset = index - start
        guard tokens.indices.contains(offset), tokens[offset].index == index else { return nil }
        return tokens[offset]
    }
}

nonisolated struct RsvpInstall: Codable, Sendable {
    let count: Int
    let visible: Int
}

/// Pacing and focus rules ported from Android's RsvpReader.kt.
nonisolated enum RsvpMath {
    static let defaultWpm = 250, minWpm = 100, maxWpm = 600, wpmStep = 25
    static let focusAnchor = 0.30

    static func normalized(_ wpm: Int) -> Int {
        ((min(max(wpm, minWpm), maxWpm) + wpmStep / 2) / wpmStep) * wpmStep
    }

    /// Punctuation, long words, sentence and paragraph ends stay on screen progressively longer.
    static func displayMillis(_ token: RsvpToken, wpm: Int) -> Int {
        let base = 60_000.0 / Double(normalized(wpm))
        let multiplier: Double = switch min(max(token.pauseWeight, 0), 4) {
        case 1: 1.25
        case 2: 1.5
        case 3: 2.0
        case 4: 2.5
        default: 1.0
        }
        return max(Int(base * multiplier), 50)
    }

    /// Splits a word around its focus grapheme: about 35 percent into its letters and digits.
    static func focusParts(_ value: String) -> (before: String, focus: String, after: String) {
        let graphemes = value.map(String.init)
        guard !graphemes.isEmpty else { return ("", "", "") }
        let lexical = graphemes.indices.filter { graphemes[$0].unicodeScalars.contains(where: isLetterOrDigit) }
        let focus = lexical.isEmpty ? 0 : lexical[min(max(Int(Double(lexical.count) * 0.35), 0), lexical.count - 1)]
        return (graphemes[..<focus].joined(), graphemes[focus], graphemes[(focus + 1)...].joined())
    }

    /// Scale that keeps the focus grapheme on its anchor without clipping either side.
    static func wordScale(before: Double, focus: Double, after: Double, total: Double, anchor: Double = focusAnchor) -> Double {
        guard total > 0 else { return 1 }
        let anchorX = total * min(max(anchor, 0.05), 0.95)
        let half = max(focus, 0) / 2
        let left = anchorX / max(max(before, 0) + half, 1)
        let right = (total - anchorX) / max(max(after, 0) + half, 1)
        return max(min(1, left, right), 0.01)
    }

    /// Java's `Character.isLetterOrDigit`: a letter of any kind or a decimal digit. Marks and other
    /// numbers (a circled digit, a fraction) do not count.
    static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: true
        default: false
        }
    }

    /// The word's size before it is fitted: 68 up to 12 characters, 52 up to 20, 38 beyond, and 58
    /// with no word. Characters are UTF-16 units, as Kotlin's `String.length` counts them.
    static func baseFontSize(for text: String?) -> Double {
        guard let text else { return 58 }
        let length = text.utf16.count
        return length <= 12 ? 68 : length <= 20 ? 52 : 38
    }

    /// The narration time of a word. Nil unless the timings have one entry for each RSVP token.
    static func narrationPosition(wordStartsMs: [Int64]?, total: Int?, index: Int) -> Int64? {
        guard let wordStartsMs, wordStartsMs.count == total, wordStartsMs.indices.contains(index) else { return nil }
        return wordStartsMs[index]
    }

    /// The current sentence's tokens. Empty when the sentence is not all inside the loaded window.
    static func sentenceTokens(window: RsvpWindow?, token: RsvpToken?) -> [RsvpToken] {
        guard let window, let token, token.sentenceStart >= window.start,
              token.sentenceEnd < window.start + window.tokens.count,
              token.sentenceStart <= token.sentenceEnd else { return [] }
        return (token.sentenceStart...token.sentenceEnd).compactMap(window.token)
    }

    static func sentenceText(window: RsvpWindow?, token: RsvpToken?) -> String {
        sentenceTokens(window: window, token: token).map(\.text).joined(separator: " ")
    }

    // MARK: Decoding, with the acceptance rules of Android's decodeRsvpInstallResult and decodeRsvpWindow

    /// The result of `CloudShelfReader.installRsvp()`. Nil for no result, a non-object or `{error}`.
    static func decodeInstall(_ json: String?) -> RsvpInstall? {
        guard let object = jsonObject(json), object["error"] == nil,
              let count = jsonInt(object["count"]), let visible = jsonInt(object["visible"]) else { return nil }
        return RsvpInstall(count: count, visible: min(max(visible, 0), max(count - 1, 0)))
    }

    /// The result of `CloudShelfReader.rsvpWindow(center)`. A window is rejected whole unless total is
    /// 1 to 100,000, start is in range, it has at most 512 tokens with contiguous indices, and every
    /// token has non-blank text and sits inside its own sentence.
    static func decodeWindow(_ json: String?) -> RsvpWindow? {
        guard let object = jsonObject(json),
              let total = jsonInt(object["total"]), let start = jsonInt(object["start"]),
              let values = object["tokens"] as? [Any],
              (1...100_000).contains(total), (0..<total).contains(start), values.count <= 512 else { return nil }
        var tokens: [RsvpToken] = []
        tokens.reserveCapacity(values.count)
        for (offset, value) in values.enumerated() {
            guard let value = value as? [String: Any],
                  let index = jsonInt(value["index"]), index == start + offset, index < total,
                  let text = jsonString(value["text"]),
                  let sentenceStart = jsonInt(value["sentenceStart"]), let sentenceEnd = jsonInt(value["sentenceEnd"]),
                  let pauseWeight = jsonInt(value["pauseWeight"]), let page = jsonInt(value["page"]) else { return nil }
            let token = RsvpToken(index: index, text: prefix(text, utf16: 512),
                                  sentenceStart: min(max(sentenceStart, 0), total - 1),
                                  sentenceEnd: min(max(sentenceEnd, 0), total - 1),
                                  pauseWeight: min(max(pauseWeight, 0), 4), page: max(page, 0),
                                  visualBreak: jsonBool(value["visualBreak"]))
            guard !isBlank(token.text), token.sentenceStart <= index, token.sentenceEnd >= index else { return nil }
            tokens.append(token)
        }
        return RsvpWindow(total: total, start: start, tokens: tokens)
    }

    /// The JSON object in a script result. Android's WebView hands the string back JSON-quoted, WebKit
    /// hands it back plain; both are read.
    private static func jsonObject(_ result: String?) -> [String: Any]? {
        var raw = (result ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw == "null" { return nil }
        if raw.hasPrefix("\"") {
            guard let inner = (try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)) as? String else { return nil }
            raw = inner
        }
        return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
    }

    private static func isBoolean(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

    /// org.json's `getInt`: a number, cut to a whole 32-bit value, or a string that holds one.
    private static func jsonInt(_ value: Any?) -> Int? {
        let number: Double
        if let value = value as? NSNumber, !isBoolean(value) {
            number = value.doubleValue
        } else if let value = value as? String, let parsed = Double(value) {
            number = parsed
        } else {
            return nil
        }
        if number.isNaN { return 0 }
        return Int(min(max(number, Double(Int32.min)), Double(Int32.max)))
    }

    /// org.json's `getString` on Android: a string, or a number or boolean written out.
    private static func jsonString(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        guard let value = value as? NSNumber else { return nil }
        return isBoolean(value) ? (value.boolValue ? "true" : "false") : value.stringValue
    }

    /// org.json's `optBoolean` with a false fallback.
    private static func jsonBool(_ value: Any?) -> Bool {
        if let value = value as? NSNumber { return isBoolean(value) && value.boolValue }
        if let value = value as? String { return value.lowercased() == "true" }
        return false
    }

    /// Kotlin's `take(n)`: the first n UTF-16 units.
    private static func prefix(_ text: String, utf16 limit: Int) -> String {
        text.utf16.count <= limit ? text : String(decoding: Array(text.utf16.prefix(limit)), as: UTF16.self)
    }

    /// Kotlin's `isBlank`: only space separators, line and paragraph separators and the ASCII controls
    /// Java counts as white space.
    private static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .spaceSeparator, .lineSeparator, .paragraphSeparator: true
            default: (0x09...0x0D).contains(scalar.value) || (0x1C...0x1F).contains(scalar.value)
            }
        }
    }
}

@Observable
final class RsvpSession {
    private(set) var window: RsvpWindow?
    private(set) var index = 0
    private(set) var isPlaying = false
    var message: String?
    var wpm: Int = UserDefaults.standard.object(forKey: "book.rsvp.wpm") as? Int ?? RsvpMath.defaultWpm {
        didSet { UserDefaults.standard.set(RsvpMath.normalized(wpm), forKey: "book.rsvp.wpm") }
    }

    weak var webView: WKWebView?
    /// Called when the chapter runs out, so the reader can continue in the next one.
    var onChapterEnd: (() -> Void)?
    private var timer: Task<Void, Never>?

    var token: RsvpToken? { window?.token(index) }
    var total: Int { window?.total ?? 0 }

    /// Builds the token index for the current chapter, opening at the first visible word. Never autoplays.
    func install(at start: Int? = nil) async -> Bool {
        pause()
        guard let json = await ReaderEngine.callString("CloudShelfReader.installRsvp()", in: webView),
              let result = try? JSONDecoder().decode(RsvpInstall.self, from: Data(json.utf8)), result.count > 0 else {
            message = "This chapter has no words to show."
            return false
        }
        message = nil
        await load(around: start.map { min($0, result.count - 1) } ?? result.visible)
        return true
    }

    private func load(around center: Int) async {
        guard let json = await ReaderEngine.callString("CloudShelfReader.rsvpWindow(\(max(center, 0)))", in: webView),
              let next = try? JSONDecoder().decode(RsvpWindow.self, from: Data(json.utf8)) else { return }
        window = next
        index = min(max(center, 0), next.total - 1)
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard token != nil else { return }
        message = nil
        isPlaying = true
        timer?.cancel()
        timer = Task { [weak self] in
            while let self, !Task.isCancelled, self.isPlaying, let token = self.token {
                try? await Task.sleep(for: .milliseconds(RsvpMath.displayMillis(token, wpm: self.wpm)))
                guard !Task.isCancelled, self.isPlaying else { return }
                await self.advance()
            }
        }
    }

    func pause() {
        isPlaying = false
        timer?.cancel()
        timer = nil
    }

    private func advance() async {
        guard let window else { return }
        if index + 1 >= window.total {
            pause()
            onChapterEnd?()
            return
        }
        await move(to: index + 1)
        // Pause before images, tables and other visual content so the reader can look at them.
        if self.window?.token(index)?.visualBreak == true {
            pause()
            message = "This section includes visual content. Close the rapid reader to see it, or press Play to continue."
        }
    }

    func move(to target: Int) async {
        guard let window else { return }
        let clamped = min(max(target, 0), window.total - 1)
        if window.token(clamped) == nil { await load(around: clamped) } else { index = clamped }
    }

    func step(_ delta: Int) async {
        pause()
        await move(to: index + delta)
    }

    func stepSentence(_ delta: Int) async {
        pause()
        guard let token else { return }
        if delta < 0 {
            // Inside a sentence go to its start; at its start go to the previous sentence.
            if index > token.sentenceStart {
                await move(to: token.sentenceStart)
            } else if token.sentenceStart > 0 {
                await move(to: token.sentenceStart - 1)
                if let previous = self.token { await move(to: previous.sentenceStart) }
            }
        } else {
            await move(to: token.sentenceEnd + 1)
        }
    }

    /// The current sentence's tokens, when they are all inside the loaded window.
    var sentence: [RsvpToken] {
        guard let window, let token, token.sentenceStart >= window.start,
              token.sentenceEnd < window.start + window.tokens.count else { return [] }
        return (token.sentenceStart...token.sentenceEnd).compactMap(window.token)
    }
}

struct RsvpOverlay: View {
    let session: RsvpSession
    let theme: ReaderTheme
    let onClose: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let text = theme.ink
        VStack(spacing: 18) {
            Spacer()
            GeometryReader { geo in
                if let token = session.token {
                    RsvpWord(text: token.text, width: geo.size.width, color: text)
                }
            }
            .frame(height: 90)
            .overlay(alignment: .topLeading) {
                GeometryReader { geo in
                    Rectangle().fill(Theme.gold.opacity(0.6)).frame(width: 2, height: 14)
                        .position(x: geo.size.width * RsvpMath.focusAnchor, y: 0)
                }
            }
            sentenceStrip(color: text)
                .frame(height: 74, alignment: .top)
            if let message = session.message {
                Text(message).font(.callout).foregroundStyle(text.opacity(0.7)).multilineTextAlignment(.center)
            }
            Spacer()
            controls(color: text)
        }
        .padding(28)
        .background(theme.page)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.space) { session.togglePlay(); return .handled }
        .onKeyPress(.leftArrow) { Task { await session.step(-1) }; return .handled }
        .onKeyPress(.rightArrow) { Task { await session.step(1) }; return .handled }
        .onKeyPress(.upArrow) { Task { await session.stepSentence(-1) }; return .handled }
        .onKeyPress(.downArrow) { Task { await session.stepSentence(1) }; return .handled }
        .onKeyPress(.escape) { onClose(); return .handled }
        .onAppear { focused = true }
    }

    private func sentenceStrip(color: Color) -> some View {
        FlowLayout(spacing: 5, lineSpacing: 5) {
            ForEach(session.sentence, id: \.index) { token in
                Text(token.text)
                    .font(.system(size: 15))
                    .foregroundStyle(token.index == session.index ? color : color.opacity(0.45))
                    .padding(.horizontal, 2)
                    .background(token.index == session.index && !session.isPlaying ? Theme.gold.opacity(0.25) : .clear,
                                in: RoundedRectangle(cornerRadius: 3))
                    .onTapGesture { session.pause(); Task { await session.move(to: token.index) } }
            }
        }
        .frame(maxWidth: 720)
    }

    private func controls(color: Color) -> some View {
        HStack(spacing: 18) {
            Button { Task { await session.stepSentence(-1) } } label: { Image(systemName: "backward.end") }.help("Previous sentence")
            Button { Task { await session.step(-5) } } label: { Image(systemName: "gobackward.5") }.help("Back five words")
            Button { session.togglePlay() } label: {
                Image(systemName: session.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 34)
            }
            Button { Task { await session.step(5) } } label: { Image(systemName: "goforward.5") }.help("Forward five words")
            Button { Task { await session.stepSentence(1) } } label: { Image(systemName: "forward.end") }.help("Next sentence")
            Divider().frame(height: 22)
            Stepper(value: Binding(get: { session.wpm }, set: { session.wpm = RsvpMath.normalized($0) }),
                    in: RsvpMath.minWpm...RsvpMath.maxWpm, step: RsvpMath.wpmStep) {
                Text("\(session.wpm) wpm").monospacedDigit().foregroundStyle(color)
            }
            Spacer()
            if session.total > 0 {
                Text("\(session.index + 1) / \(session.total)").monospacedDigit().foregroundStyle(color.opacity(0.6))
            }
            Button("Back to Page", action: onClose)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(color)
        .overlay(alignment: .top) {
            if session.wpm >= 450 {
                Text("Comprehension may drop at high speeds.").font(.caption).foregroundStyle(color.opacity(0.5)).offset(y: -22)
            }
        }
    }
}

/// One word with its focus grapheme pinned to the anchor, shrunk so wide words never clip.
struct RsvpWord: View {
    let text: String
    let width: CGFloat
    let color: Color
    private static let baseSize: CGFloat = 52

    var body: some View {
        let parts = RsvpMath.focusParts(text)
        let font = PlatformFont.systemFont(ofSize: Self.baseSize, weight: .regular)
        func measure(_ s: String) -> Double { Double((s as NSString).size(withAttributes: [.font: font]).width) }
        let before = measure(parts.before), focus = measure(parts.focus), after = measure(parts.after)
        let scale = RsvpMath.wordScale(before: before, focus: focus, after: after, total: Double(width))
        let anchor = width * RsvpMath.focusAnchor
        let size = Self.baseSize * scale
        return ZStack {
            Text(parts.before).font(.system(size: size)).foregroundStyle(color).fixedSize()
                .position(x: anchor - CGFloat((focus / 2 + before / 2) * scale), y: 45)
            Text(parts.focus).font(.system(size: size, weight: .semibold)).foregroundStyle(Theme.gold).fixedSize()
                .position(x: anchor, y: 45)
            Text(parts.after).font(.system(size: size)).foregroundStyle(color).fixedSize()
                .position(x: anchor + CGFloat((focus / 2 + after / 2) * scale), y: 45)
        }
    }
}

