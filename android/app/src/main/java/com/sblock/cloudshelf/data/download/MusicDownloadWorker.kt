package com.sblock.cloudshelf.data.download

import android.content.Context
import android.net.Uri
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.NetworkType
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.data.local.MediaFileEntity
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/** Downloads one canonical music track into app-private storage and publishes it only after exact verification. */
class MusicDownloadWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    private val dao = (context.applicationContext as CloudShelfApplication).database.catalogDao()

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        downloadMutex.withLock {
        val itemId = inputData.getString(KEY_ITEM_ID).orEmpty()
        val aggregate = dao.item(itemId) ?: return@withContext Result.failure()
        if (aggregate.item.type != "music") return@withContext Result.failure()
        val file = aggregate.files.firstOrNull { it.role == "primary" } ?: return@withContext Result.failure()
        if (!MusicStorage.validIdentity(itemId, file.sha256)) return@withContext fail(itemId, file, "Invalid catalog identity")
        val storage = MusicStorage(applicationContext)
        val target = storage.canonicalFile(itemId, file)
        val partial = storage.partialFile(itemId, file)
        try {
            if (verifyMusicFile(target, file.size, file.sha256)) {
                if (!dao.setDownloadStateIfCurrent(itemId, listOf(file), "VERIFYING", 1f)) return@withContext Result.failure()
                return@withContext if (dao.publishDownloadedMusic(itemId, file, Uri.fromFile(target).toString())) Result.success() else Result.failure()
            }
            target.delete()
            if (partial.length() > file.size) partial.delete()
            if (!dao.setDownloadStateIfCurrent(itemId, listOf(file), "DOWNLOADING", fraction(partial.length(), file.size))) return@withContext Result.failure()
            download(file, partial, itemId)
            if (isStopped) throw CancellationException("download cancelled")
            if (!dao.setDownloadStateIfCurrent(itemId, listOf(file), "VERIFYING", 1f)) {
                partial.delete()
                return@withContext Result.failure()
            }
            if (partial.length() != file.size) return@withContext fail(itemId, file, "Downloaded size did not match catalog")
            if (!verifyMusicFile(partial, file.size, file.sha256)) return@withContext fail(itemId, file, "Downloaded SHA-256 did not match catalog")
            if (!partial.renameTo(target)) {
                FileOutputStream(target).use { output -> partial.inputStream().use { it.copyTo(output) }; output.fd.sync() }
                partial.delete()
            }
            if (!dao.publishDownloadedMusic(itemId, file, Uri.fromFile(target).toString())) {
                target.delete()
                return@withContext Result.failure()
            }
            Result.success()
        } catch (cancelled: CancellationException) {
            dao.setDownloadStateIfCurrent(itemId, listOf(file), "REMOTE", 0f)
            throw cancelled
        } catch (error: Exception) {
            fail(itemId, file, error.message ?: "Music download failed")
        }
        }
    }

    private suspend fun download(file: MediaFileEntity, partial: File, itemId: String) {
        var offset = partial.takeIf { it.isFile }?.length() ?: 0L
        val preferences = applicationContext.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        val token = preferences.getString("access_token", null).orEmpty()
        var connection = openMusicDownloadConnection(file.contentUrl, offset, token)
        var status = connection.responseCode
        if (offset > 0 && status == HttpURLConnection.HTTP_OK) {
            connection.disconnect()
            partial.delete()
            offset = 0
            connection = openMusicDownloadConnection(file.contentUrl, 0, token)
            status = connection.responseCode
        }
        if (status !in listOf(HttpURLConnection.HTTP_OK, HttpURLConnection.HTTP_PARTIAL)) {
            connection.disconnect()
            throw IllegalStateException("CloudShelf returned HTTP $status")
        }
        if (offset > 0) {
            val range = connection.getHeaderField("Content-Range").orEmpty()
            if (status != HttpURLConnection.HTTP_PARTIAL || !range.startsWith("bytes $offset-")) {
                connection.disconnect()
                throw IllegalStateException("Server returned an invalid resume range")
            }
        }
        try {
            FileOutputStream(partial, offset > 0).use { output ->
                connection.inputStream.use { input ->
                    val buffer = ByteArray(64 * 1024)
                    var total = offset
                    while (true) {
                        if (isStopped) throw CancellationException("download cancelled")
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        if (total > file.size) throw IllegalStateException("Download exceeded catalog size")
                        output.write(buffer, 0, count)
                        dao.setDownloadStateIfCurrent(itemId, listOf(file), "DOWNLOADING", fraction(total, file.size))
                        setProgress(Data.Builder().putLong(KEY_BYTES, total).putLong(KEY_TOTAL, file.size).build())
                    }
                    output.fd.sync()
                }
            }
        } finally {
            connection.disconnect()
        }
    }

    private suspend fun fail(itemId: String, file: MediaFileEntity, message: String): Result {
        dao.setDownloadStateIfCurrent(itemId, listOf(file), "ERROR", 0f, message.take(300))
        return Result.failure(Data.Builder().putString(KEY_ERROR, message.take(300)).build())
    }

    companion object {
        private const val KEY_ITEM_ID = "itemId"
        const val KEY_BYTES = "bytes"
        const val KEY_TOTAL = "total"
        const val KEY_ERROR = "error"

        private val downloadMutex = Mutex()

        fun enqueue(context: Context, itemId: String) {
            CoroutineScope(Dispatchers.IO).launch {
                val dao = (context.applicationContext as CloudShelfApplication).database.catalogDao()
                val item = dao.item(itemId) ?: return@launch
                if (item.item.downloadState in setOf("QUEUED", "DOWNLOADING", "VERIFYING") || item.files.any { !it.localUri.isNullOrBlank() }) return@launch
                if (!dao.setDownloadStateIfCurrent(itemId, item.files, "QUEUED", 0f)) return@launch
                val request = OneTimeWorkRequestBuilder<MusicDownloadWorker>()
                    .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                    .setInputData(Data.Builder().putString(KEY_ITEM_ID, itemId).build())
                    .build()
                WorkManager.getInstance(context).enqueueUniqueWork(workName(itemId), ExistingWorkPolicy.KEEP, request)
            }
        }

        fun enqueueAlbum(context: Context, tracks: List<com.sblock.cloudshelf.core.model.MediaItem>) {
            tracks.filterNot { it.isCached }.forEach { enqueue(context, it.id) }
        }

        fun cancel(context: Context, itemId: String) {
            WorkManager.getInstance(context).cancelUniqueWork(workName(itemId))
            CoroutineScope(Dispatchers.IO).launch {
                val dao = (context.applicationContext as CloudShelfApplication).database.catalogDao()
                val item = dao.item(itemId) ?: return@launch
                val state = if (item.files.any { !it.localUri.isNullOrBlank() }) "CACHED" else "REMOTE"
                dao.setDownloadStateIfCurrent(itemId, item.files, state, if (state == "CACHED") 1f else 0f)
            }
        }

        fun remove(context: Context, itemId: String) {
            cancel(context, itemId)
            CoroutineScope(Dispatchers.IO).launch {
                val dao = (context.applicationContext as CloudShelfApplication).database.catalogDao()
                val aggregate = dao.item(itemId) ?: return@launch
                val file = aggregate.files.firstOrNull { it.role == "primary" } ?: return@launch
                MusicStorage(context).delete(itemId)
                dao.removeDownloadedMusic(itemId, file)
            }
        }

        fun removeAlbum(context: Context, tracks: List<com.sblock.cloudshelf.core.model.MediaItem>) = tracks.forEach { remove(context, it.id) }
        private fun workName(itemId: String) = "music-track-$itemId"
    }
}

