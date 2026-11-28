package com.sblock.cloudshelf.ui.collection

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeLeft
import androidx.compose.ui.test.swipeRight
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.junit.Assert.assertTrue
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class InteractiveSpineShelfTest {
    @get:Rule val compose = createComposeRule()
    private val editions = (1..64).map { number ->
        MediaItem(
            id = "edition-$number", libraryId = "comics", kind = MediaKind.COMIC,
            title = "Edition $number", sortTitle = "$number", summary = null,
            description = null, artwork = emptyMap(), files = emptyList(),
            details = MediaDetails.Comic("Series", null),
        )
    }

    @Test fun homeSpineFirstTapRevealsSecondTapOpensAndFinalEditionIsReachable() {
        val opened = mutableListOf<String>()
        val detailed = mutableListOf<String>()
        compose.setContent {
            CloudShelfTheme {
                TestShelf("Comics", "64 editions", editions, LibraryLayout.SPINES, onOpen = { opened += it.id }, onDetails = { detailed += it.id })
            }
        }
        val first = editions.first()
        compose.onNodeWithContentDescription(collapsed(first)).performClick()
        compose.onNodeWithContentDescription(revealed(first)).assertIsDisplayed()
        assertEquals(emptyList<String>(), opened)
        compose.onNodeWithContentDescription(revealed(first)).performClick()
        assertEquals(listOf(first.id), opened)

        compose.onNodeWithTag("spine-shelf").performSemanticsAction(SemanticsActions.ScrollBy) { it(5_000f, 0f) }
        compose.waitForIdle()
        val scrollPosition = compose.onNodeWithTag("spine-shelf").fetchSemanticsNode()
            .config[SemanticsProperties.HorizontalScrollAxisRange].value()
        assertTrue("Accessibility scroll did not move the shelf", scrollPosition > 0f)

        val last = editions.last()
        compose.onNodeWithTag("spine-shelf").performScrollToIndex(editions.lastIndex)
        compose.onNodeWithContentDescription(collapsed(last)).performClick()
        compose.onNodeWithContentDescription(revealed(last)).assertIsDisplayed()
        Thread.sleep(500) // Past the double-tap window, so this tap is a fresh one.
        compose.onNodeWithContentDescription(revealed(last)).performClick()
        assertEquals(listOf(first.id, last.id), opened)
        assertEquals(emptyList<String>(), detailed)
    }

    @Test fun dragBrowsesBeyondTheOldCapAndReversesWithoutOpeningDetails() {
        var opened = false
        compose.setContent {
            CloudShelfTheme {
                TestShelf("Comics", "64 editions", editions, LibraryLayout.SPINES, onOpen = { opened = true }, onDetails = { opened = true })
            }
        }
        repeat(12) { compose.onNodeWithTag("spine-shelf").performTouchInput { swipeLeft() }; compose.waitForIdle() }
        compose.onNodeWithContentDescription(revealed(editions.last())).assertIsDisplayed()
        repeat(12) { compose.onNodeWithTag("spine-shelf").performTouchInput { swipeRight() }; compose.waitForIdle() }
        compose.onNodeWithContentDescription(revealed(editions.first())).assertIsDisplayed()
        assertEquals(false, opened)
    }

    @Test fun middleSelectionStaysCenteredWhileItsCoverUnfolds() {
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(360.dp)) {
                    TestShelf("Comics", "64 editions", editions, LibraryLayout.SPINES)
                }
            }
        }
        val middle = editions[31]
        compose.onNodeWithTag("spine-shelf").performScrollToIndex(31)
        compose.onNodeWithContentDescription(collapsed(middle)).performClick()
        val revealed = compose.onNodeWithContentDescription(revealed(middle)).assertIsDisplayed()

        compose.waitUntil(5_000) {
            val shelfCenter = compose.onNodeWithTag("spine-shelf").fetchSemanticsNode().boundsInRoot.center.x
            val coverCenter = revealed.fetchSemanticsNode().boundsInRoot.center.x
            kotlin.math.abs(shelfCenter - coverCenter) <= 2f
        }
    }

    @Test fun librarySpinesAlsoRevealBeforeOpening() {
        val opened = mutableListOf<String>()
        compose.setContent {
            CloudShelfTheme {
                androidx.compose.runtime.CompositionLocalProvider(LocalShelfItemActions provides ShelfItemActions(onOpen = { opened += it.id })) {
                    LibraryScreen(Library("comics", "Comics", MediaKind.COMIC), editions, {}, { opened += "details:" + it.id })
                }
            }
        }
        // Comic libraries open in covers; use their Spines control.
        compose.onNodeWithText("Spines").performClick()
        compose.onNodeWithContentDescription(collapsed(editions.first())).performClick()
        compose.onNodeWithContentDescription(revealed(editions.first())).assertIsDisplayed()
        assertEquals(emptyList<String>(), opened)
        compose.onNodeWithContentDescription(revealed(editions.first())).performClick()
        assertEquals(listOf(editions.first().id), opened)
    }

    @Test fun all256ItemsRemainReachableInBothDirectionsAndDoNotOpenOnFirstActivation() {
        val large = (1..256).map { editions.first().copy(id = "large-$it", title = "Edition $it") }
        var opened = 0
        compose.setContent {
            CloudShelfTheme { TestShelf("Large", "256 editions", large, LibraryLayout.SPINES, onOpen = { opened++ }, onDetails = { opened++ }) }
        }
        for (index in listOf(0, 127, 255, 127, 0)) {
            compose.onNodeWithTag("spine-shelf").performScrollToIndex(index)
            compose.onNodeWithContentDescription(collapsed(large[index])).performClick()
            compose.onNodeWithContentDescription(revealed(large[index])).assertIsDisplayed()
            assertEquals(0, opened)
        }
    }

    @Test fun resizingTheShelfKeepsTheSelectedLastEditionVisible() {
        var width by mutableStateOf(360.dp)
        var opened = false
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(width)) {
                    TestShelf("Resize", "64 editions", editions, LibraryLayout.SPINES, onOpen = { opened = true }, onDetails = { opened = true })
                }
            }
        }
        val last = editions.last()
        compose.onNodeWithTag("spine-shelf").performScrollToIndex(editions.lastIndex)
        compose.onNodeWithContentDescription(collapsed(last)).performClick()
        compose.runOnIdle { width = 240.dp }
        compose.onNodeWithContentDescription(revealed(last)).assertIsDisplayed()
        compose.runOnIdle { width = 360.dp }
        compose.onNodeWithContentDescription(revealed(last)).assertIsDisplayed()
        assertEquals(false, opened)
    }

    @Test fun shortLibraryViewCanScrollVerticallyToTheShelf() {
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.height(340.dp)) {
                    LibraryScreen(Library("comics", "Comics", MediaKind.COMIC), editions, {}, {})
                }
            }
        }
        compose.onNodeWithText("Spines").performClick()
        compose.onNodeWithTag("spine-shelf").performScrollTo().assertIsDisplayed()
        compose.onNodeWithContentDescription(collapsed(editions.first())).performClick()
        compose.onNodeWithContentDescription(revealed(editions.first())).assertIsDisplayed()
    }

    private fun collapsed(item: MediaItem) = cardDescription(item) + ", activate to reveal cover"
    private fun revealed(item: MediaItem) = cardDescription(item) + ", cover revealed, activate again to read"
}
