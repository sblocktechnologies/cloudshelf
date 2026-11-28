package com.sblock.cloudshelf.data.download

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.documentfile.provider.DocumentFile
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import com.sblock.cloudshelf.data.local.MediaFileEntity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Locale

class GameDownloadWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    private val dao = CloudShelfDatabase.get(context).catalogDao()
    private val storage = GameStorage(context)

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val itemId = inputData.getString(KEY_ITEM_ID) ?: return@withContext Result.failure()
        setForeground(foregroundInfo())
        val files = dao.files(itemId)
        if (files.isEmpty()) return@withContext Result.failure()
        if (storage.treeUri == null) {
            dao.setDownloadStateIfCurrent(itemId, files, "ERROR", 0f, "Choose a game storage folder first")
            return@withContext Result.failure()
        }
        try {
            requireCurrentRevision(itemId, files, "DOWNLOADING", 0f)
            val total = files.sumOf { it.size }.coerceAtLeast(1)
            var completed = 0L
            val prepared = mutableListOf<Pair<MediaFileEntity, DocumentFile>>()
            for (file in files) {
                if (isStopped) throw IOException("Download cancelled")
                if (storage.isReadable(file.localUri)) {
                    completed += file.size
                    continue
                }
                val part = storage.partial(file)
                var lastProgressUpdate = 0L
                download(file, part, token()) { received ->
                    val progress = ((completed + received).toDouble() / total).toFloat().coerceIn(0f, 1f)
                    val now = System.currentTimeMillis()
                    if (now - lastProgressUpdate >= 300) {
                        setProgress(Data.Builder().putFloat(KEY_PROGRESS, progress).build())
                        requireCurrentRevision(itemId, files, "DOWNLOADING", progress)
                        lastProgressUpdate = now
                    }
                }
                requireCurrentRevision(itemId, files, "VERIFYING", (completed.toDouble() / total).toFloat())
                verify(file, part)
                prepared += file to part
                completed += file.size
            }
            // Publish no local URI until every member of a grouped game verifies.
            val localUris = files.mapNotNull { file -> file.localUri?.let { file.id to it } }.toMap().toMutableMap()
            val finalized = mutableListOf<DocumentFile>()
            for ((file, part) in prepared) {
                val final = storage.finish(file, part)
                finalized += final
                localUris[file.id] = final.uri.toString()
            }
            if (!dao.publishDownloadedFiles(itemId, files, localUris)) {
                finalized.forEach { runCatching { it.delete() } }
                throw StaleCatalogException()
            }
            Result.success()
        } catch (_: StaleCatalogException) {
            Result.failure()
        } catch (error: Exception) {
            Log.w(TAG, "Game download failed for $itemId (attempt ${runAttemptCount + 1})", error)
            dao.setDownloadStateIfCurrent(itemId, files, "ERROR", 0f, downloadErrorMessage(error))
            if (runAttemptCount < MAX_DOWNLOAD_ATTEMPTS && error is IOException && error !is StorageNotConfiguredException) Result.retry() else Result.failure()
        }
    }

    private suspend fun requireCurrentRevision(
        itemId: String,
        files: List<MediaFileEntity>,
        state: String,
        progress: Float,
    ) {
        if (!dao.setDownloadStateIfCurrent(itemId, files, state, progress)) throw StaleCatalogException()
    }

    private suspend fun download(file: MediaFileEntity, part: DocumentFile, token: String?, progress: suspend (Long) -> Unit) {
        var offset = part.length()
        if (offset > file.size) {
            part.delete()
            throw IOException("Partial download is larger than ${file.name}; retry to start over")
        }
        while (offset < file.size) {
            if (isStopped) throw IOException("Download cancelled")
            val end = boundedRangeEnd(offset, file.size, DOWNLOAD_CHUNK_SIZE)
            val connection = openGameDownloadConnection(file.contentUrl, offset, end, token)
            offset += transferChunk(connection, part, offset, end, file.size, progress)
        }
    }

    private suspend fun transferChunk(
        connection: HttpURLConnection,
        destination: DocumentFile,
        start: Long,
        end: Long,
        total: Long,
        progress: suspend (Long) -> Unit,
    ): Long {
        try {
            val status = connection.responseCode
            if (status != HttpURLConnection.HTTP_PARTIAL) throw IOException("Server returned HTTP $status instead of a resumable range")
            val expectedRange = expectedContentRange(start, end, total)
            if (connection.getHeaderField("Content-Range") != expectedRange) {
                throw IOException("Server returned an invalid Content-Range")
            }
            val expectedBytes = end - start + 1
            if (connection.contentLengthLong >= 0 && connection.contentLengthLong != expectedBytes) {
                throw IOException("Server returned an invalid range length")
            }
            var chunkBytes = 0L
            val mode = if (start > 0) "wa" else "w"
            BufferedInputStream(connection.inputStream, BUFFER_SIZE).use { input ->
                applicationContext.contentResolver.openOutputStream(destination.uri, mode)?.let { raw ->
                    BufferedOutputStream(raw, BUFFER_SIZE).use { output ->
                        val buffer = ByteArray(BUFFER_SIZE)
                        while (chunkBytes < expectedBytes) {
                            if (isStopped) throw IOException("Download cancelled")
                            val wanted = minOf(buffer.size.toLong(), expectedBytes - chunkBytes).toInt()
                            val count = input.read(buffer, 0, wanted)
                            if (count < 0) throw IOException("Download interrupted; the completed bytes will resume automatically")
                            output.write(buffer, 0, count)
                            chunkBytes += count
                            progress(start + chunkBytes)
                        }
                    }
                } ?: throw IOException("Could not write ${destination.name}")
            }
            return chunkBytes
        } finally {
            connection.disconnect()
        }
    }

    private fun foregroundInfo(): ForegroundInfo {
        val manager = applicationContext.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(DOWNLOAD_CHANNEL, "Game downloads", NotificationManager.IMPORTANCE_LOW),
        )
        val launchIntent = applicationContext.packageManager.getLaunchIntentForPackage(applicationContext.packageName)
        val pendingIntent = launchIntent?.let {
            PendingIntent.getActivity(applicationContext, 0, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
        val notification = NotificationCompat.Builder(applicationContext, DOWNLOAD_CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("Downloading game")
            .setContentText("CloudShelf will resume interrupted chunks automatically")
            .setProgress(0, 0, true)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(pendingIntent)
            .build()
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ForegroundInfo(DOWNLOAD_NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            ForegroundInfo(DOWNLOAD_NOTIFICATION_ID, notification)
        }
    }

    private fun verify(file: MediaFileEntity, document: DocumentFile) {
        if (document.length() != file.size) throw IOException("Size verification failed for ${file.name}")
        val digest = MessageDigest.getInstance("SHA-256")
        applicationContext.contentResolver.openInputStream(document.uri)?.use { raw ->
            BufferedInputStream(raw, BUFFER_SIZE).use { input ->
                val buffer = ByteArray(BUFFER_SIZE)
                while (true) {
                    if (isStopped) throw IOException("Download cancelled")
                    val count = input.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
        } ?: throw IOException("Could not verify ${file.name}")
        val actual = digest.digest().joinToString("") { String.format(Locale.ROOT, "%02x", it.toInt() and 0xff) }
        if (!actual.equals(file.sha256, true)) {
            document.delete()
            throw IOException("SHA-256 verification failed for ${file.name}")
        }
    }

    private fun token(): String? = applicationContext.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
        .getString("access_token", null)?.takeIf { it.isNotBlank() }

    companion object {
        private const val TAG = "GameDownloadWorker"
        const val KEY_ITEM_ID = "item_id"
        const val KEY_PROGRESS = "progress"
        internal const val DOWNLOAD_CHUNK_SIZE = 32L * 1024 * 1024
        private const val BUFFER_SIZE = 1024 * 1024
        private const val MAX_DOWNLOAD_ATTEMPTS = 10
        private const val DOWNLOAD_CHANNEL = "game-downloads"
        private const val DOWNLOAD_NOTIFICATION_ID = 0x47414d45

        fun enqueue(context: Context, itemId: String) {
            val request = OneTimeWorkRequestBuilder<GameDownloadWorker>()
                .setInputData(Data.Builder().putString(KEY_ITEM_ID, itemId).build())
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .addTag("game-download")
                .addTag("game-download-$itemId")
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork("game-download-$itemId", ExistingWorkPolicy.KEEP, request)
        }
    }
}

internal fun boundedRangeEnd(start: Long, total: Long, chunkSize: Long): Long {
    require(start in 0 until total)
    require(chunkSize > 0)
    return minOf(total - 1, start + chunkSize - 1)
}

internal fun expectedContentRange(start: Long, end: Long, total: Long): String = "bytes $start-$end/$total"

internal fun openGameDownloadConnection(url: String, start: Long, end: Long, token: String?): HttpURLConnection =
    (URL(url).openConnection() as HttpURLConnection).apply {
        connectTimeout = 15_000
        readTimeout = 60_000
        instanceFollowRedirects = false
        setRequestProperty("Accept-Encoding", "identity")
        setRequestProperty("Range", "bytes=$start-$end")
        token?.let { setRequestProperty("Authorization", "Bearer $it") }
    }

private class StaleCatalogException : IOException("Catalog changed during download")

/** A readable reason for a failed download, even for exceptions without a message. */
internal fun downloadErrorMessage(error: Throwable): String =
    error.message?.takeIf { it.isNotBlank() } ?: "Download failed (${error.javaClass.simpleName})"
