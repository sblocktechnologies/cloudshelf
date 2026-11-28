package com.sblock.cloudshelf.feature.books

import org.junit.Assert.*
import org.junit.Test

class RsvpReaderTest {
    @Test fun speedIsBoundedAndSnappedToReadableSteps() {
        assertEquals(100, normalizedRsvpWpm(-1))
        assertEquals(250, normalizedRsvpWpm(238))
        assertEquals(600, normalizedRsvpWpm(10_000))
    }

    @Test fun wordScalingKeepsBothSidesOfFocusInsideTheThirtyPercentAnchor() {
        val before = 180f
        val focus = 24f
        val after = 320f
        val width = 420f
        val scale = rsvpWordScale(before, focus, after, width)

        assertTrue((before + focus / 2) * scale <= width * RSVP_FOCUS_ANCHOR + .01f)
        assertTrue((after + focus / 2) * scale <= width * (1 - RSVP_FOCUS_ANCHOR) + .01f)
        assertEquals(1f, rsvpWordScale(80f, 20f, 160f, width), 0f)
    }

    @Test fun narrationCanDriveRsvpOnlyWhenTokenOrdinalsMatch() {
        val starts = longArrayOf(1_000, 2_000, 3_000)
        assertEquals(2_000L, rsvpNarrationPosition(starts, 3, 1))
        assertNull(rsvpNarrationPosition(starts, 4, 1))
        assertNull(rsvpNarrationPosition(starts, 3, 9))
        assertNull(rsvpNarrationPosition(null, 3, 1))
    }

    @Test fun punctuationAndStructureAddBoundedReadingTime() {
        fun token(weight: Int) = RsvpToken(0, "word", 0, 0, weight, 0, visualBreak = false)
        assertEquals(240L, rsvpDisplayMillis(token(0), 250))
        assertEquals(300L, rsvpDisplayMillis(token(1), 250))
        assertEquals(360L, rsvpDisplayMillis(token(2), 250))
        assertEquals(480L, rsvpDisplayMillis(token(3), 250))
        assertEquals(600L, rsvpDisplayMillis(token(4), 250))
    }

    @Test fun focusUsesAWholeGraphemeAndIgnoresOpeningPunctuation() {
        val ordinary = rsvpFocusParts("reading")
        assertEquals("re", ordinary.before)
        assertEquals("a", ordinary.focus)
        assertEquals("ding", ordinary.after)

        val quoted = rsvpFocusParts("“hello!”")
        assertTrue(quoted.before.startsWith("“"))
        assertTrue(quoted.focus.single().isLetter())

        val combining = rsvpFocusParts("e\u0301clair")
        assertFalse(combining.focus == "\u0301")
        assertEquals("e\u0301clair", combining.before + combining.focus + combining.after)
    }

    @Test fun windowDecoderAcceptsWebViewJsonStringAndBuildsSentenceContext() {
        val payload = """{"total":3,"start":0,"tokens":[
          {"index":0,"text":"One","sentenceStart":0,"sentenceEnd":2,"pauseWeight":0,"page":1},
          {"index":1,"text":"small","sentenceStart":0,"sentenceEnd":2,"pauseWeight":0,"page":1,"visualBreak":true},
          {"index":2,"text":"sentence.","sentenceStart":0,"sentenceEnd":2,"pauseWeight":4,"page":1}
        ]}""".trimIndent()
        val callbackValue = org.json.JSONObject.quote(payload)
        val window = decodeRsvpWindow(callbackValue)
        assertNotNull(window)
        val loaded = requireNotNull(window)
        assertEquals("One small sentence.", rsvpSentenceText(loaded, loaded.token(1)))
        assertEquals(1, loaded.token(2)?.page)
        assertTrue(loaded.token(1)?.visualBreak == true)
    }

    @Test fun decoderRejectsUnboundedOrMalformedPayloads() {
        assertNull(decodeRsvpWindow(null))
        assertNull(decodeRsvpWindow("{}"))
        assertNull(decodeRsvpWindow("""{"total":100001,"start":0,"tokens":[]}"""))
    }

    @Test fun scriptsReuseTheNarrationOrdinalIndexWithoutABridge() {
        val library = SharedReaderScript.library
        val rsvp = rsvpInstallScript()
        assertTrue(library.contains("window.__csNarrationWords = words"))
        assertTrue(library.contains("const pattern = /[\\p{L}\\p{N}_]+(?:[’'-][\\p{L}\\p{N}_]+)*/gu"))
        assertTrue(rsvp.startsWith(library))
        assertTrue(rsvp.endsWith(";CloudShelfReader.installRsvp()"))
        assertTrue(rsvp.contains("CloudShelfReader.installWordMarkup();"))
        assertTrue(rsvp.contains("window.__csRsvpWindow"))
        assertTrue(rsvp.contains("const grid = window.__csVerticalGrid"))
        assertTrue(rsvp.contains("Math.floor(distance / grid.stride)"))
        assertFalse(rsvp.contains("addJavascriptInterface"))
        assertFalse(rsvp.contains("http://"))
        assertFalse(rsvp.contains("https://"))
    }
}
