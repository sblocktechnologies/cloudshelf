package com.sblock.cloudshelf.ui.detail

import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.feature.games.GameDetailScreen
import com.sblock.cloudshelf.feature.music.MusicDetailScreen
import com.sblock.cloudshelf.feature.notebooks.NotebookDetailScreen
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Every kind uses one details layout: one filled button, a few quiet icon buttons and a More
 * menu. These tests check that what each screen could do before is still there to be found.
 */
@RunWith(AndroidJUnit4::class)
class DetailScreenActionsTest {
    @get:Rule val compose = createComposeRule()

    @Test fun albumKeepsEveryActionBehindOneButtonTwoIconsAndMore() {
        val tracks = (1..3).map(::track)
        val events = mutableListOf<String>()
        compose.setContent {
            CloudShelfTheme {
                MusicDetailScreen(
                    item = tracks.first().copy(title = "Album"),
                    albumTracks = tracks,
                    favorites = setOf("track-2"),
                    playlists = emptyList(),
                    onFavorite = { id, favorite -> events += "favorite $id $favorite" },
                    onAddToPlaylist = { _, _ -> },
                    onCreatePlaylistWith = { _, _ -> },
                    onMusicState = { events += "library" },
                    onArtist = { events += "artist" },
                    onBack = { events += "back" },
                    onActivity = { events += "activity" },
                )
            }
        }

        compose.onNodeWithText("Play").assertIsDisplayed()
        compose.onNodeWithText("Artist name · 2026 · 3 tracks").assertIsDisplayed()
        compose.onNodeWithContentDescription("Download").assertHasClickAction()
        compose.onNodeWithContentDescription("Add to playlist").assertHasClickAction()

        compose.onNodeWithContentDescription("More options").performClick()
        for (label in listOf("Play next", "Add to queue", "Music library", "Activity")) compose.onNodeWithText(label).assertIsDisplayed()
        // "Artist" is both a row in the menu and a label in the facts list.
        assertEquals(2, compose.onAllNodesWithText("Artist").fetchSemanticsNodes().size)
        compose.onNodeWithText("Music library").performClick()
        compose.onNodeWithContentDescription("More options").performClick()
        compose.onNodeWithText("Activity").performClick()

        // A track: the heart is in the row, the rest behind the track's own More button.
        compose.onNodeWithText("Track 3").performScrollTo()
        compose.onNodeWithContentDescription("Remove from favorites").performClick()
        compose.onNodeWithContentDescription("More for Track 1").performClick()
        for (label in listOf("Play next", "Add to queue", "Add to playlist", "Download")) compose.onNodeWithText(label).assertIsDisplayed()

        assertEquals(listOf("library", "activity", "favorite track-2 false"), events)
    }

    @Test fun notebookOpensFromItsOneButtonAndListsItsFactsPlainly() {
        var opened = 0
        val notebook = MediaItem(
            "notebook", "notebooks", MediaKind.NOTEBOOK, "Field notes", "Field notes", null, "Loose ideas.", emptyMap(), emptyList(),
            MediaDetails.Notebook(null, "#2F4B3A", "linen", "spiral", 148f, 210f, "ruled", 7f, 40, 1, "now"),
        )
        compose.setContent { CloudShelfTheme { NotebookDetailScreen(notebook, onBack = {}, onOpen = { opened++ }) } }

        compose.onNodeWithText("40 pages · Ruled").assertIsDisplayed()
        compose.onNodeWithText("Loose ideas.").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("Open").performClick()
        compose.onNodeWithText("Page size").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("148 × 210 mm").assertIsDisplayed()
        // No activity callback was given, so there is nothing rare to put behind More.
        compose.onAllNodesWithText("Activity").fetchSemanticsNodes().let { assertEquals(0, it.size) }
        assertEquals(1, opened)
    }

    @Test fun gameOffersDownloadThenKeepsItsSettingsAndSavesInReach() {
        val storageRequests = mutableListOf<Boolean>()
        val game = MediaItem(
            "detail-game-fixture", "games", MediaKind.GAME, "Disposable game", "Disposable game", null, null, emptyMap(), emptyList(),
            MediaDetails.Game("gba", "Game Boy Advance", "retroarch", "rom", "mgba_libretro_android.so", "en"),
        )
        compose.setContent {
            CloudShelfTheme {
                GameDetailScreen(game, onBack = {}, onChooseStorage = { storageRequests += it }, onMessage = {})
            }
        }

        // Not on the device: the one filled button is Download, not Play.
        compose.onNodeWithText("Download").assertIsDisplayed()
        compose.onAllNodesWithText("Play").fetchSemanticsNodes().let { assertEquals(0, it.size) }
        compose.onNodeWithContentDescription("More options").performClick()
        compose.onNodeWithText("RetroArch app and core").assertIsDisplayed()
        // Nothing is stored, so there is no download to remove.
        compose.onAllNodesWithText("Remove download").fetchSemanticsNodes().let { assertEquals(0, it.size) }
        compose.onNodeWithText("Download folder").performClick()
        compose.onNodeWithText("Plays in").performScrollTo().assertIsDisplayed()
        compose.onNodeWithText("RetroArch").assertIsDisplayed()
        // The section heading. The card under it may also be titled Saves.
        compose.onAllNodesWithText("Saves")[0].performScrollTo().assertIsDisplayed()
        assertEquals(listOf(false), storageRequests)
    }

    private fun track(number: Int) = MediaItem(
        id = "track-$number",
        libraryId = "music",
        kind = MediaKind.MUSIC,
        title = "Track $number",
        sortTitle = number.toString().padStart(3, '0'),
        summary = null,
        description = null,
        artwork = emptyMap(),
        files = emptyList(),
        details = MediaDetails.Music(
            artist = "Artist name", artistSort = null, artistId = "artist", album = "Album", albumSort = null, albumId = "album",
            albumArtist = "Artist name", trackNumber = number, trackTotal = 3, discNumber = 1, discTotal = 1, year = 2026,
            date = "2026", genres = emptyList(), durationSeconds = 180.0, codec = "mp3",
        ),
    )
}
