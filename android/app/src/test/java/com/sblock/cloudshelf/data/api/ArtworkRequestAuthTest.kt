package com.sblock.cloudshelf.data.api

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ArtworkRequestAuthTest {
    @Test fun bearerHeaderIsRestrictedToConfiguredOrigin() {
        assertEquals(
            "Bearer secret",
            artworkAuthorizationHeader("https://shelf.example:8443", "secret", "https://shelf.example:8443/api/v1/notebooks/abc/cover?v=2"),
        )
        assertNull(artworkAuthorizationHeader("https://shelf.example", "secret", "https://evil.example/cover"))
        assertNull(artworkAuthorizationHeader("https://shelf.example", "secret", "https://shelf.example:8443/cover"))
        assertNull(artworkAuthorizationHeader("https://shelf.example", null, "https://shelf.example/cover"))
    }
}
