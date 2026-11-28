package com.sblock.cloudshelf.core.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaModelsTest {
    @Test fun mediaKindsRemainExplicit() {
        assertEquals(MediaKind.GAME, MediaKind.from("game"))
        assertEquals(MediaKind.MOVIE, MediaKind.from("movie"))
        assertEquals(MediaKind.BOOK, MediaKind.from("book"))
        assertEquals(MediaKind.NOTEBOOK, MediaKind.from("notebook"))
        assertEquals(MediaKind.UNKNOWN, MediaKind.from("podcast"))
    }

    @Test fun cachedStateRequiresEveryGroupedFile() {
        val primary = MediaFile("cue", "primary", 0, "psx/game.cue", "game.cue", "text/plain", 12, "a", "url", "content://cue")
        val data = MediaFile("bin", "disc-data", 1, "psx/game.bin", "game.bin", "application/octet-stream", 20, "b", "url")
        val item = MediaItem("game", "games", MediaKind.GAME, "Game", "Game", null, null, emptyMap(), listOf(primary, data), MediaDetails.Game("psx", "PlayStation", "retroarch", "cue", "core"))
        assertFalse(item.isCached)
        assertTrue(item.copy(files = listOf(primary, data.copy(localUri = "content://bin"))).isCached)
    }
}
