package com.sblock.cloudshelf.data.local

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CatalogCacheReconciliationTest {
    @Test fun `matching complete identity set preserves cached state and every local URI`() {
        val oldItem = item(state = "CACHED", progress = 1f)
        val oldFiles = listOf(file("disc", 0, "aaa", "content://disc"), file("cover", 1, "bbb", "content://cover"))
        val freshFiles = listOf(file("disc", 0, "AAA"), file("cover", 1, "bbb"))

        val result = reconcileCatalogCache(listOf(item()), freshFiles, mapOf(ITEM to oldItem), oldFiles)

        assertEquals("CACHED", result.items.single().downloadState)
        assertEquals(1f, result.items.single().downloadProgress)
        assertEquals(listOf("content://disc", "content://cover"), result.files.map { it.localUri })
    }

    @Test fun `one changed file invalidates all URIs in a grouped game`() {
        val oldFiles = listOf(file("disc1", 0, "aaa", "content://disc1"), file("disc2", 1, "bbb", "content://disc2"))
        val freshFiles = listOf(file("disc1", 0, "aaa"), file("disc2", 1, "changed"))

        val result = reconcileCatalogCache(listOf(item(state = "REMOTE")), freshFiles, mapOf(ITEM to item("CACHED", 1f)), oldFiles)

        assertEquals("STALE", result.items.single().downloadState)
        assertEquals(0f, result.items.single().downloadProgress)
        result.files.forEach { assertNull(it.localUri) }
    }

    @Test fun `added or removed file prevents partial cache preservation`() {
        val oldFiles = listOf(file("primary", 0, "aaa", "file://primary"))
        val freshFiles = oldFiles.map { it.copy(localUri = null) } + file("manual", 1, "ccc")

        val result = reconcileCatalogCache(listOf(item()), freshFiles, mapOf(ITEM to item("CACHED")), oldFiles)

        assertEquals("STALE", result.items.single().downloadState)
        result.files.forEach { assertNull(it.localUri) }
    }

    @Test fun `size mismatch invalidates an otherwise matching identity`() {
        val old = file("primary", 0, "aaa", "file://primary")
        val fresh = old.copy(size = old.size + 1, localUri = null)
        val result = reconcileCatalogCache(listOf(item()), listOf(fresh), mapOf(ITEM to item("CACHED")), listOf(old))
        assertEquals("STALE", result.items.single().downloadState)
        assertNull(result.files.single().localUri)
    }

    @Test fun `remote item with changed files stays remote rather than claiming stale cache`() {
        val old = file("primary", 0, "aaa")
        val fresh = file("primary", 0, "bbb")
        val result = reconcileCatalogCache(listOf(item()), listOf(fresh), mapOf(ITEM to item("REMOTE")), listOf(old))
        assertEquals("REMOTE", result.items.single().downloadState)
        assertNull(result.files.single().localUri)
    }

    private fun item(state: String = "REMOTE", progress: Float = 0f) = MediaItemEntity(
        id = ITEM,
        libraryId = "games",
        type = "game",
        title = "Grouped game",
        sortTitle = "Grouped game",
        summary = null,
        description = null,
        series = null,
        number = null,
        downloadState = state,
        downloadProgress = progress,
    )

    private fun file(id: String, ordinal: Int, sha: String, localUri: String? = null) = MediaFileEntity(
        id = id,
        itemId = ITEM,
        role = if (ordinal == 0) "primary" else "companion",
        ordinal = ordinal,
        relativePath = "$id.bin",
        name = "$id.bin",
        mediaType = "application/octet-stream",
        size = 100L + ordinal,
        sha256 = sha,
        contentUrl = "https://example.test/$id",
        localUri = localUri,
    )

    companion object { private const val ITEM = "grouped-game" }
}
