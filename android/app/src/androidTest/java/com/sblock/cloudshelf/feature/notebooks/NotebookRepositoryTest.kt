package com.sblock.cloudshelf.feature.notebooks

import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.local.NotebookPageDao
import com.sblock.cloudshelf.data.local.NotebookPageDraftEntity
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NotebookRepositoryTest {
    @Test fun unknownBaselineRetryDoesNotContactOrOverwriteServer() = runBlocking {
        val draft = NotebookPageDraftEntity("note", 0, InkJson.encode(document("local")), 0, "", true, 1)
        val dao = FakeNotebookPageDao(draft)
        val repository = NotebookRepository(CloudShelfApi("http://127.0.0.1:1"), dao)

        val state = repository.retrySave("note", 0)

        assertEquals(NotebookSyncState.CONFLICT, state.syncState)
        assertEquals("local", state.document.strokes.single().id)
        assertEquals(0, dao.value?.serverRevision)
    }

    @Test fun completedDocumentsPersistInOrder() = runBlocking {
        val dao = FakeNotebookPageDao(delayFirstWrite = true)
        val repository = NotebookRepository(CloudShelfApi("http://127.0.0.1:1"), dao, clock = { 10 })

        val first = async { repository.saveCompletedDocument("note", 0, document("first")) }
        dao.firstWriteStarted.await()
        val second = async { repository.saveCompletedDocument("note", 0, document("second")) }
        first.await()
        second.await()

        assertEquals("second", InkJson.decode(dao.value!!.pageJson).strokes.single().id)
    }

    @Test fun cancellationAfterSaveStartsCannotCancelRoomPersistence() = runBlocking {
        val dao = FakeNotebookPageDao(delayFirstWrite = true)
        val repository = NotebookRepository(CloudShelfApi("http://127.0.0.1:1"), dao)
        val job = launch { repository.saveCompletedDocument("note", 0, document("durable")) }
        dao.firstWriteStarted.await()

        job.cancelAndJoin()

        assertEquals("durable", InkJson.decode(dao.value!!.pageJson).strokes.single().id)
    }

    private fun document(id: String) = InkDocument(listOf(InkStroke(id = id, points = listOf(InkPoint(1f, 1f)))))

    private class FakeNotebookPageDao(
        initial: NotebookPageDraftEntity? = null,
        private val delayFirstWrite: Boolean = false,
    ) : NotebookPageDao {
        @Volatile var value: NotebookPageDraftEntity? = initial
        val firstWriteStarted = CompletableDeferred<Unit>()
        private var writes = 0

        override suspend fun page(notebookId: String, pageIndex: Int): NotebookPageDraftEntity? = value
        override fun observePage(notebookId: String, pageIndex: Int): Flow<NotebookPageDraftEntity?> = flowOf(value)
        override suspend fun put(value: NotebookPageDraftEntity) { this.value = value }

        override suspend fun saveCompletedStroke(notebookId: String, pageIndex: Int, pageJson: String, now: Long) {
            writes++
            if (writes == 1) {
                firstWriteStarted.complete(Unit)
                if (delayFirstWrite) delay(100)
            }
            val current = value
            value = NotebookPageDraftEntity(
                notebookId,
                pageIndex,
                pageJson,
                current?.serverRevision ?: 0,
                current?.serverEtag.orEmpty(),
                true,
                maxOf(now, (current?.updatedAt ?: 0) + 1),
            )
        }
    }
}
