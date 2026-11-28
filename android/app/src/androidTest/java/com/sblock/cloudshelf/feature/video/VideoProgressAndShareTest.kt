package com.sblock.cloudshelf.feature.video

import android.content.Context
import android.net.Uri
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.data.VideoStateRepository
import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import com.sblock.cloudshelf.data.local.LibraryEntity
import com.sblock.cloudshelf.data.local.MediaItemEntity
import kotlinx.coroutines.*
import okhttp3.mockwebserver.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class VideoProgressAndShareTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private suspend fun database(): CloudShelfDatabase = Room.inMemoryDatabaseBuilder(context, CloudShelfDatabase::class.java).build().also {
        it.catalogDao().putLibraries(listOf(LibraryEntity("test", "Test", "anime")))
        it.catalogDao().putItems(listOf(MediaItemEntity("item", "test", "anime", "Test", "Test", null, null, null, null)))
    }
    @Test fun offlineProgressRemainsPendingAndRemovedItemDoesNotCrash() = runBlocking {
        val server = MockWebServer().apply { start() }
        val url = server.url("/").toString(); server.shutdown()
        val db = database()
        try {
            val repo = VideoStateRepository(CloudShelfApi(url), db.videoStateDao())
            repo.update("item", "revision", 4.0, 20.0, false)
            assertEquals(4.0, db.videoStateDao().state("item")!!.positionSeconds, 0.0)
            assertTrue(db.videoStateDao().state("item")!!.dirty)
            repo.update("removed-item", "revision", 4.0, 20.0, false)
            assertNull(db.videoStateDao().state("removed-item"))
        } finally { db.close() }
    }
    @Test fun slowSyncCannotBlockLocalSaveOrOverwriteNewerProgress() = runBlocking {
        val received = CountDownLatch(1); val release = CountDownLatch(1)
        MockWebServer().use { server ->
            server.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    val body = JSONObject(request.body.readUtf8()).put("itemId", "item").put("revision", 1).put("updatedAt", "2026-01-01T00:00:00Z")
                    received.countDown(); release.await(5, TimeUnit.SECONDS)
                    return MockResponse().setBody(JSONObject().put("data", body).toString())
                }
            }
            server.start()
            val db = database()
            try {
                val repo = VideoStateRepository(CloudShelfApi(server.url("/").toString()), db.videoStateDao())
                val sync = async(Dispatchers.IO) { repo.update("item", "revision", 4.0, 20.0, false) }
                assertTrue(received.await(5, TimeUnit.SECONDS))
                try { withTimeout(1000) { repo.saveLocal("item", "revision", 8.0, 20.0, false) } }
                finally { release.countDown() }
                sync.await()
                assertEquals(8.0, db.videoStateDao().state("item")!!.positionSeconds, 0.0)
                assertTrue(db.videoStateDao().state("item")!!.dirty)
            } finally { db.close() }
        }
    }
    @Test fun conflictDoesNotDiscardBackwardSeekOrMakeCompletionSticky() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(409)); server.start()
            val db = database()
            val checkpoints = mutableListOf<com.sblock.cloudshelf.data.local.VideoWatchStateEntity>()
            try {
                val repo = VideoStateRepository(CloudShelfApi(server.url("/").toString()), db.videoStateDao(), checkpoints::add)
                repo.saveLocal("item", "revision", 20.0, 20.0, true)
                repo.update("item", "revision", 4.0, 20.0, false)
                val local = db.videoStateDao().state("item")!!
                assertEquals(4.0, local.positionSeconds, 0.0)
                assertFalse(local.completed); assertTrue(local.dirty)
                assertEquals(listOf(20.0, 4.0), checkpoints.map { it.positionSeconds })
                assertEquals(1, server.requestCount) // No server-winner replacement GET.
            } finally { db.close() }
        }
    }

    @Test fun externalGrantIsReadOnlyAndContainsNoFilesystemPath() {
        val file = File(context.cacheDir, "share-test.mkv").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        try {
            val uri = VideoShareProvider.grant(context, Uri.fromFile(file), "video/x-matroska")
            assertEquals("content", uri.scheme); assertFalse(uri.toString().contains(file.name))
            assertArrayEquals(file.readBytes(), context.contentResolver.openInputStream(uri)!!.use { it.readBytes() })
            assertTrue(runCatching { context.contentResolver.openFileDescriptor(uri, "rw")?.close() }.isFailure)
            assertTrue(runCatching { context.contentResolver.openInputStream(uri.buildUpon().appendPath("..").build())?.close() }.isFailure)
            assertTrue(runCatching { VideoShareProvider.grant(context, Uri.parse("https://example.invalid/video"), "video/*") }.isFailure)
        } finally { file.delete() }
    }
}
