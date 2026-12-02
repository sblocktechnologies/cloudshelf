import Foundation
import SwiftUI
import Testing
@testable import CloudShelf

/// What Android's `RsvpReaderScreenTest` checks, on the screen's rules: no device UI is needed.
struct RsvpScreenTests {
    /// The focus grapheme's centre is within 2 points of 30 percent of the width, and neither side clips.
    @Test(arguments: [
        "clear",
        "a",
        "counterrevolutionaries,",
        "Donaudampfschifffahrtsgesellschaftskapitän",
        "“hello!”",
        "(¿qué?)",
        "…",
        "e\u{0301}clair",
        "日本語の文章です。",
    ])
    func focusStaysOnTheThirtyPercentAnchor(word: String) {
        for width in [320.0, 430.0, 744.0, 1024.0] {
            for sansSerif in [false, true] {
                let layout = RsvpScreenRules.wordLayout(text: word, width: width, sansSerif: sansSerif)
                let anchor = width * RsvpMath.focusAnchor
                #expect(abs(layout.focusCentre - anchor) <= 2, "\(word) at \(width)")
                #expect(layout.beforeWidth <= layout.beforeSlot + 1, "\(word) clips on the left at \(width)")
                #expect(layout.afterStart + layout.afterWidth <= width + 1, "\(word) clips on the right at \(width)")
                #expect(layout.scale > 0 && layout.scale <= 1)
                #expect(layout.fontSize == max(RsvpMath.baseFontSize(for: word) * layout.scale, 1))
                #expect(layout.before + layout.focus + layout.after == word)
            }
        }
    }

    @Test func shortWordsKeepTheirBaseSizeAndLongWordsShrink() {
        let short = RsvpScreenRules.wordLayout(text: "clear", width: 430, sansSerif: false)
        #expect(short.scale == 1 && short.fontSize == 68)
        #expect(short.before == "c" && short.focus == "l" && short.after == "ear")
        let long = RsvpScreenRules.wordLayout(text: "Donaudampfschifffahrtsgesellschaftskapitän", width: 430, sansSerif: false)
        #expect(long.scale < 1 && long.fontSize < 38)
        // Opening punctuation is never the focus.
        let quoted = RsvpScreenRules.wordLayout(text: "“hello!”", width: 430, sansSerif: true)
        #expect(quoted.before == "“h" && quoted.focus == "e" && quoted.after == "llo!”")
    }

    /// Android's `sentenceLengthDoesNotMoveTheRapidWordVertically`: the strip's height never follows
    /// its text, so the word above it stays put.
    @Test func sentenceStripIsAlwaysThreeLinesHigh() {
        #expect(RsvpScreenRules.sentenceLines == 3)
        #expect(RsvpScreenRules.sentenceLineHeight == 18)
        #expect(RsvpScreenRules.sentenceStripHeight == 54)
    }

    /// Android's `sentenceContextRemainsAvailableDuringPlayback`: the strip's text is the sentence.
    @Test func sentenceStripShowsTheWholeSentence() {
        let tokens = [
            RsvpToken(index: 0, text: "One", sentenceStart: 0, sentenceEnd: 2, pauseWeight: 0, page: 0, visualBreak: false),
            RsvpToken(index: 1, text: "clear", sentenceStart: 0, sentenceEnd: 2, pauseWeight: 0, page: 0, visualBreak: false),
            RsvpToken(index: 2, text: "sentence.", sentenceStart: 0, sentenceEnd: 2, pauseWeight: 3, page: 0, visualBreak: false),
        ]
        let window = RsvpWindow(total: tokens.count, start: 0, tokens: tokens)
        #expect(RsvpMath.sentenceText(window: window, token: tokens[1]) == "One clear sentence.")
    }

    @Test func wordLinksCarryTheTokenIndex() throws {
        let url = try #require(RsvpScreenRules.wordLink(120))
        #expect(RsvpScreenRules.wordIndex(from: url) == 120)
        #expect(RsvpScreenRules.wordIndex(from: try #require(URL(string: "https://example.com/120"))) == nil)
        #expect(RsvpScreenRules.wordIndex(from: try #require(URL(string: "cloudshelf-rsvp:word"))) == nil)
    }

