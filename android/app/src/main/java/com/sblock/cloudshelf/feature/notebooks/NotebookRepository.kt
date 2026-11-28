package com.sblock.cloudshelf.feature.notebooks

import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.api.NotebookApiResult
import com.sblock.cloudshelf.data.local.NotebookPageDao
import com.sblock.cloudshelf.data.local.NotebookPageDraftEntity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

enum class NotebookSyncState { OFFLINE, SAVING, SAVED, CONFLICT, ERROR }

data class NotebookPageState(
    val document: InkDocument,
    val syncState: NotebookSyncState,
    val message: String? = null,
)

class NotebookRepository(
    private val api: CloudShelfApi,
    private val dao: NotebookPageDao,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private val persistenceMutex = Mutex()
    private val syncMutex = Mutex()

    suspend fun openPage(notebookId: String, pageIndex: Int, reloadDirty: Boolean = false): NotebookPageState =
        syncMutex.withLock {
            withContext(Dispatchers.IO) {
                val beforeRequest = persistenceMutex.withLock { dao.page(notebookId, pageIndex) }
                when (val remote = api.notebookPage(notebookId, pageIndex)) {
                    is NotebookApiResult.Success -> {
                        val page = remote.value
                        var syncCurrent = false
                        val reconciled = persistenceMutex.withLock {
                            val current = dao.page(notebookId, pageIndex)
                            val changedDuringRequest = current?.updatedAt != beforeRequest?.updatedAt || current?.pageJson != beforeRequest?.pageJson
                            if (current?.dirty == true && (!reloadDirty || changedDuringRequest)) {
                                when {
                                    current.serverRevision == 0 -> unknownBaseConflict(current)
                                    current.serverRevision != page.revision -> conflict(current)
                                    else -> {
                                        syncCurrent = true
                                        NotebookPageState(decode(current.pageJson), NotebookSyncState.SAVING)
                                    }
                                }
                            } else {
                                dao.put(NotebookPageDraftEntity(notebookId, pageIndex, InkJson.encode(page.ink), page.revision, page.etag, false, clock()))
                                NotebookPageState(page.ink, NotebookSyncState.SAVED)
                            }
                        }
                        if (syncCurrent) syncDirtyLocked(notebookId, pageIndex) else reconciled
                    }
                    is NotebookApiResult.Conflict -> persistenceMutex.withLock { localState(dao.page(notebookId, pageIndex), remote.message) }
                    is NotebookApiResult.HttpError -> persistenceMutex.withLock { localState(dao.page(notebookId, pageIndex), remote.message, NotebookSyncState.ERROR) }
                    is NotebookApiResult.NetworkError -> persistenceMutex.withLock { localState(dao.page(notebookId, pageIndex), remote.message) }
                }
            }
        }

    /** Room persistence is ordered and non-cancellable once invoked; network synchronization follows separately. */
    suspend fun saveCompletedDocument(notebookId: String, pageIndex: Int, document: InkDocument): NotebookPageState =
        withContext(NonCancellable) {
            persistenceMutex.withLock {
                withContext(Dispatchers.IO) {
                    dao.saveCompletedStroke(notebookId, pageIndex, InkJson.encode(document), clock())
                }
            }
            syncMutex.withLock { withContext(Dispatchers.IO) { syncDirtyLocked(notebookId, pageIndex) } }
        }

    /** Retry with the persisted baseline ETag; this never rebases or force-overwrites. */
    suspend fun retrySave(notebookId: String, pageIndex: Int): NotebookPageState = syncMutex.withLock {
        withContext(Dispatchers.IO) { syncDirtyLocked(notebookId, pageIndex) }
    }

    /** Explicit conflict action: fetch the latest ETag and overwrite it with the local document. */
    suspend fun retryConflict(notebookId: String, pageIndex: Int): NotebookPageState = syncMutex.withLock {
        withContext(Dispatchers.IO) {
            val local = persistenceMutex.withLock { dao.page(notebookId, pageIndex) }
                ?: return@withContext NotebookPageState(InkDocument(), NotebookSyncState.ERROR, "Local draft is unavailable")
            when (val latest = api.notebookPage(notebookId, pageIndex)) {
                is NotebookApiResult.Success -> {
                    persistenceMutex.withLock {
                        val current = dao.page(notebookId, pageIndex) ?: local
                        dao.put(current.copy(serverRevision = latest.value.revision, serverEtag = latest.value.etag))
                    }
                    syncDirtyLocked(notebookId, pageIndex)
                }
                is NotebookApiResult.Conflict -> persistenceMutex.withLock { localState(dao.page(notebookId, pageIndex) ?: local, latest.message, NotebookSyncState.CONFLICT) }
                is NotebookApiResult.HttpError -> persistenceMutex.withLock { localState(dao.page(notebookId, pageIndex) ?: local, latest.message, NotebookSyncState.ERROR) }
                is NotebookApiResult.NetworkError -> persistenceMutex.withLock { localState(dao.page(notebookId, pageIndex) ?: local, latest.message) }
            }
        }
    }

    suspend fun addPage(notebookId: String): Result<Int> = withContext(Dispatchers.IO) {
        when (val result = api.addNotebookPage(notebookId)) {
            is NotebookApiResult.Success -> {
                val (index, revision) = result.value
                persistenceMutex.withLock {
                    dao.put(NotebookPageDraftEntity(notebookId, index, InkJson.encode(InkDocument()), revision, "", false, clock()))
                }
                Result.success(index)
            }
            is NotebookApiResult.Conflict -> Result.failure(IllegalStateException(result.message))
            is NotebookApiResult.HttpError -> Result.failure(IllegalStateException(result.message))
            is NotebookApiResult.NetworkError -> Result.failure(IllegalStateException("A connection is required to add a page. ${result.message}"))
        }
    }

    private suspend fun syncDirtyLocked(notebookId: String, pageIndex: Int): NotebookPageState {
        val local = persistenceMutex.withLock { dao.page(notebookId, pageIndex) }
            ?: return NotebookPageState(InkDocument(), NotebookSyncState.ERROR, "Draft is unavailable")
        val document = decode(local.pageJson)
        if (!local.dirty) return NotebookPageState(document, NotebookSyncState.SAVED)
        if (local.serverEtag.isBlank() || local.serverRevision == 0) return unknownBaseConflict(local)
        // Never hold persistenceMutex during network I/O. Re-enter it for one
        // atomic read/decision/write so a completed stroke cannot be replaced.
        return when (val result = api.saveNotebookPage(notebookId, pageIndex, local.serverEtag, document)) {
            is NotebookApiResult.Success -> persistenceMutex.withLock {
                val page = result.value
                val current = dao.page(notebookId, pageIndex)
                if (current != null && (current.updatedAt != local.updatedAt || current.pageJson != local.pageJson)) {
                    dao.put(current.copy(serverRevision = page.revision, serverEtag = page.etag, dirty = true))
                    NotebookPageState(decode(current.pageJson), NotebookSyncState.SAVING)
                } else {
                    dao.put(local.copy(pageJson = InkJson.encode(page.ink), serverRevision = page.revision, serverEtag = page.etag, dirty = false, updatedAt = clock()))
                    NotebookPageState(page.ink, NotebookSyncState.SAVED)
                }
            }
            is NotebookApiResult.Conflict -> persistenceMutex.withLock { conflict(dao.page(notebookId, pageIndex) ?: local) }
            is NotebookApiResult.HttpError -> persistenceMutex.withLock {
                val current = dao.page(notebookId, pageIndex) ?: local
                NotebookPageState(decode(current.pageJson), NotebookSyncState.ERROR, result.message)
            }
            is NotebookApiResult.NetworkError -> persistenceMutex.withLock {
                val current = dao.page(notebookId, pageIndex) ?: local
                NotebookPageState(decode(current.pageJson), NotebookSyncState.OFFLINE, "Saved locally. ${result.message}")
            }
        }
    }

    private fun conflict(local: NotebookPageDraftEntity) = NotebookPageState(
        decode(local.pageJson),
        NotebookSyncState.CONFLICT,
        "The server page changed. Retry local ink or reload the server page.",
    )

    private fun unknownBaseConflict(local: NotebookPageDraftEntity) = NotebookPageState(
        decode(local.pageJson),
        NotebookSyncState.CONFLICT,
        "This draft was created before the server page could be loaded. Reload the server page, or explicitly retry local ink to replace it.",
    )

    private fun localState(local: NotebookPageDraftEntity?, message: String, state: NotebookSyncState = NotebookSyncState.OFFLINE): NotebookPageState =
        if (local != null) NotebookPageState(decode(local.pageJson), state, message)
        else NotebookPageState(InkDocument(), state, message)

    private fun decode(json: String): InkDocument = runCatching { InkJson.decode(json) }.getOrDefault(InkDocument())
}
