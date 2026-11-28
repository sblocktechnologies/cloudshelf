package com.sblock.cloudshelf.feature.notebooks

import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.local.NotebookPageDao
import com.sblock.cloudshelf.data.local.NotebookPageDraftEntity
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.mockwebserver.SocketPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class NotebookConcurrencyTest {
    @Test fun delayedSaveCompletionPreservesNewActiveStroke() = runBlocking {
        val putStarted = CountDownLatch(1)
        val releasePut = CountDownLatch(1)
        val server = MockWebServer().apply {
            dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse = when (request.method) {
                    "GET" -> pageResponse(1, "server", "etag-1")
                    "PUT" -> {
                        putStarted.countDown()
                        check(releasePut.await(2, TimeUnit.SECONDS))
                        pageResponse(2, "first", "etag-2")
                    }
                    else -> MockResponse().setResponseCode(404)
                }
            }
            start()
        }
        try {
            val viewModel = NotebookViewModel("note", NotebookRepository(CloudShelfApi(server.url("/").toString()), FakeNotebookPageDao()))
            viewModel.configure(details(pageCount = 1))
            await { !viewModel.state.value.pageLoading }
            viewModel.beginStroke(InkPoint(1f, 1f))
            viewModel.finishStroke()
            assertTrue(putStarted.await(2, TimeUnit.SECONDS))

            viewModel.beginStroke(InkPoint(9f, 9f))
            releasePut.countDown()
            await { viewModel.state.value.syncState == NotebookSyncState.SAVED }

            assertEquals(listOf(InkPoint(9f, 9f)), viewModel.state.value.activePoints)
        } finally {
            releasePut.countDown()
            server.shutdown()
        }
    }

    @Test fun delayedOfflineSaveRemainsRetryableAfterAnotherStrokeIsCancelled() = runBlocking {
        val putStarted = CountDownLatch(1)
        val releasePut = CountDownLatch(1)
        val server = MockWebServer().apply {
            dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse = when (request.method) {
                    "GET" -> pageResponse(1, "server", "etag-1")
                    "PUT" -> {
                        putStarted.countDown()
                        check(releasePut.await(2, TimeUnit.SECONDS))
                        MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST)
                    }
                    else -> MockResponse().setResponseCode(404)
                }
            }
            start()
        }
        try {
            val viewModel = NotebookViewModel("note", NotebookRepository(CloudShelfApi(server.url("/").toString()), FakeNotebookPageDao()))
            viewModel.configure(details(pageCount = 1))
            await { !viewModel.state.value.pageLoading }
            viewModel.beginStroke(InkPoint(1f, 1f))
            viewModel.finishStroke()
            assertTrue(putStarted.await(2, TimeUnit.SECONDS))

            viewModel.beginStroke(InkPoint(9f, 9f))
            viewModel.cancelStroke()
            releasePut.countDown()
            await { viewModel.state.value.syncState == NotebookSyncState.OFFLINE }

            assertTrue(viewModel.state.value.activePoints.isEmpty())
            assertTrue(viewModel.state.value.message?.isNotBlank() == true)
        } finally {
            releasePut.countDown()
            server.shutdown()
        }
    }

    @Test fun pageNavigationBlanksAndBlocksMutationUntilDestinationLoads() = runBlocking {
        val secondGetStarted = CountDownLatch(1)
        val releaseSecondGet = CountDownLatch(1)
        val server = MockWebServer().apply {
            dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    val index = request.path?.substringAfterLast('/')?.toIntOrNull() ?: -1
                    return if (index == 1) {
                        secondGetStarted.countDown()
                        check(releaseSecondGet.await(2, TimeUnit.SECONDS))
                        pageResponse(1, "destination", "etag-page-1")
                    } else {
                        pageResponse(1, "source", "etag-page-0")
                    }
                }
            }
            start()
        }
        try {
            val viewModel = NotebookViewModel("note", NotebookRepository(CloudShelfApi(server.url("/").toString()), FakeNotebookPageDao()))
            viewModel.configure(details(pageCount = 2))
            await { !viewModel.state.value.pageLoading }
            assertEquals("source", viewModel.state.value.document.strokes.single().id)

            viewModel.nextPage()
            assertTrue(secondGetStarted.await(2, TimeUnit.SECONDS))
            assertTrue(viewModel.state.value.pageLoading)
            assertTrue(viewModel.state.value.document.strokes.isEmpty())
            viewModel.beginStroke(InkPoint(5f, 5f))
            viewModel.undo()
            viewModel.clearPage()
            viewModel.finishStroke()
            assertTrue(viewModel.state.value.activePoints.isEmpty())
            assertTrue(viewModel.state.value.document.strokes.isEmpty())

            releaseSecondGet.countDown()
            await { !viewModel.state.value.pageLoading }
            assertEquals(1, viewModel.state.value.pageIndex)
            assertEquals("destination", viewModel.state.value.document.strokes.single().id)
            assertFalse(viewModel.state.value.pageLoading)
        } finally {
            releaseSecondGet.countDown()
            server.shutdown()
        }
    }

    @Test fun delayedAddPageBlocksDrawingUntilNewPageLoads() = runBlocking {
        val postStarted = CountDownLatch(1)
        val releasePost = CountDownLatch(1)
        val server = MockWebServer().apply {
            dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse = when (request.method) {
                    "POST" -> {
                        postStarted.countDown()
                        check(releasePost.await(2, TimeUnit.SECONDS))
                        addPageResponse(1)
                    }
                    "GET" -> pageResponse(1, if (request.path?.endsWith("/1") == true) "added" else "source", "etag-page")
                    else -> MockResponse().setResponseCode(404)
                }
            }
            start()
        }
        try {
            val viewModel = NotebookViewModel("note", NotebookRepository(CloudShelfApi(server.url("/").toString()), FakeNotebookPageDao()))
            viewModel.configure(details(pageCount = 1))
            await { !viewModel.state.value.pageLoading }

            viewModel.addPage()
            assertTrue(postStarted.await(2, TimeUnit.SECONDS))
            assertTrue(viewModel.state.value.addingPage)
            viewModel.beginStroke(InkPoint(5f, 5f))
            viewModel.appendPoint(InkPoint(6f, 6f))
            viewModel.finishStroke()
            viewModel.undo()
            viewModel.clearPage()
            assertTrue(viewModel.state.value.activePoints.isEmpty())
            assertEquals("source", viewModel.state.value.document.strokes.single().id)

            releasePost.countDown()
            await { !viewModel.state.value.addingPage && !viewModel.state.value.pageLoading }
            assertEquals(1, viewModel.state.value.pageIndex)
            assertEquals("added", viewModel.state.value.document.strokes.single().id)
        } finally {
            releasePost.countDown()
            server.shutdown()
        }
    }

    @Test fun delayedAddPageBlocksEarlierPageNavigationAndReload() = runBlocking {
        val postStarted = CountDownLatch(1)
        val releasePost = CountDownLatch(1)
        val server = MockWebServer().apply {
            dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse = when (request.method) {
                    "POST" -> {
                        postStarted.countDown()
                        check(releasePost.await(2, TimeUnit.SECONDS))
                        addPageResponse(2)
                    }
                    "GET" -> {
                        val index = request.path?.substringAfterLast('/')?.toIntOrNull() ?: 0
                        pageResponse(1, "page-$index", "etag-$index")
                    }
                    else -> MockResponse().setResponseCode(404)
                }
            }
            start()
        }
        try {
            val viewModel = NotebookViewModel("note", NotebookRepository(CloudShelfApi(server.url("/").toString()), FakeNotebookPageDao()))
            viewModel.configure(details(pageCount = 2))
            await { !viewModel.state.value.pageLoading }
            viewModel.nextPage()
            await { !viewModel.state.value.pageLoading && viewModel.state.value.pageIndex == 1 }

            viewModel.addPage()
            assertTrue(postStarted.await(2, TimeUnit.SECONDS))
            val requestsBeforeAttempts = server.requestCount
            viewModel.previousPage()
            viewModel.nextPage()
            viewModel.reloadServerPage()
            delay(100)
            assertEquals(1, viewModel.state.value.pageIndex)
            assertTrue(viewModel.state.value.addingPage)
            assertEquals(requestsBeforeAttempts, server.requestCount)

            releasePost.countDown()
            await { !viewModel.state.value.addingPage && !viewModel.state.value.pageLoading }
            assertEquals(2, viewModel.state.value.pageIndex)
            assertEquals(3, viewModel.state.value.pageCount)
        } finally {
            releasePost.countDown()
            server.shutdown()
        }
    }

    @Test fun pausedSyncCannotOverwriteNewerCompletedDocument() = runBlocking {
        val firstPutStarted = CountDownLatch(1)
        val releaseFirstPut = CountDownLatch(1)
        var putCount = 0
        val server = MockWebServer().apply {
            dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    if (request.method != "PUT") return MockResponse().setResponseCode(404)
                    putCount++
                    if (putCount == 1) {
                        firstPutStarted.countDown()
                        check(releaseFirstPut.await(2, TimeUnit.SECONDS))
                        return pageResponse(2, "older", "etag-2")
                    }
                    return pageResponse(3, "newer", "etag-3")
                }
            }
            start()
        }
        try {
            val initial = NotebookPageDraftEntity("note", 0, InkJson.encode(document("older")), 1, "etag-1", true, 1)
            val dao = FakeNotebookPageDao(initial)
            val repository = NotebookRepository(CloudShelfApi(server.url("/").toString()), dao, clock = { 10 })
            val sync = async(start = CoroutineStart.UNDISPATCHED) { repository.retrySave("note", 0) }
            assertTrue(firstPutStarted.await(2, TimeUnit.SECONDS))

            val save = async { repository.saveCompletedDocument("note", 0, document("newer")) }
            await { dao.value?.let { InkJson.decode(it.pageJson).strokes.singleOrNull()?.id == "newer" } == true }
            releaseFirstPut.countDown()
            sync.await()
            save.await()

            assertEquals("newer", InkJson.decode(dao.value!!.pageJson).strokes.single().id)
            assertEquals(3, dao.value!!.serverRevision)
            assertFalse(dao.value!!.dirty)
            assertEquals(2, putCount)
        } finally {
            releaseFirstPut.countDown()
            server.shutdown()
        }
    }

    @Test fun lastViewedPageIsSeparateFromDirtyInk() = runBlocking {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(503)); server.start()
            val draft = NotebookPageDraftEntity("note", 4, InkJson.encode(document("local-ink")), 1, "etag-1", true, 10)
            val dao = FakeNotebookPageDao(draft)
            val viewed = java.util.concurrent.CopyOnWriteArrayList<Int>()
            val model = NotebookViewModel("note", NotebookRepository(CloudShelfApi(server.url("/").toString()), dao),
                lastViewedPage = { 4 }, onViewedPage = { _, page -> viewed.add(page) })
            model.configure(details(10)); await { !model.state.value.pageLoading }
            assertEquals(4, model.state.value.pageIndex)
            assertEquals(listOf(4), viewed.toList())
            assertEquals(draft, dao.value)
            assertEquals("local-ink", model.state.value.document.strokes.single().id)
            assertEquals(1, server.requestCount)
        }
    }

    private suspend fun await(predicate: () -> Boolean) {
        repeat(200) {
            if (predicate()) return
            delay(10)
        }
        throw AssertionError("condition was not reached")
    }

    private fun details(pageCount: Int) = MediaDetails.Notebook(
        description = null,
        coverColor = "#123456",
        coverStyle = "plain",
        bindingStyle = "spiral",
        pageWidthMm = 148f,
        pageHeightMm = 210f,
        paperStyle = "blank",
        lineSpacingMm = 7f,
        pageCount = pageCount,
        revision = 1,
        updatedAt = "now",
    )

    private fun document(id: String) = InkDocument(listOf(InkStroke(id = id, points = listOf(InkPoint(1f, 1f)))))

    private fun addPageResponse(index: Int) = MockResponse()
        .setResponseCode(201)
        .setHeader("Content-Type", "application/json")
        .setBody("""{"schema":"cloudshelf/v1","data":{"notebookId":"note","pageIndex":$index,"revision":1}}""")

    private fun pageResponse(revision: Int, strokeId: String, etag: String) = MockResponse()
        .setResponseCode(200)
        .setHeader("Content-Type", "application/json")
        .setHeader("ETag", etag)
        .setBody(
            """{"schema":"cloudshelf/v1","data":{"notebookId":"note","pageIndex":0,"revision":$revision,"updatedAt":"now","ink":${InkJson.encode(document(strokeId))}}}""",
        )

    private class FakeNotebookPageDao(initial: NotebookPageDraftEntity? = null) : NotebookPageDao {
        @Volatile var value: NotebookPageDraftEntity? = initial

        override suspend fun page(notebookId: String, pageIndex: Int): NotebookPageDraftEntity? = value
        override fun observePage(notebookId: String, pageIndex: Int): Flow<NotebookPageDraftEntity?> = flowOf(value)
        override suspend fun put(value: NotebookPageDraftEntity) { this.value = value }

        override suspend fun saveCompletedStroke(notebookId: String, pageIndex: Int, pageJson: String, now: Long) {
            val current = value
            value = NotebookPageDraftEntity(
                notebookId = notebookId,
                pageIndex = pageIndex,
                pageJson = pageJson,
                serverRevision = current?.serverRevision ?: 0,
                serverEtag = current?.serverEtag.orEmpty(),
                dirty = true,
                updatedAt = maxOf(now, (current?.updatedAt ?: 0L) + 1L),
            )
        }
    }
}