    @Test func speedLabels() {
        #expect(RsvpScreenRules.speedLabel(wpm: 250) == "250 WPM")
        #expect(RsvpScreenRules.speedLabel(wpm: 600) == "600 WPM")
        #expect(RsvpScreenRules.narrationSpeedLabel(1.5) == "1.5x")
        #expect(RsvpScreenRules.narrationSpeedLabel(1) == "1.0x")
        #expect(RsvpScreenRules.narrationSpeedLabel(3) == "3.0x")
    }

    @Test func narrationSpeedStepsOneEntryAndHoldsAtTheEnds() {
        #expect(RsvpScreenRules.narrationSpeeds == [0.5, 1.0, 1.5, 2.0, 2.5, 3.0])
        #expect(RsvpScreenRules.steppedNarrationSpeed(1.5, by: 1) == 2.0)
        #expect(RsvpScreenRules.steppedNarrationSpeed(1.5, by: -1) == 1.0)
        #expect(RsvpScreenRules.steppedNarrationSpeed(0.5, by: -1) == 0.5)
        #expect(RsvpScreenRules.steppedNarrationSpeed(3.0, by: 1) == 3.0)
        // A speed that is not in the list counts as 1.0.
        #expect(RsvpScreenRules.narrationSpeedIndex(1.25) == 1)
        #expect(RsvpScreenRules.steppedNarrationSpeed(1.25, by: 1) == 1.5)
        #expect(RsvpScreenRules.steppedNarrationSpeed(1.25, by: -1) == 0.5)
        // A Float speed widened to Double is still found.
        #expect(RsvpScreenRules.narrationSpeedIndex(Double(Float(2.5))) == 4)
    }

    @Test func descriptionsFollowAndroid() {
        #expect(RsvpScreenRules.playDescription(listening: false, playing: false) == "Play rapid reader")
        #expect(RsvpScreenRules.playDescription(listening: false, playing: true) == "Pause rapid reader")
        #expect(RsvpScreenRules.playDescription(listening: true, playing: false) == "Resume narration")
        #expect(RsvpScreenRules.playDescription(listening: true, playing: true) == "Pause narration")
        let token = RsvpToken(index: 0, text: "“Hello,", sentenceStart: 0, sentenceEnd: 0, pauseWeight: 2, page: 0, visualBreak: false)
        #expect(RsvpScreenRules.wordDescription(token) == "Current word “Hello,")
        #expect(RsvpScreenRules.wordDescription(nil) == "Rapid reader is loading")
    }

    @Test func comprehensionWarningShowsAboveFourHundredWhenNotListening() {
        #expect(!RsvpScreenRules.showsWarning(listening: false, wpm: 400))
        #expect(RsvpScreenRules.showsWarning(listening: false, wpm: 425))
        #expect(!RsvpScreenRules.showsWarning(listening: true, wpm: 600))
    }

    @Test func hardwareKeys() {
        #expect(RsvpScreenRules.key(for: KeyEquivalent.space.character) == .toggle)
        #expect(RsvpScreenRules.key(for: KeyEquivalent.return.character) == .toggle)
        #expect(RsvpScreenRules.key(for: KeyEquivalent.leftArrow.character) == .back5)
        #expect(RsvpScreenRules.key(for: KeyEquivalent.rightArrow.character) == .forward5)
        #expect(RsvpScreenRules.key(for: KeyEquivalent.pageUp.character) == .previousSentence)
        #expect(RsvpScreenRules.key(for: KeyEquivalent.pageDown.character) == .nextSentence)
        #expect(RsvpScreenRules.key(for: "-") == .slower)
        #expect(RsvpScreenRules.key(for: "+") == .faster)
        #expect(RsvpScreenRules.key(for: "=") == .faster)
        #expect(RsvpScreenRules.key(for: "a") == nil)
        #expect(RsvpScreenRules.key(for: KeyEquivalent.upArrow.character) == nil)
        #expect(RsvpScreenRules.key(for: KeyEquivalent.escape.character) == nil)
    }
}
