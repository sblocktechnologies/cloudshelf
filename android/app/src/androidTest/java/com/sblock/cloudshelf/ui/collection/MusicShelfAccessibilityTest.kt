package com.sblock.cloudshelf.ui.collection

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeLeft
import androidx.compose.ui.unit.Density
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.feature.music.MusicDetailScreen
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class MusicShelfAccessibilityTest {
    @get:Rule val compose = createComposeRule()

    @Test fun finalTrackRemainsReachableAtLargeFontScale() {
        val tracks = (1..24).map { musicItem(it, album = "Long album") }
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale = 2f)) {
                CloudShelfTheme {
                    MusicDetailScreen(
                        item = tracks.first(),
                        albumTracks = tracks,
                        favorites = emptySet(),
                        playlists = emptyList(),
                        onFavorite = { _, _ -> },
                        onAddToPlaylist = { _, _ -> },
                        onCreatePlaylistWith = { _, _ -> },
                        onMusicState = {},
                        onArtist = {},
                        onBack = {},
                    )
                }
            }
        }

        compose.onNodeWithText("Track 24").performScrollTo().assertIsDisplayed()
    }

    @Test fun finalVariableWidthCoverCentersAndRemainsInsideTheShelfAtLargeFontScale() {
        val albums = (1..23).map { musicItem(it, album = "Album $it") } + gameItem()
        val last = albums.last()
        val lastDescription = cardDescription(last)
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale = 2f)) {
                CloudShelfTheme {
                    TestShelf(
                        title = "Music",
                        subtitle = "24 albums",
                        items = albums,
                        layout = LibraryLayout.COVERS,
                    )
                }
            }
        }

        compose.onNodeWithTag("cover-shelf")
            .performScrollToNode(hasContentDescription(lastDescription))
            .performTouchInput { swipeLeft(durationMillis = 300) }
        compose.onNodeWithContentDescription(lastDescription).performClick()
        val finalCover = compose.onNodeWithContentDescription(lastDescription, substring = true)
        compose.waitUntil(5_000) {
            runCatching {
                finalCover.assertIsSelected()
                true
            }.getOrDefault(false)
        }
        finalCover.assertIsDisplayed().assertIsSelected()

        val shelfBounds = compose.onNodeWithTag("cover-shelf").fetchSemanticsNode().boundsInRoot
        val coverBounds = finalCover.fetchSemanticsNode().boundsInRoot
        assertTrue("Selected cover top is clipped", coverBounds.top >= shelfBounds.top - 1f)
        assertTrue("Selected cover bottom is clipped", coverBounds.bottom <= shelfBounds.bottom + 1f)
        assertEquals("Selected cover is not centered", shelfBounds.center.x, coverBounds.center.x, 2f)
    }

    private fun gameItem() = MediaItem(
        id = "game-sfc",
        libraryId = "games",
        kind = MediaKind.GAME,
        title = "Final Fantasy VI",
        sortTitle = "Final Fantasy VI",
        summary = null,
        description = null,
        artwork = emptyMap(),
        files = emptyList(),
        details = MediaDetails.Game(
            platformId = "sfc",
            platformName = "Super Famicom",
            launchType = "retroarch",
            contentFileId = "game-sfc",
            suggestedCore = null,
        ),
    )

    private fun musicItem(number: Int, album: String) = MediaItem(
        id = "music-$number",
        libraryId = "music",
        kind = MediaKind.MUSIC,
        title = if (album == "Long album") "Track $number" else album,
        sortTitle = number.toString().padStart(3, '0'),
        summary = "Artist name · 24 tracks",
        description = null,
        artwork = emptyMap(),
        files = emptyList(),
        details = MediaDetails.Music(
            artist = "Artist name",
            artistSort = null,
            artistId = "artist",
            album = album,
            albumSort = null,
            albumId = "album-$number",
            albumArtist = "Artist name",
            trackNumber = number,
            trackTotal = 24,
            discNumber = 1,
            discTotal = 1,
            year = 2026,
            date = "2026",
            genres = emptyList(),
            durationSeconds = 180.0,
            codec = "mp3",
        ),
        downloadState = DownloadState.REMOTE,
    )
}
