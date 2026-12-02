import Foundation
import Testing
@testable import CloudShelf

/// Android's `RsvpReaderTest`, with the same inputs and expected values, plus the decoder's bounds.
struct RsvpRuleTests {
    private func token(_ index: Int = 0, _ text: String = "word", start: Int = 0, end: Int = 0, weight: Int = 0) -> RsvpToken {
        RsvpToken(index: index, text: text, sentenceStart: start, sentenceEnd: end, pauseWeight: weight, page: 0, visualBreak: false)
    }

    private func windowJSON(total: Int = 3, start: Int = 0, tokens: [String]) -> String {
        "{\"total\":\(total),\"start\":\(start),\"tokens\":[\(tokens.joined(separator: ","))]}"
    }

    private func tokenJSON(_ index: Int, text: String = "\"word\"", start: Int = 0, end: Int = 2, extra: String = "") -> String {
        "{\"index\":\(index),\"text\":\(text),\"sentenceStart\":\(start),\"sentenceEnd\":\(end),\"pauseWeight\":0,\"page\":1\(extra)}"
    }

    @Test func speedIsBoundedAndSnappedToReadableSteps() {
        #expect(RsvpMath.normalized(-1) == 100)
        #expect(RsvpMath.normalized(238) == 250)
        #expect(RsvpMath.normalized(10_000) == 600)
    }

    @Test func wordScalingKeepsBothSidesOfFocusInsideTheThirtyPercentAnchor() {
        let before = 180.0, focus = 24.0, after = 320.0, width = 420.0
        let scale = RsvpMath.wordScale(before: before, focus: focus, after: after, total: width)
        #expect((before + focus / 2) * scale <= width * RsvpMath.focusAnchor + 0.01)
        #expect((after + focus / 2) * scale <= width * (1 - RsvpMath.focusAnchor) + 0.01)
        #expect(RsvpMath.wordScale(before: 80, focus: 20, after: 160, total: width) == 1)
        #expect(RsvpMath.wordScale(before: 80, focus: 20, after: 160, total: 0) == 1)
    }

    @Test func narrationCanDriveRsvpOnlyWhenTokenOrdinalsMatch() {
        let starts: [Int64] = [1_000, 2_000, 3_000]
        #expect(RsvpMath.narrationPosition(wordStartsMs: starts, total: 3, index: 1) == 2_000)
        #expect(RsvpMath.narrationPosition(wordStartsMs: starts, total: 4, index: 1) == nil)
        #expect(RsvpMath.narrationPosition(wordStartsMs: starts, total: 3, index: 9) == nil)
        #expect(RsvpMath.narrationPosition(wordStartsMs: nil, total: 3, index: 1) == nil)
        #expect(RsvpMath.narrationPosition(wordStartsMs: starts, total: nil, index: 1) == nil)
        #expect(RsvpMath.narrationPosition(wordStartsMs: starts, total: 3, index: -1) == nil)
    }

    @Test func punctuationAndStructureAddBoundedReadingTime() {
        #expect(RsvpMath.displayMillis(token(weight: 0), wpm: 250) == 240)
        #expect(RsvpMath.displayMillis(token(weight: 1), wpm: 250) == 300)
        #expect(RsvpMath.displayMillis(token(weight: 2), wpm: 250) == 360)
        #expect(RsvpMath.displayMillis(token(weight: 3), wpm: 250) == 480)
        #expect(RsvpMath.displayMillis(token(weight: 4), wpm: 250) == 600)
    }

    @Test func focusUsesAWholeGraphemeAndIgnoresOpeningPunctuation() {
        let ordinary = RsvpMath.focusParts("reading")
        #expect(ordinary.before == "re")
        #expect(ordinary.focus == "a")
        #expect(ordinary.after == "ding")

        let quoted = RsvpMath.focusParts("“hello!”")
        #expect(quoted.before.hasPrefix("“"))
        #expect(quoted.focus.count == 1 && quoted.focus.first?.isLetter == true)

        let combining = RsvpMath.focusParts("e\u{0301}clair")
        #expect(combining.focus != "\u{0301}")
        // Six graphemes with a letter: floor(6 × 0.35) = 2 picks "l", and the accent stays on its "e".
        #expect(combining.focus == "l")
        #expect(combining.before.unicodeScalars.elementsEqual("e\u{0301}c".unicodeScalars))
        #expect((combining.before + combining.focus + combining.after).unicodeScalars.elementsEqual("e\u{0301}clair".unicodeScalars))
    }