internal class MusicStorage(context: Context) {
    private val root = File(context.filesDir, "music").apply { mkdirs() }

    fun canonicalFile(itemId: String, file: MediaFileEntity): File = File(root, "$itemId-${file.sha256.lowercase()}.${extension(file)}")
    fun partialFile(itemId: String, file: MediaFileEntity): File = File(root, "$itemId-${file.sha256.lowercase()}.part")
    fun delete(itemId: String) {
        if (!itemId.matches(Regex("[A-Za-z0-9_-]{1,128}"))) return
        root.listFiles()?.filter { it.name.startsWith("$itemId-") }?.forEach { it.delete() }
    }

    fun cleanupOrphans(currentFiles: List<MediaFileEntity>) {
        val expected = currentFiles.filter { validIdentity(it.itemId, it.sha256) }.flatMap { file ->
            listOf(canonicalFile(file.itemId, file).name, partialFile(file.itemId, file).name)
        }.toSet()
        root.listFiles()?.filter { it.isFile && it.name !in expected }?.forEach { it.delete() }
    }

    private fun extension(file: MediaFileEntity): String = file.relativePath.substringAfterLast('.', "audio").lowercase().takeIf { it.matches(Regex("[a-z0-9]{1,8}")) } ?: "audio"

    companion object {
        fun validIdentity(itemId: String, sha256: String) = itemId.matches(Regex("[A-Za-z0-9_-]{1,128}")) && sha256.matches(Regex("[A-Fa-f0-9]{64}"))
    }
}

internal fun openMusicDownloadConnection(url: String, offset: Long, token: String): HttpURLConnection = (URL(url).openConnection() as HttpURLConnection).apply {
    connectTimeout = 15_000
    readTimeout = 30_000
    setRequestProperty("Accept-Encoding", "identity")
    if (token.isNotBlank()) setRequestProperty("Authorization", "Bearer $token")
    if (offset > 0) setRequestProperty("Range", "bytes=$offset-")
}

private fun fraction(bytes: Long, total: Long): Float = if (total <= 0) 0f else (bytes.toDouble() / total).toFloat().coerceIn(0f, 1f)
internal fun verifyMusicFile(file: File, expectedSize: Long, expectedSha256: String): Boolean =
    file.isFile && file.length() == expectedSize && runCatching { sha256(file).equals(expectedSha256, true) }.getOrDefault(false)

private fun sha256(file: File): String = file.inputStream().use { input ->
    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(64 * 1024)
    while (true) {
        val count = input.read(buffer)
        if (count < 0) break
        digest.update(buffer, 0, count)
    }
    digest.digest().joinToString("") { "%02x".format(it) }
}
