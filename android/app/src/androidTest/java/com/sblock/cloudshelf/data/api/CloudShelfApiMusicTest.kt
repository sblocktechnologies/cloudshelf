package com.sblock.cloudshelf.data.api

import com.sblock.cloudshelf.data.local.LibraryEntity
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CloudShelfApiMusicTest {
    @Test fun stateParsesAndMutationsUseAuthenticatedCanonicalRoutes() {
        val server = MockWebServer().also { it.start() }
        try {
            server.enqueue(MockResponse().setBody("""{"apiVersion":"cloudshelf/v1","data":{"favorites":["track"],"playlists":[{"id":"playlist","name":"Saved","trackIds":["track"],"createdAt":"a","updatedAt":"b"}],"history":[{"id":4,"trackId":"track","playedAt":"now"}]}}"""))
            server.enqueue(MockResponse().setResponseCode(204))
            val api = CloudShelfApi(server.url("/").toString()) { "secret" }
            val state = api.musicState()
            assertEquals(listOf("track"), state.favorites)
            assertEquals(listOf("track"), state.playlists.single().trackIds)
            assertEquals(4, state.history.single().id)
            api.setMusicFavorite("track", true)
            server.takeRequest().apply { assertEquals("/api/v1/music/state", path); assertEquals("Bearer secret", getHeader("Authorization")) }
            server.takeRequest().apply { assertEquals("PUT", method); assertTrue(path!!.endsWith("/api/v1/music/favorites/track")); assertEquals("Bearer secret", getHeader("Authorization")) }
        } finally {
            server.shutdown()
        }
    }

    @Test fun catalogParsesCanonicalMusicMetadataAndStream() {
        val server = MockWebServer()
        server.start()
        try {
            server.enqueue(MockResponse().setBody("""{"apiVersion":"cloudshelf/v1","data":{"library":{"id":"music","name":"Music","type":"music"},"revision":"r1","items":[{"id":"track","libraryId":"music","type":"music","title":"Song","sortTitle":"Song","assets":{"cover":["${server.url("api/v1/items/track/assets/cover/0")}"]},"files":[{"id":"file","role":"primary","order":0,"relativePath":"Artist/Album/Song.mp3","name":"Song.mp3","mediaType":"audio/mpeg","size":42,"sha256":"abc","contentUrl":"${server.url("api/v1/items/track/files/file/content")}"}],"media":{"music":{"artist":"Artist","artistId":"artist-id","album":"Album","albumId":"album-id","albumArtist":"Artist","trackNumber":2,"trackTotal":9,"year":2024,"date":"2024-03-01","genres":["Rock"],"durationSeconds":183.25,"codec":"mp3"}}}]}}"""))
            val catalog = CloudShelfApi(server.url("/").toString()).catalog(LibraryEntity("music", "Music", "music"))
            val music = catalog.music.single()
            assertEquals("artist-id", music.artistId)
            assertEquals("album-id", music.albumId)
            assertEquals(2, music.trackNumber)
            assertEquals(183.25, music.durationSeconds!!, 0.001)
            assertEquals("audio/mpeg", catalog.files.single().mediaType)
        } finally {
            server.shutdown()
        }
    }
}