    /// Java's `Character.isLetterOrDigit` takes letters and decimal digits only.
    @Test func focusCountsLettersAndDecimalDigitsOnly() {
        #expect(RsvpMath.isLetterOrDigit("a") && RsvpMath.isLetterOrDigit("7") && RsvpMath.isLetterOrDigit("猫"))
        #expect(!RsvpMath.isLetterOrDigit("①") && !RsvpMath.isLetterOrDigit("½") && !RsvpMath.isLetterOrDigit("\u{0301}"))
        // "①" is no letter, so the lexical graphemes are a, b, c and floor(3 × 0.35) = 1 picks "b".
        let parts = RsvpMath.focusParts("①abc")
        #expect(parts.before == "①a" && parts.focus == "b" && parts.after == "c")
        #expect(RsvpMath.focusParts("…!").focus == "…")
    }

    @Test func windowDecoderAcceptsWebViewJsonStringAndBuildsSentenceContext() throws {
        let payload = """
        {"total":3,"start":0,"tokens":[
          {"index":0,"text":"One","sentenceStart":0,"sentenceEnd":2,"pauseWeight":0,"page":1},
          {"index":1,"text":"small","sentenceStart":0,"sentenceEnd":2,"pauseWeight":0,"page":1,"visualBreak":true},
          {"index":2,"text":"sentence.","sentenceStart":0,"sentenceEnd":2,"pauseWeight":4,"page":1}
        ]}
        """
        // Android's WebView returns the string JSON-quoted; WebKit returns it plain. Both decode.
        let quoted = try #require(String(data: JSONSerialization.data(withJSONObject: payload, options: .fragmentsAllowed), encoding: .utf8))
        for value in [quoted, payload] {
            let loaded = try #require(RsvpMath.decodeWindow(value))
            #expect(RsvpMath.sentenceText(window: loaded, token: loaded.token(1)) == "One small sentence.")
            #expect(RsvpMath.sentenceTokens(window: loaded, token: loaded.token(1)).map(\.index) == [0, 1, 2])
            #expect(loaded.token(2)?.page == 1)
            #expect(loaded.token(2)?.pauseWeight == 4)
            #expect(loaded.token(1)?.visualBreak == true)
            #expect(loaded.token(0)?.visualBreak == false)
        }
    }

    @Test func decoderRejectsUnboundedOrMalformedPayloads() {
        #expect(RsvpMath.decodeWindow(nil) == nil)
        #expect(RsvpMath.decodeWindow("{}") == nil)
        #expect(RsvpMath.decodeWindow(#"{"total":100001,"start":0,"tokens":[]}"#) == nil)
        #expect(RsvpMath.decodeWindow("") == nil)
        #expect(RsvpMath.decodeWindow("null") == nil)
        #expect(RsvpMath.decodeWindow("[]") == nil)
        #expect(RsvpMath.decodeWindow(#"{"total":0,"start":0,"tokens":[]}"#) == nil)
        #expect(RsvpMath.decodeWindow(#"{"total":3,"start":3,"tokens":[]}"#) == nil)
        #expect(RsvpMath.decodeWindow(#"{"total":3,"start":-1,"tokens":[]}"#) == nil)
        #expect(RsvpMath.decodeWindow(#"{"total":3,"start":0}"#) == nil)
        // An empty window inside the bounds is accepted, as on Android.
        #expect(RsvpMath.decodeWindow(#"{"total":100000,"start":99999,"tokens":[]}"#)?.tokens.isEmpty == true)
    }

    @Test func decoderChecksEveryToken() {
        #expect(RsvpMath.decodeWindow(windowJSON(tokens: [tokenJSON(0), tokenJSON(1), tokenJSON(2)]))?.tokens.count == 3)
        // Indices must run on from start, and stay below total.
        #expect(RsvpMath.decodeWindow(windowJSON(tokens: [tokenJSON(0), tokenJSON(2)])) == nil)
        #expect(RsvpMath.decodeWindow(windowJSON(start: 1, tokens: [tokenJSON(0)])) == nil)
        #expect(RsvpMath.decodeWindow(windowJSON(total: 2, tokens: [tokenJSON(0, end: 1), tokenJSON(1, end: 1), tokenJSON(2, end: 1)])) == nil)
        // Blank text, and a missing field.
        #expect(RsvpMath.decodeWindow(windowJSON(tokens: [tokenJSON(0, text: "\" \\t\\u00a0\"")])) == nil)
        #expect(RsvpMath.decodeWindow(windowJSON(tokens: [tokenJSON(0, text: "\"\"")])) == nil)
        #expect(RsvpMath.decodeWindow(windowJSON(tokens: [#"{"index":0,"text":"word","sentenceStart":0,"sentenceEnd":0,"pauseWeight":0}"#])) == nil)
        // The token must sit inside its sentence.
        #expect(RsvpMath.decodeWindow(windowJSON(tokens: [tokenJSON(0, start: 1, end: 2)])) == nil)
        #expect(RsvpMath.decodeWindow(windowJSON(tokens: [tokenJSON(0), tokenJSON(1, start: 0, end: 0)])) == nil)
    }

