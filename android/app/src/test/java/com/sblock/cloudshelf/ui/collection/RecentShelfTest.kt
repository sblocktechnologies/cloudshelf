package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.data.local.ActivitySessionEntity
import com.sblock.cloudshelf.widget.RecentlyOpenedItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class RecentShelfTest {
    @Test fun newestOpenFirstAcrossHistoryAndSessions() {
        val catalog = listOf(book("a"), book("b"), book("c"))
        val history = listOf(RecentlyOpenedItem("a", "A", null, 100), RecentlyOpenedItem("b", "B", null, 300))
        val sessions = listOf(session("c", startedAt = 200), session("a", startedAt = 400))

        val recent = recentlyOpenedShelfItems(history, sessions, catalog)

        assertEquals(listOf("a", "b", "c"), recent.map { it.id })
    }

    @Test fun itemsNoLongerInTheCatalogAndDeletedSessionsAreIgnored() {
        val catalog = listOf(book("a"))
        val history = listOf(RecentlyOpenedItem("gone", "Gone", null, 900), RecentlyOpenedItem("a", "A", null, 100))
        val sessions = listOf(session("a", startedAt = 500).copy(deletedAt = 600))

        val recent = recentlyOpenedShelfItems(history, sessions, catalog)

        assertEquals(listOf("a"), recent.map { it.id })
        assertTrue(recentlyOpenedShelfItems(emptyList(), emptyList(), catalog).isEmpty())
    }

    @Test fun tracksStandForTheirAlbumOnce() {
        val catalog = listOf(track("t1", "album-x", 1), track("t2", "album-x", 2), track("t3", "album-y", 1), book("a"))
        val history = listOf(
            RecentlyOpenedItem("t2", "Two", null, 50),
            RecentlyOpenedItem("t1", "One", null, 70),
            RecentlyOpenedItem("a", "A", null, 60),
            RecentlyOpenedItem("t3", "Three", null, 10),
        )

        val recent = recentlyOpenedShelfItems(history, emptyList(), catalog)

        assertEquals(listOf("album-x", "a", "album-y"), recent.map { (it.details as? MediaDetails.Music)?.albumId ?: it.id })
        assertEquals(listOf(MediaKind.MUSIC, MediaKind.BOOK, MediaKind.MUSIC), recent.map { it.kind })
        assertEquals("Album album-x", recent.first().title)
    }

    @Test fun shelfIsCappedAtFiftyNewest() {
        val catalog = (1..60).map { book("b$it") }
        val history = (1..60).map { RecentlyOpenedItem("b$it", "B$it", null, it.toLong()) }

        val recent = recentlyOpenedShelfItems(history, emptyList(), catalog)

        assertEquals(50, recent.size)
        assertEquals("b60", recent.first().id)
        assertEquals("b11", recent.last().id)
    }

    @Test fun recentlyAddedIsNewestFirstAndSkipsUnknownTimes() {
        val catalog = listOf(book("a", addedAt = 100), book("b", addedAt = 300), book("c", addedAt = null), book("d", addedAt = 200))

        assertEquals(listOf("b", "d", "a"), recentlyAddedShelfItems(catalog).map { it.id })
        assertTrue(recentlyAddedShelfItems(listOf(book("x"), book("y"))).isEmpty())
    }

    @Test fun recentlyAddedAlbumMovesForwardWithItsNewestTrack() {
        val catalog = listOf(
            track("t1", "album-x", 1, addedAt = 10),
            track("t2", "album-x", 2, addedAt = 500),
            track("t3", "album-y", 1, addedAt = 400),
            book("a", addedAt = 450),
        )

        val added = recentlyAddedShelfItems(catalog)

        assertEquals(listOf("album-x", "a", "album-y"), added.map { (it.details as? MediaDetails.Music)?.albumId ?: it.id })
    }

    @Test fun recentlyAddedIsCappedAtFifty() {
        val added = recentlyAddedShelfItems((1..60).map { book("b$it", addedAt = it.toLong()) })

        assertEquals(50, added.size)
        assertEquals("b60", added.first().id)
        assertEquals("b11", added.last().id)
    }

    @Test fun recentlyAddedComicSeriesIsOneObjectShownAsItsNewestChapter() {
        val catalog = listOf(comic("c1", "Series", addedAt = 100), comic("c2", "Series", addedAt = 300), comic("c3", "Series", addedAt = 200),
            comic("solo", null, addedAt = 250), book("b", addedAt = 150))

        assertEquals(listOf("c2", "solo", "b"), recentlyAddedShelfItems(catalog).map { it.id })
    }

    @Test fun recentlyAddedKeepsTheNewestOfEveryKindAfterALargeImport() {
        val oldMusic = (1..3).map { track("t$it", "album-$it", 1, addedAt = it.toLong()) }
        val newBooks = (1..80).map { book("b$it", addedAt = 1_000L + it) }

        val added = recentlyAddedShelfItems(oldMusic + newBooks)

        assertEquals(50, added.size)
        assertEquals(listOf("album-3", "album-2", "album-1"), added.takeLast(3).map { (it.details as MediaDetails.Music).albumId })
        assertEquals("b80", added.first().id)
        assertEquals((80 downTo 34).map { "b$it" }, added.dropLast(3).map { it.id })
    }

    private fun comic(id: String, series: String?, addedAt: Long? = null) = MediaItem(
        id, "comics", MediaKind.COMIC, "Comic $id", "Comic $id", null, null, emptyMap(),
        listOf(MediaFile(id, "primary", 0, "$id.cbz", "$id.cbz", "application/vnd.comicbook+zip", 10, id.padEnd(64, '0'), "https://example/$id")),
        MediaDetails.Comic(series = series, number = null),
        DownloadState.REMOTE,
        addedAt = addedAt,
    )

    private fun book(id: String, addedAt: Long? = null) = MediaItem(
        id, "books", MediaKind.BOOK, "Book $id", "Book $id", null, null, emptyMap(),
        listOf(MediaFile(id, "primary", 0, "$id.epub", "$id.epub", "application/epub+zip", 10, id.padEnd(64, '0'), "https://example/$id")),
        MediaDetails.Book(author = null, series = null),
        DownloadState.REMOTE,
        addedAt = addedAt,
    )

    private fun track(id: String, albumId: String, number: Int, addedAt: Long? = null) = MediaItem(
        id, "music", MediaKind.MUSIC, "Track $id", "Track $id", null, null, emptyMap(),
        listOf(MediaFile(id, "primary", 0, "$id.mp3", "$id.mp3", "audio/mpeg", 10, id.padEnd(64, '0'), "https://example/$id")),
        MediaDetails.Music("Artist", null, "artist", "Album $albumId", null, albumId, "Album Artist", number, 2, 1, 1, 2024, "2024", emptyList(), 60.0, "mp3"),
        DownloadState.REMOTE,
        addedAt = addedAt,
    )

    private fun session(itemId: String, startedAt: Long) = ActivitySessionEntity(
        id = "session-$itemId-$startedAt", itemId = itemId, itemTitle = "Title", itemCoverUrl = null, kind = "read",
        startedAt = startedAt, endedAt = startedAt + 60_000, timezoneOffsetMinutes = 0, activeSeconds = 60, source = "manual",
        deviceId = "device", note = "", createdAt = startedAt, updatedAt = startedAt, deletedAt = null, revision = 1, dirty = false,
    )
}
