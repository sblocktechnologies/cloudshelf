package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class MusicAlbumPresentationTest {
    @Test fun transientCatalogRowsWithoutDetailRecordsDoNotCrashGrouping() {
        val partialMusic = MediaItem("music", "music", MediaKind.MUSIC, "Loading", "Loading", null, null, emptyMap(), emptyList(), MediaDetails.Unknown)
        val partialAnime = partialMusic.copy(id = "anime", libraryId = "anime", kind = MediaKind.ANIME)
        assertTrue(albumFirstItems(listOf(partialMusic, partialAnime)).isEmpty())
    }

    @Test fun albumGroupingIsLibraryScopedAndSearchesTrackTitles() {
        val values = listOf(track("a", "one", "album", "lib-a", 2), track("b", "needle", "album", "lib-a", 1), track("c", "other", "album", "lib-b", 1))
        val all = albumFirstItems(values)
        assertEquals(2, all.size)
        assertEquals(setOf("lib-a", "lib-b"), all.map { it.libraryId }.toSet())
        assertEquals("Record", all.first().title)
        assertTrue(all.first().summary!!.contains("2 tracks"))
        assertEquals(PhysicalPackageKind.CD_JEWEL_CASE, physicalPackageSpec(all.first()).kind)
        assertEquals("Album", kindLabel(all.first()))
        val search = albumFirstItems(values, query = "needle")
        assertEquals(1, search.size)
        assertEquals("lib-a", search.single().libraryId)
    }

    @Test fun musicLibrarySupportsSpinesAndKeepsAlbumSpineArtwork() {
        val values = listOf(
            track("a", "one", "album", "lib", 1),
            track("b", "two", "album", "lib", 2, mapOf("spine" to listOf("album-spine"))),
        )

        val album = albumFirstItems(values).single()
        val spec = physicalPackageSpec(album)

        assertTrue(supportsSpineLayout(listOf(album)))
        assertEquals(listOf("album-spine"), album.artwork["spine"])
        assertEquals(PhysicalPackageKind.CD_JEWEL_CASE, spec.kind)
        assertEquals(1.136f, spec.faceRatio, .001f)
        assertEquals(.0832f, spec.depthRatio, .001f)
        assertEquals(0xFFBAC5CA.toInt(), generatedSpineMaterialColor(spec.kind, null))
    }

    @Test fun partiallyDownloadedAlbumIsExcludedFromOfflineShelf() {
        val remote = track("b", "two", "album", "lib", 2)
        val cached = track("a", "one", "album", "lib", 1).let { item ->
            item.copy(
                files = item.files.map { it.copy(localUri = "file:///music/one.mp3") },
                downloadState = DownloadState.CACHED,
                downloadProgress = 1f,
            )
        }

        val values = listOf(cached, remote)
        val album = albumFirstItems(values).single()

        assertTrue(albumFirstItems(values, offlineOnly = true).isEmpty())
        assertEquals(DownloadState.STALE, album.downloadState)
        assertEquals(.5f, album.downloadProgress)
        assertTrue(!album.isCached)
    }

    private fun track(
        id: String,
        title: String,
        albumId: String,
        library: String,
        number: Int,
        artwork: Map<String, List<String>> = emptyMap(),
    ) = MediaItem(
        id, library, MediaKind.MUSIC, title, title, null, null, artwork,
        listOf(MediaFile(id, "primary", 0, "$title.mp3", "$title.mp3", "audio/mpeg", 10, id.padEnd(64, '0'), "https://example/$id")),
        MediaDetails.Music("Artist", null, "artist", "Record", null, albumId, "Album Artist", number, 2, 1, 1, 2024, "2024", emptyList(), 60.0, "mp3"),
        DownloadState.REMOTE,
    )
}