    @Test func decoderBoundsTokenValues() throws {
        let long = String(repeating: "a", count: 600)
        let json = #"{"total":2,"start":0,"tokens":[{"index":0,"text":"\#(long)","sentenceStart":-4,"sentenceEnd":99,"pauseWeight":9,"page":-3}]}"#
        let token = try #require(RsvpMath.decodeWindow(json)?.token(0))
        #expect(token.text.utf16.count == 512)
        #expect(token.sentenceStart == 0 && token.sentenceEnd == 1)
        #expect(token.pauseWeight == 4 && token.page == 0)
        #expect(token.visualBreak == false)

        let item = { (index: Int) in self.tokenJSON(index, end: 599) }
        #expect(RsvpMath.decodeWindow(windowJSON(total: 600, tokens: (0..<512).map(item)))?.tokens.count == 512)
        #expect(RsvpMath.decodeWindow(windowJSON(total: 600, tokens: (0..<513).map(item))) == nil)
    }

    @Test func installDecoderFollowsAndroid() {
        #expect(RsvpMath.decodeInstall(#"{"count":8,"visible":3}"#).map { [$0.count, $0.visible] } == [8, 3])
        #expect(RsvpMath.decodeInstall(#""{\"count\":8,\"visible\":3}""#).map { [$0.count, $0.visible] } == [8, 3])
        // The visible word is held inside the chapter.
        #expect(RsvpMath.decodeInstall(#"{"count":8,"visible":40}"#)?.visible == 7)
        #expect(RsvpMath.decodeInstall(#"{"count":8,"visible":-2}"#)?.visible == 0)
        #expect(RsvpMath.decodeInstall(#"{"count":0,"visible":0}"#).map { [$0.count, $0.visible] } == [0, 0])
        #expect(RsvpMath.decodeInstall(#"{"error":"too-many-words"}"#) == nil)
        #expect(RsvpMath.decodeInstall(#"{"count":8,"visible":3,"error":null}"#) == nil)
        #expect(RsvpMath.decodeInstall(#"{"count":8}"#) == nil)
        #expect(RsvpMath.decodeInstall(nil) == nil)
        #expect(RsvpMath.decodeInstall("null") == nil)
        #expect(RsvpMath.decodeInstall("") == nil)
    }

    @Test func sentenceIsEmptyWhenItLeavesTheLoadedWindow() {
        let tokens = [token(4, "inside", start: 3, end: 5), token(5, "the", start: 3, end: 5), token(6, "next.", start: 6, end: 6)]
        let window = RsvpWindow(total: 10, start: 4, tokens: tokens)
        #expect(RsvpMath.sentenceTokens(window: window, token: tokens[0]).isEmpty)
        #expect(RsvpMath.sentenceTokens(window: window, token: tokens[2]).map(\.text) == ["next."])
        #expect(RsvpMath.sentenceTokens(window: window, token: token(9, "far", start: 7, end: 9)).isEmpty)
        #expect(RsvpMath.sentenceTokens(window: nil, token: tokens[2]).isEmpty)
        #expect(RsvpMath.sentenceTokens(window: window, token: nil).isEmpty)
        #expect(RsvpMath.sentenceText(window: window, token: nil).isEmpty)
    }

    @Test func wordSizeFollowsItsLength() {
        #expect(RsvpMath.baseFontSize(for: nil) == 58)
        #expect(RsvpMath.baseFontSize(for: "") == 68)
        #expect(RsvpMath.baseFontSize(for: String(repeating: "a", count: 12)) == 68)
        #expect(RsvpMath.baseFontSize(for: String(repeating: "a", count: 13)) == 52)
        #expect(RsvpMath.baseFontSize(for: String(repeating: "a", count: 20)) == 52)
        #expect(RsvpMath.baseFontSize(for: String(repeating: "a", count: 21)) == 38)
        // Kotlin counts UTF-16 units: seven emoji outside the BMP are 14 units.
        #expect(RsvpMath.baseFontSize(for: String(repeating: "😀", count: 7)) == 52)
    }

    @Test func scriptsReuseTheNarrationOrdinalIndexWithoutABridge() {
        let library = ReaderEngine.library
        #expect(library.contains("window.__csNarrationWords = words"))
        #expect(library.contains("const pattern = /[\\p{L}\\p{N}_]+(?:[’'-][\\p{L}\\p{N}_]+)*/gu"))
        #expect(library.contains("CloudShelfReader.installWordMarkup();"))
        #expect(library.contains("window.__csRsvpWindow"))
        #expect(library.contains("const grid = window.__csVerticalGrid"))
        #expect(library.contains("Math.floor(distance / grid.stride)"))
        #expect(!library.contains("addJavascriptInterface"))
        #expect(!library.contains("http://"))
        #expect(!library.contains("https://"))
    }
}
