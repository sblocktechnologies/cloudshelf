package com.sblock.cloudshelf.data.api

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ArtworkRequestTest {
    private val revision = "0123456789abcdef0123456789abcdef"

    @Test fun onlyVersionedArtworkRoutesCanUseThePersistentCache() {
        for (path in listOf("items/game/assets/cover/0", "items/game/assets/spine/1", "items/book/pages/0", "notebooks/note/cover")) {
            assertTrue(path, isVersionedArtwork("https://server.test/api/v1/$path?artworkRevision=$revision"))
        }
        for (url in listOf(
            null,
            "file:///tmp/cover.png",
            "https://server.test/api/v1/items/game/assets/cover/0",
            "https://server.test/api/v1/notebooks/note/cover?v=1",
            "https://server.test/api/v1/items/book/pages/1?artworkRevision=$revision",
            "https://server.test/api/v1/sync/thumbs/hash?artworkRevision=$revision",
            "https://server.test/api/v1/items/game/file?artworkRevision=$revision",
            "https://server.test/api/v1/items/game/assets/cover/0?artworkRevision=invalid",
        )) assertFalse(url, isVersionedArtwork(url))
    }
}
