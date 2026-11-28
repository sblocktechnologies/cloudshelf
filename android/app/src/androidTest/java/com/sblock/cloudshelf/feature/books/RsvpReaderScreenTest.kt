package com.sblock.cloudshelf.feature.books

import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test

class RsvpReaderScreenTest {
    @get:Rule val compose = createComposeRule()

    @Test fun sentenceContextRemainsAvailableDuringPlayback() {
        val tokens = listOf(
            RsvpToken(0, "One", 0, 2, 0, 0, false),
            RsvpToken(1, "clear", 0, 2, 0, 0, false),
            RsvpToken(2, "sentence.", 0, 2, 3, 0, false),
        )
        compose.setContent {
            MaterialTheme {
                RsvpReaderScreen(
                    token = tokens[1],
                    window = RsvpWindow(tokens.size, 0, tokens),
                    settings = ReaderSettings(),
                    loading = false,
                    playing = true,
                    listening = false,
                    narrationSpeed = 1f,
                    message = null,
                    illustrated = false,
                    onTogglePlayback = {},
                    onMoveWords = {},
                    onMoveSentence = {},
                    onChangeSpeed = {},
                    onChangeNarrationSpeed = {},
                    onKeyCode = { false },
                )
            }
        }

        compose.onNodeWithText("One clear sentence.").assertExists()
        compose.onNodeWithContentDescription("Current sentence. Tap a word to pause and move to it.").assertExists()
        val root = compose.onRoot().fetchSemanticsNode().boundsInRoot
        val focus = compose.onNodeWithTag("rsvp-focus", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        assertEquals(root.left + root.width * RSVP_FOCUS_ANCHOR, focus.center.x, 2f)
    }

    @Test fun sentenceLengthDoesNotMoveTheRapidWordVertically() {
        val short = listOf(RsvpToken(0, "Short.", 0, 0, 3, 0, false))
        val long = List(24) { index ->
            RsvpToken(index, if (index == 23) "context." else "context", 0, 23, if (index == 23) 3 else 0, 0, false)
        }
        var token by mutableStateOf(short.first())
        var window by mutableStateOf(RsvpWindow(1, 0, short))
        compose.setContent {
            MaterialTheme {
                RsvpReaderScreen(
                    token = token,
                    window = window,
                    settings = ReaderSettings(),
                    loading = false,
                    playing = true,
                    listening = false,
                    narrationSpeed = 1f,
                    message = null,
                    illustrated = false,
                    onTogglePlayback = {},
                    onMoveWords = {},
                    onMoveSentence = {},
                    onChangeSpeed = {},
                    onChangeNarrationSpeed = {},
                    onKeyCode = { false },
                )
            }
        }
        val shortY = compose.onNodeWithTag("rsvp-focus", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.center.y
        compose.runOnIdle {
            window = RsvpWindow(long.size, 0, long)
            token = long[12]
        }
        val longY = compose.onNodeWithTag("rsvp-focus", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.center.y
        assertEquals(shortY, longY, 1f)
    }
}
