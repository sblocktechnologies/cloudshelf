package com.sblock.cloudshelf.data

import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.api.CloudShelfApiException
import com.sblock.cloudshelf.data.api.RemoteVideoPlayback
import com.sblock.cloudshelf.data.local.VideoStateDao
import com.sblock.cloudshelf.data.local.VideoWatchStateEntity
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

class VideoStateRepository(private val api: CloudShelfApi, private val dao: VideoStateDao, private val onLocal: (VideoWatchStateEntity) -> Unit = {}) {
    val state: Flow<List<VideoWatchStateEntity>> = dao.observe()
    private val mutex = Mutex()

    suspend fun refresh() = withContext(Dispatchers.IO) {
        for (pending in dao.pending()) syncProgress(pending)
        val remote = api.videoState().items
        mutex.withLock { dao.reconcile(remote, dao.pending()) }
    }

    suspend fun playback(itemId: String): RemoteVideoPlayback = withContext(Dispatchers.IO) { api.videoPlayback(itemId) }

    suspend fun update(itemId: String, sha256: String, position: Double, duration: Double, completed: Boolean) = withContext(Dispatchers.IO) {
        val local = mutex.withLock {
            makeLocal(itemId, sha256, position, duration, completed)?.takeIf { value ->
                if (!dao.itemExists(value.itemId)) false else { onLocal(value); dao.putIfItemExists(value) }
            }
        } ?: return@withContext
        syncProgress(local)
    }

    private suspend fun syncProgress(local: VideoWatchStateEntity) {
        // Network I/O must not hold the local-state lock or block service shutdown.
        val saved = try {
            api.putVideoProgress(local)
        } catch (error: CloudShelfApiException) {
            // Keep the competing local checkpoint. Refreshing must not replace
            // a backward seek or offline change with the server's candidate.
            return
        } catch (_: java.io.IOException) {
            null // Keep pending progress for offline playback.
        } ?: return
        mutex.withLock {
            if (dao.state(local.itemId) == local) dao.putIfItemExists(saved)
        }
    }

    suspend fun saveLocal(itemId: String, sha256: String, position: Double, duration: Double, completed: Boolean) = withContext(Dispatchers.IO + kotlinx.coroutines.NonCancellable) {
        mutex.withLock { makeLocal(itemId, sha256, position, duration, completed)?.let { if (dao.itemExists(it.itemId)) { onLocal(it); dao.putIfItemExists(it) } } }
    }

    private suspend fun makeLocal(itemId: String, sha256: String, position: Double, duration: Double, completed: Boolean): VideoWatchStateEntity? {
        if (!position.isFinite() || !duration.isFinite() || position < 0 || duration <= 0) return null
        val existing = dao.state(itemId)?.takeIf { it.fileSha256.equals(sha256, true) }
        val finalCompleted = completed
        val finalPosition = if (finalCompleted) duration else position.coerceAtMost(duration)
        return VideoWatchStateEntity(itemId, sha256, finalPosition, duration, finalCompleted, existing?.revision ?: 0, Instant.now().toString(), true)
    }

}
