package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ImmersiveShelfPresentationTest {
    @Test fun combinedShelfFollowsCollectionOrderAndRetainsUnknownLibraries() {
        val libraries = listOf(
            Library("books", "Books", MediaKind.BOOK),
            Library("comics", "Comics", MediaKind.COMIC),
        )
        val comic = item("comic", "comics", MediaKind.COMIC)
        val unlisted = item("unlisted", "new", MediaKind.COMIC)
        val book = item("book", "books", MediaKind.BOOK, "book.epub")

        assertEquals(listOf(book, comic, unlisted), allCollectionShelfItems(libraries, listOf(comic, unlisted, book)))
    }

    @Test fun directOpenAvailabilityMatchesRealReaderAndLauncherRequirements() {
        assertTrue(immersiveShelfCanOpen(item("comic", "comics", MediaKind.COMIC)))
        assertTrue(immersiveShelfCanOpen(item("book", "books", MediaKind.BOOK, "book.epub")))
        assertTrue(immersiveShelfCanOpen(item("pdf", "books", MediaKind.BOOK, "book.pdf")))
        assertFalse(immersiveShelfCanOpen(item("mobi", "books", MediaKind.BOOK, "book.mobi")))
        assertFalse(immersiveShelfCanOpen(item("remote-game", "games", MediaKind.GAME)))
        assertTrue(immersiveShelfCanOpen(item("local-game", "games", MediaKind.GAME, "game.rom", cached = true)))
        assertFalse(immersiveShelfCanOpen(item("movie", "movies", MediaKind.MOVIE)))
    }

    private fun item(
        id: String,
        libraryId: String,
        kind: MediaKind,
        filename: String? = null,
        cached: Boolean = false,
    ): MediaItem {
        val files = filename?.let {
            listOf(
                MediaFile(
                    id = "$id-file",
                    role = "primary",
                    order = 0,
                    relativePath = it,
                    name = it,
                    mediaType = "application/octet-stream",
                    size = 1,
                    sha256 = "abc",
                    contentUrl = "https://example.test/$it",
                    localUri = if (cached) "file:///tmp/$it" else null,
                ),
            )
        }.orEmpty()
        val details = when (kind) {
            MediaKind.GAME -> MediaDetails.Game("test", "Test", "retroarch", "$id-file", null)
            MediaKind.COMIC -> MediaDetails.Comic("Series", 1.0)
            MediaKind.BOOK -> MediaDetails.Book("Author", null)
            MediaKind.MOVIE -> MediaDetails.Movie(null, null)
            else -> MediaDetails.Unknown
        }
        return MediaItem(
            id = id,
            libraryId = libraryId,
            kind = kind,
            title = id,
            sortTitle = id,
            summary = null,
            description = null,
            artwork = emptyMap(),
            files = files,
            details = details,
            downloadState = if (cached) DownloadState.CACHED else DownloadState.REMOTE,
        )
    }
}
