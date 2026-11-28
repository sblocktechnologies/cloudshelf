package com.sblock.cloudshelf.ui.collection

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.down
import androidx.compose.ui.test.moveTo
import androidx.compose.ui.test.up
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ImmersiveShelfScreenTest {
    @get:Rule val compose = createComposeRule()

    private val preferences by lazy {
        InstrumentationRegistry.getInstrumentation().targetContext
            .getSharedPreferences(IMMERSIVE_SHELF_PREFERENCES, 0)
    }
    private val libraries = listOf(Library("comics", "Comics", MediaKind.COMIC))
    private val editions = (1..64).map { number ->
        MediaItem(
            id = "edition-$number",
            libraryId = "comics",
            kind = MediaKind.COMIC,
            title = "Edition $number",
            sortTitle = number.toString().padStart(3, '0'),
            summary = null,
            description = null,
            artwork = emptyMap(),
            files = emptyList(),
            details = MediaDetails.Comic("Series", number.toDouble()),
        )
    }

    @Before fun clearSelection() {
        preferences.edit().clear().commit()
    }

    @After fun removeSelection() {
        preferences.edit().clear().commit()
    }

    @Test fun defaultSelectionOffersOpenDetailsAndDoubleTapOpen() {
        val opened = mutableListOf<String>()
        val detailed = mutableListOf<String>()
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(400.dp).height(760.dp)) {
                    ImmersiveShelfScreen(
                        libraries = libraries,
                        allItems = editions.take(3),
                        refreshing = false,
                        onOpen = { opened += it.id },
                        onDetails = { detailed += it.id },
                    )
                }
            }
        }

        val first = editions.first()
        val revealed = cardDescription(first) + ", cover revealed, activate again to read"
        compose.onNodeWithContentDescription(revealed).assertIsDisplayed()
        compose.onNodeWithText("Read").performClick()
        compose.onNodeWithText("Details").performClick()
        compose.onNodeWithContentDescription(revealed).performTouchInput { doubleClick() }

        assertEquals(listOf(first.id, first.id), opened)
        assertEquals(listOf(first.id), detailed)
    }

    @Test fun tappingASpineSelectsAndPersistsIt() {
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(400.dp).height(760.dp)) {
                    ImmersiveShelfScreen(libraries, editions.take(3), false, onOpen = {}, onDetails = {})
                }
            }
        }

        val second = editions[1]
        compose.onNodeWithContentDescription(cardDescription(second) + ", activate to reveal cover").performClick()
        val cover = compose.onNodeWithContentDescription(
            cardDescription(second) + ", cover revealed, activate again to read",
        ).assertIsDisplayed()
        compose.waitUntil(5_000) {
            val shelfCenter = compose.onNodeWithTag("immersive-spine-shelf").fetchSemanticsNode().boundsInRoot.center.x
            val coverCenter = cover.fetchSemanticsNode().boundsInRoot.center.x
            kotlin.math.abs(shelfCenter - coverCenter) <= 6f
        }
        val selectedBounds = cover.fetchSemanticsNode().boundsInRoot
        val leftBounds = compose.onNodeWithContentDescription(
            cardDescription(editions[0]) + ", activate to reveal cover",
        ).fetchSemanticsNode().boundsInRoot
        val rightBounds = compose.onNodeWithContentDescription(
            cardDescription(editions[2]) + ", activate to reveal cover",
        ).fetchSemanticsNode().boundsInRoot
        assertTrue("Selected cover overlaps the left spine", leftBounds.right <= selectedBounds.left)
        assertTrue("Selected cover overlaps the right spine", selectedBounds.right <= rightBounds.left)
        assertEquals(second.id, preferences.getString(IMMERSIVE_SHELF_SELECTED_ITEM, null))
    }

    @OptIn(ExperimentalTestApi::class)
    @Test fun gamepadFocusSelectsCentersAndPersistsTheFocusedSpine() {
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(400.dp).height(760.dp)) {
                    ImmersiveShelfScreen(libraries, editions.take(5), false, onOpen = {}, onDetails = {})
                }
            }
        }

        val shelf = compose.onNodeWithTag("immersive-spine-shelf")
        compose.waitUntil(5_000) {
            preferences.getString(IMMERSIVE_SHELF_SELECTED_ITEM, null) == editions.first().id
        }
        shelf.assertIsFocused()
        shelf.performKeyInput { pressKey(Key.DirectionRight) }

        val second = editions[1]
        val selected = compose.onNodeWithContentDescription(
            cardDescription(second) + ", cover revealed, activate again to read",
        )
        compose.waitUntil(5_000) {
            preferences.getString(IMMERSIVE_SHELF_SELECTED_ITEM, null) == second.id
        }
        compose.waitUntil(5_000) {
            val shelfCenter = compose.onNodeWithTag("immersive-spine-shelf").fetchSemanticsNode().boundsInRoot.center.x
            val coverCenter = selected.fetchSemanticsNode().boundsInRoot.center.x
            kotlin.math.abs(shelfCenter - coverCenter) <= 6f
        }
    }

    @OptIn(ExperimentalTestApi::class)
    @Test fun remoteGameDownloadsThenControllerAOpensIt() {
        val remoteGame = MediaItem(
            id = "game-1",
            libraryId = "games",
            kind = MediaKind.GAME,
            title = "Game",
            sortTitle = "Game",
            summary = null,
            description = null,
            artwork = emptyMap(),
            files = emptyList(),
            details = MediaDetails.Game("snes", "Super Nintendo", "retroarch", "rom", null),
        )
        val game = mutableStateOf(remoteGame)
        val downloads = mutableListOf<String>()
        val opened = mutableListOf<String>()
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(400.dp).height(760.dp)) {
                    ImmersiveShelfScreen(
                        libraries = listOf(Library("games", "Games", MediaKind.GAME)),
                        allItems = listOf(game.value),
                        refreshing = false,
                        onOpen = { opened += it.id },
                        onDetails = {},
                        onDownload = {
                            downloads += it.id
                            game.value = it.copy(
                                files = listOf(
                                    MediaFile(
                                        id = "rom",
                                        role = "primary",
                                        order = 0,
                                        relativePath = "game.sfc",
                                        name = "game.sfc",
                                        mediaType = "application/octet-stream",
                                        size = 1,
                                        sha256 = "hash",
                                        contentUrl = "https://example.invalid/game.sfc",
                                        localUri = "content://games/game.sfc",
                                    ),
                                ),
                                downloadState = DownloadState.CACHED,
                            )
                        },
                    )
                }
            }
        }

        val shelf = compose.onNodeWithTag("immersive-spine-shelf").assertIsFocused()
        compose.onNodeWithText("Download").assertIsDisplayed()
        shelf.performKeyInput { pressKey(Key.ButtonA) }
        assertEquals(listOf(remoteGame.id), downloads)
        compose.onNodeWithText("Play").assertIsDisplayed()
        shelf.performKeyInput { pressKey(Key.ButtonA) }
        assertEquals(listOf(remoteGame.id), opened)
    }

    @Test fun rememberedEditionOpensSelectedAfterANewComposition() {
        val remembered = editions[42]
        preferences.edit().putString(IMMERSIVE_SHELF_SELECTED_ITEM, remembered.id).commit()
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(400.dp).height(760.dp)) {
                    ImmersiveShelfScreen(libraries, editions, false, onOpen = {}, onDetails = {})
                }
            }
        }

        compose.onNodeWithContentDescription(
            cardDescription(remembered) + ", cover revealed, activate again to read",
        ).assertIsDisplayed()
    }

    @Test fun slowDragChangesSelectionWithoutDelayedScrollCorrection() {
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(400.dp).height(760.dp)) {
                    ImmersiveShelfScreen(libraries, editions, false, onOpen = {}, onDetails = {})
                }
            }
        }

        val shelf = compose.onNodeWithTag("immersive-spine-shelf")
        shelf.performTouchInput {
            down(Offset(width * .82f, centerY))
            advanceEventTime(800)
            moveTo(Offset(width * .24f, centerY))
            advanceEventTime(800)
            up()
        }
        compose.waitForIdle()
        val settled = shelf.fetchSemanticsNode().config[SemanticsProperties.HorizontalScrollAxisRange].value()
        Thread.sleep(700)
        compose.waitForIdle()
        val later = shelf.fetchSemanticsNode().config[SemanticsProperties.HorizontalScrollAxisRange].value()

        assertTrue(
            "Drag did not change the selected edition",
            preferences.getString(IMMERSIVE_SHELF_SELECTED_ITEM, null) != editions.first().id,
        )
        assertEquals("Shelf moved after the drag had settled", settled, later, 1f)
    }

    @Test fun dissimilarGameCasesRemainCenteredWhileTheirWidthsSettle() {
        val games = listOf(
            MediaItem(
                id = "kny-2",
                libraryId = "games",
                kind = MediaKind.GAME,
                title = "Kamaitachi no Yoru 2",
                sortTitle = "001",
                summary = null,
                description = null,
                artwork = emptyMap(),
                files = emptyList(),
                details = MediaDetails.Game("ps2", "PlayStation 2", "play", "kny-2", null),
            ),
            MediaItem(
                id = "kny-1",
                libraryId = "games",
                kind = MediaKind.GAME,
                title = "Kamaitachi no Yoru",
                sortTitle = "002",
                summary = null,
                description = null,
                artwork = emptyMap(),
                files = emptyList(),
                details = MediaDetails.Game("psx", "PlayStation", "retroarch", "kny-1", null),
            ),
        )
        compose.mainClock.autoAdvance = false
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(400.dp).height(760.dp)) {
                    ImmersiveShelfScreen(
                        libraries = listOf(Library("games", "Games", MediaKind.GAME)),
                        allItems = games,
                        refreshing = false,
                        onOpen = {},
                        onDetails = {},
                    )
                }
            }
        }
        compose.mainClock.advanceTimeBy(1_000)
        val shelf = compose.onNodeWithTag("immersive-spine-shelf")
        val selected = compose.onNodeWithContentDescription(
            cardDescription(games[1]) + ", cover revealed, activate again to download",
        )
        compose.onNodeWithContentDescription(
            cardDescription(games[1]) + ", activate to reveal cover",
        ).performClick()

        val deviations = buildList {
            repeat(32) {
                compose.mainClock.advanceTimeBy(16)
                val shelfCenter = shelf.fetchSemanticsNode().boundsInRoot.center.x
                add(kotlin.math.abs(shelfCenter - selected.fetchSemanticsNode().boundsInRoot.center.x))
            }
        }

        assertTrue(
            "Selected PS1 case moved away from center after the glide: ${deviations.drop(10)}",
            deviations.drop(10).all { it <= 8f },
        )
    }

    @Test fun collectionFilterLimitsTheShelfAndMovesSelectionIntoThatCollection() {
        val game = MediaItem(
            id = "game-1",
            libraryId = "games",
            kind = MediaKind.GAME,
            title = "Game One",
            sortTitle = "Game One",
            summary = null,
            description = null,
            artwork = emptyMap(),
            files = emptyList(),
            details = MediaDetails.Game("ps2", "PlayStation 2", "play", "game-1", null),
        )
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(400.dp).height(760.dp)) {
                    ImmersiveShelfScreen(
                        libraries = listOf(
                            Library("comics", "Comics", MediaKind.COMIC),
                            Library("games", "Games", MediaKind.GAME),
                        ),
                        allItems = editions.take(2) + game,
                        refreshing = false,
                        onOpen = {},
                        onDetails = {},
                    )
                }
            }
        }

        compose.onNodeWithTag("collection-filter").performClick()
        compose.onNodeWithText("Games").performClick()
        compose.waitUntil(5_000) {
            preferences.getString(IMMERSIVE_SHELF_SELECTED_LIBRARY, null) == "games" &&
                preferences.getString(IMMERSIVE_SHELF_SELECTED_ITEM, null) == game.id
        }

        compose.onNodeWithContentDescription(
            cardDescription(game) + ", cover revealed, activate again to download",
        ).assertIsDisplayed()
        compose.onNodeWithContentDescription(
            cardDescription(editions.first()) + ", activate to reveal cover",
        ).assertDoesNotExist()
        compose.onNodeWithText("1 edition").assertIsDisplayed()
    }

    @Test fun collectionFilterRemainsVisibleInAShortViewport() {
        compose.setContent {
            CloudShelfTheme {
                Box(Modifier.width(680.dp).height(320.dp)) {
                    ImmersiveShelfScreen(libraries, editions.take(3), false, onOpen = {}, onDetails = {})
                }
            }
        }

        compose.onNodeWithTag("collection-filter").assertIsDisplayed()
    }
}
