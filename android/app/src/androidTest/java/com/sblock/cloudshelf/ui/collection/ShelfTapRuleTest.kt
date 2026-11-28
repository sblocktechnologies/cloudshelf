package com.sblock.cloudshelf.ui.collection

import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Alignment
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.detail.MediaDetailLayout
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * One tap rule on every screen that shows spines or covers: the first tap selects and shows the
 * action row, a tap on the selected item does the filled button's action, a double tap does both,
 * Details is in the row, and a controller's confirm on a focused item starts it.
 */
@RunWith(AndroidJUnit4::class)
class ShelfTapRuleTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    private val events = mutableListOf<String>()
    private val actions = ShelfItemActions(onOpen = { events += "open ${it.id}" }, onDownload = { events += "download ${it.id}" })
    private val comics = (1..6).map { number ->
        MediaItem(
            id = "comic-$number", libraryId = "comics", kind = MediaKind.COMIC,
            title = "Comic $number", sortTitle = "$number", summary = null, description = null,
            artwork = emptyMap(), files = emptyList(), details = MediaDetails.Comic("Series", number.toDouble()),
        )
    }
    private val libraries = listOf(Library("comics", "Comics", MediaKind.COMIC))
    private val preferences by lazy {
        InstrumentationRegistry.getInstrumentation().targetContext.getSharedPreferences(IMMERSIVE_SHELF_PREFERENCES, 0)
    }

    @Before @After fun clearShelfSelection() {
        preferences.edit().clear().commit()
    }

    private fun show(content: @Composable () -> Unit) = compose.setContent {
        CloudShelfTheme {
            CompositionLocalProvider(LocalShelfItemActions provides actions) {
                Box(Modifier.width(400.dp).height(800.dp)) { content() }
            }
        }
    }

    private fun collapsed(item: MediaItem) = cardDescription(item) + ", activate to reveal cover"
    private fun revealed(item: MediaItem) = cardDescription(item) + ", cover revealed, activate again to read"
    private fun selectedCover(item: MediaItem) = cardDescription(item) + ", selected, activate again to read"

    private fun inDock(text: String) = compose.onNode(hasText(text) and hasAnyAncestor(hasTestTag("shelf-actions-dock")))

    /** Lets a following tap count as a new tap, not the second half of a double tap. */
    private fun pause() = Thread.sleep(500)

    @Test fun collectionsSpinesSelectThenReadAndOfferDetails() {
        show {
            CollectionsScreen(libraries, comics, emptyList(), refreshing = false, error = null, onRefresh = {}, onLibrary = {},
                onItem = { events += "details ${it.id}" })
        }
        compose.onNodeWithTag("shelf-actions-dock").assertDoesNotExist()
        compose.onNodeWithContentDescription(collapsed(comics[1])).performClick()
        compose.onNodeWithTag("shelf-actions-dock").assertIsDisplayed()
        inDock("Read").assertIsDisplayed()
        assertEquals(emptyList<String>(), events)

        compose.onNodeWithContentDescription(revealed(comics[1])).performClick()
        assertEquals(listOf("open comic-2"), events)
        inDock("Details").performClick()
        assertEquals(listOf("open comic-2", "details comic-2"), events)
        inDock("Read").performClick()
        assertEquals(listOf("open comic-2", "details comic-2", "open comic-2"), events)

        // Back clears the selection, and the row goes with it.
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithTag("shelf-actions-dock").assertDoesNotExist()
        compose.onNodeWithContentDescription(collapsed(comics[1])).assertIsDisplayed()
    }

    @Test fun collectionsCoversSelectThenReadAndADoubleTapDoesBoth() {
        show {
            CollectionsScreen(libraries, comics, emptyList(), refreshing = false, error = null, onRefresh = {}, onLibrary = {},
                onItem = { events += "details ${it.id}" })
        }
        compose.onNodeWithText("Covers").performClick()
        compose.onNodeWithContentDescription(cardDescription(comics[0])).performClick()
        compose.onNodeWithContentDescription(selectedCover(comics[0])).assertIsSelected()
        compose.onNodeWithTag("shelf-actions-dock").assertIsDisplayed()
        assertEquals(emptyList<String>(), events)
        compose.onNodeWithContentDescription(selectedCover(comics[0])).performClick()
        assertEquals(listOf("open comic-1"), events)

        pause()
        // A double tap on another cover selects it and reads it, once.
        compose.onNodeWithContentDescription(cardDescription(comics[2])).performTouchInput { doubleClick() }
        compose.waitForIdle()
        assertEquals(listOf("open comic-1", "open comic-3"), events)
        compose.onNodeWithContentDescription(selectedCover(comics[2])).assertIsSelected()
    }

    @Test fun aDoubleTapOnTheSelectedItemStartsItOnlyOnce() {
        show { TestShelf("Comics", "6", comics, LibraryLayout.SPINES, onOpen = { events += "open ${it.id}" }) }
        compose.onNodeWithContentDescription(collapsed(comics[0])).performClick()
        pause()
        compose.onNodeWithContentDescription(revealed(comics[0])).performTouchInput { doubleClick() }
        compose.waitForIdle()
        assertEquals(listOf("open comic-1"), events)
    }

    @Test fun aDoubleTapUnderTheRisingRowStillStartsTheItem() {
        show {
            val selection = rememberShelfSelection()
            ShelfSelectionHost(selection, comics, { events += "details ${it.id}" }, Modifier.fillMaxSize()) { primary, _ ->
                // The shelf sits at the very foot, where the row rises over it.
                Box(Modifier.fillMaxSize()) {
                    Box(Modifier.align(Alignment.BottomCenter)) {
                        CollectionShelf("Comics", "6", comics, LibraryLayout.COVERS, selection = selection, onPrimary = primary)
                    }
                }
            }
        }
        compose.onNodeWithContentDescription(cardDescription(comics[0])).performTouchInput { doubleClick() }
        compose.waitForIdle()
        assertEquals(listOf("open comic-1"), events)
        compose.onNodeWithTag("shelf-actions-dock").assertIsDisplayed()
    }

    @Test fun libraryCoverGridFollowsTheSameRule() {
        show { LibraryScreen(libraries.first(), comics, {}, { events += "details ${it.id}" }) }
        // Comic libraries open in covers.
        compose.onNodeWithContentDescription(cardDescription(comics[3])).performClick()
        compose.onNodeWithTag("shelf-actions-dock").assertIsDisplayed()
        inDock("Comic 4").assertIsDisplayed()
        assertEquals(emptyList<String>(), events)
        compose.onNodeWithContentDescription(selectedCover(comics[3])).performClick()
        inDock("Details").performClick()
        assertEquals(listOf("open comic-4", "details comic-4"), events)
    }

    @Test fun mainShelfSecondTapStartsAndADoubleTapOnAnotherSpineSelectsAndStarts() {
        show {
            ImmersiveShelfScreen(libraries, comics, false, onOpen = { events += "open ${it.id}" }, onDetails = { events += "details ${it.id}" })
        }
        compose.onNodeWithContentDescription(revealed(comics[0])).assertIsDisplayed()
        compose.onNodeWithContentDescription(revealed(comics[0])).performClick()
        assertEquals(listOf("open comic-1"), events)

        pause()
        compose.onNodeWithContentDescription(collapsed(comics[1])).performClick()
        assertEquals(listOf("open comic-1"), events)
        compose.onNodeWithContentDescription(revealed(comics[1])).assertIsDisplayed()
        pause()
        compose.onNodeWithContentDescription(collapsed(comics[2])).performTouchInput { doubleClick() }
        compose.waitForIdle()
        assertEquals(listOf("open comic-1", "open comic-3"), events)
    }

    @Test fun relatedItemsOnADetailsPageSelectFirst() {
        show {
            MediaDetailLayout(
                item = comics.first(), onBack = {}, byline = null, primary = null, facts = emptyList(),
                related = comics.drop(1), onRelated = { events += "details ${it.id}" },
            )
        }
        compose.onNodeWithTag("related-shelf").performScrollTo()
        compose.onNodeWithContentDescription(cardDescription(comics[1])).performClick()
        compose.onNodeWithTag("shelf-actions-dock").assertIsDisplayed()
        assertEquals(emptyList<String>(), events)
        inDock("Details").performClick()
        compose.onNodeWithContentDescription(selectedCover(comics[1])).performClick()
        assertEquals(listOf("details comic-2", "open comic-2"), events)
    }

    @OptIn(ExperimentalTestApi::class, androidx.compose.ui.ExperimentalComposeUiApi::class)
    @Test fun controllerFocusSelectsAndConfirmStarts() {
        var inputMode: androidx.compose.ui.input.InputModeManager? = null
        show {
            inputMode = androidx.compose.ui.platform.LocalInputModeManager.current
            LibraryScreen(libraries.first(), comics, {}, { events += "details ${it.id}" })
        }
        // A controller leaves touch mode; then focus moves to a cover.
        compose.runOnIdle { inputMode?.requestInputMode(androidx.compose.ui.input.InputMode.Keyboard) }
        compose.onNodeWithContentDescription(cardDescription(comics[4])).performSemanticsAction(SemanticsActions.RequestFocus)
        compose.onNodeWithTag("shelf-actions-dock").assertIsDisplayed()
        compose.onNodeWithContentDescription(selectedCover(comics[4])).assertIsSelected()
        assertEquals(emptyList<String>(), events)

        compose.onNodeWithContentDescription(selectedCover(comics[4])).performKeyInput { pressKey(Key.ButtonA) }
        assertEquals(listOf("open comic-5"), events)
        pause()
        compose.onNodeWithContentDescription(selectedCover(comics[4])).performKeyInput { pressKey(Key.Enter) }
        assertEquals(listOf("open comic-5", "open comic-5"), events)
    }
}
