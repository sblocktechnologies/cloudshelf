package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.Context
import android.net.Uri
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.await
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import com.sblock.cloudshelf.data.local.MediaFileEntity
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Locale
import kotlin.coroutines.coroutineContext

class ComicDownloadWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    private val dao = CloudShelfDatabase.get(context).catalogDao()
    private val storage = ComicStorage(context)

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val itemId = inputData.getString(KEY_ITEM_ID) ?: return@withContext Result.failure()
        val fileId = inputData.getString(KEY_FILE_ID) ?: return@withContext Result.failure()
        val sha = inputData.getString(KEY_SHA256) ?: return@withContext Result.failure()
        val expectedFiles = dao.files(itemId)
        val file = expectedFiles.firstOrNull { it.id == fileId && it.sha256.equals(sha, true) }
            ?: return@withContext Result.failure(errorData("Catalog changed before download started"))
        if (storage.format(file) == null) return@withContext Result.failure(errorData("Unsupported comic format"))
        try {
            if (!dao.setComicDownloadStateIfActive(itemId, expectedFiles, "DOWNLOADING", 0f)) return@withContext Result.failure()
            val partial = storage.partialFile(itemId, file)
            if (partial.length() > file.size) FileOutputStream(partial, false).use { it.fd.sync() }
            ComicDownloadEngine.download(file, partial, token(), storage::requireSpace) { received ->
                coroutineContext.ensureActive()
                val progress = (received.toDouble() / file.size.coerceAtLeast(1)).toFloat().coerceIn(0f, 1f)
                setProgress(Data.Builder().putFloat(KEY_PROGRESS, progress).build())
                if (!dao.setComicDownloadStateIfActive(itemId, expectedFiles, "DOWNLOADING", progress)) throw StaleComicDownloadException()
            }
            coroutineContext.ensureActive()
            if (!dao.setComicDownloadStateIfActive(itemId, expectedFiles, "VERIFYING", 1f)) throw StaleComicDownloadException()
            val published = storage.publishVerified(itemId, file, partial)
            if (!dao.publishDownloadedComic(itemId, expectedFiles, file.id, Uri.fromFile(published).toString(), requireVerifying = true)) {
                published.delete()
                throw StaleComicDownloadException()
            }
            Result.success()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: StaleComicDownloadException) {
            Result.failure(errorData("Catalog changed during download"))
        } catch (error: Exception) {
            val message = error.message ?: "Comic download failed"
            if (error is IOException && error !is LowComicStorageException && runAttemptCount < 3) {
                dao.setComicDownloadStateIfActive(itemId, expectedFiles, "QUEUED", 0f, message)
                Result.retry()
            } else {
                dao.setComicDownloadStateIfActive(itemId, expectedFiles, "ERROR", 0f, message)
                Result.failure(errorData(message))
            }
        }
    }

    private fun token(): String? = applicationContext.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        .getString("access_token", null)?.takeIf { it.isNotBlank() }

    companion object {
        const val KEY_ITEM_ID = "item_id"
        const val KEY_FILE_ID = "file_id"
        const val KEY_SHA256 = "sha256"
        const val KEY_PROGRESS = "progress"
        const val KEY_ERROR = "error"

        fun enqueue(context: Context, itemId: String, file: MediaFileEntity) {
            val request = OneTimeWorkRequestBuilder<ComicDownloadWorker>()
                .setInputData(Data.Builder().putString(KEY_ITEM_ID, itemId).putString(KEY_FILE_ID, file.id).putString(KEY_SHA256, file.sha256).build())
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .addTag(itemTag(itemId))
                .addTag(workName(itemId, file.sha256))
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(workName(itemId, file.sha256), ExistingWorkPolicy.KEEP, request)
        }

        suspend fun cancel(context: Context, itemId: String) {
            WorkManager.getInstance(context).cancelAllWorkByTag(itemTag(itemId)).await()
        }
        fun workName(itemId: String, sha256: String) = "comic-download-$itemId-${sha256.lowercase(Locale.ROOT)}"
        private fun itemTag(itemId: String) = "comic-download-$itemId"
        private fun errorData(message: String) = Data.Builder().putString(KEY_ERROR, message).build()
    }
}

internal object ComicDownloadEngine {
    private const val BUFFER_SIZE = 256 * 1024

    suspend fun download(
        file: MediaFileEntity,
        partial: File,
        token: String?,
        requireSpace: (Long) -> Unit = {},
        progress: suspend (Long) -> Unit,
    ) {
        partial.parentFile?.mkdirs()
        var offset = partial.length().coerceAtMost(file.size)
        var digest = MessageDigest.getInstance("SHA-256")
        if (offset > 0) hashPrefix(partial, digest, progress)
        if (offset == file.size) {
            if (digest.hexDigest().equals(file.sha256, true)) {
                progress(offset)
                return
            }
            FileOutputStream(partial, false).use { it.fd.sync() }
            offset = 0
            digest = MessageDigest.getInstance("SHA-256")
        }
        requireSpace((file.size - offset).coerceAtLeast(0))
        var connection = open(file.contentUrl, offset, token)
        val status = connection.responseCode
        if (offset > 0 && status == HttpURLConnection.HTTP_OK) {
            connection.disconnect()
            FileOutputStream(partial, false).use { it.fd.sync() }
            offset = 0
            digest = MessageDigest.getInstance("SHA-256")
            connection = open(file.contentUrl, 0, token)
        } else if (offset > 0 && status == HttpURLConnection.HTTP_PARTIAL) {
            try {
                requireContentRange(connection.getHeaderField("Content-Range"), offset, file.size)
            } catch (error: Exception) {
                connection.disconnect()
                throw error
            }
        }
        try {
            val response = connection.responseCode
            if (response != HttpURLConnection.HTTP_OK && response != HttpURLConnection.HTTP_PARTIAL) throw IOException("Server returned HTTP $response")
            if (offset == 0L && response == HttpURLConnection.HTTP_PARTIAL) requireContentRange(connection.getHeaderField("Content-Range"), 0, file.size)
            var received = offset
            BufferedInputStream(connection.inputStream, BUFFER_SIZE).use { input ->
                FileOutputStream(partial, offset > 0).use { output ->
                    val buffer = ByteArray(BUFFER_SIZE)
                    while (true) {
                        coroutineContext.ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (received + count > file.size) throw IOException("Download exceeded expected size")
                        output.write(buffer, 0, count)
                        digest.update(buffer, 0, count)
                        received += count
                        progress(received)
                    }
                    output.flush()
                    output.fd.sync()
                }
            }
            if (received != file.size) throw IOException("Expected ${file.size} bytes but received $received")
            val actual = digest.hexDigest()
            if (!actual.equals(file.sha256, true)) {
                partial.delete()
                throw IOException("SHA-256 verification failed for ${file.name}")
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun open(value: String, offset: Long, token: String?): HttpURLConnection = (URL(value).openConnection() as HttpURLConnection).apply {
        connectTimeout = 15_000
        readTimeout = 30_000
        setRequestProperty("Accept-Encoding", "identity")
        token?.let { setRequestProperty("Authorization", "Bearer $it") }
        if (offset > 0) setRequestProperty("Range", "bytes=$offset-")
    }

    private fun requireContentRange(value: String?, offset: Long, expectedSize: Long) {
        val match = Regex("bytes (\\d+)-(\\d+)/(\\d+)").matchEntire(value.orEmpty())
            ?: throw IOException("Invalid Content-Range")
        val start = match.groupValues[1].toLong()
        val end = match.groupValues[2].toLong()
        val total = match.groupValues[3].toLong()
        if (start != offset || end != expectedSize - 1 || total != expectedSize) throw IOException("Unexpected Content-Range")
    }

    private suspend fun hashPrefix(file: File, digest: MessageDigest, progress: suspend (Long) -> Unit) {
        var hashed = 0L
        FileInputStream(file).buffered().use { input ->
            val buffer = ByteArray(BUFFER_SIZE)
            while (true) {
                coroutineContext.ensureActive()
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
                hashed += count
                progress(hashed)
                yield()
            }
        }
    }

    private fun MessageDigest.hexDigest(): String = digest().joinToString("") {
        String.format(Locale.ROOT, "%02x", it.toInt() and 0xff)
    }
}

private class StaleComicDownloadException : IOException("Catalog changed during download")
