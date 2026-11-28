package com.sblock.cloudshelf.feature.books

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.await
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.MainActivity
import com.sblock.cloudshelf.R
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.data.api.CloudShelfApiException
import com.sblock.cloudshelf.data.local.MediaFileEntity
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Downloads, verifies, and atomically publishes a complete offline book package. */
class BookDownloadWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    private val app = context.applicationContext as CloudShelfApplication
    private val dao = app.database.catalogDao()

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val itemId = inputData.getString(KEY_ITEM_ID).orEmpty()
        val aggregate = dao.item(itemId) ?: return@withContext Result.failure()
        if (aggregate.item.type !in setOf("book", "unknown")) return@withContext Result.failure()
        val file = aggregate.files.primaryEpub() ?: return@withContext fail(itemId, aggregate.files, "This book has no supported EPUB file")
        val narrationFile = aggregate.files.firstOrNull { it.role == "narration" }
        try {
            setForeground(foregroundInfo(aggregate.item.title))
            if (!dao.setDownloadStateIfCurrent(itemId, aggregate.files, "DOWNLOADING", 0f)) return@withContext Result.failure()
            val extrasStore = BookOfflinePackageStore(app)
            val prepared = narrationFile?.let { catalogAudio ->
                extrasStore.prepare(itemId, file.sha256).also { packageValue ->
                    require(packageValue.narration.audio.sha256.equals(catalogAudio.sha256, true) && packageValue.narration.audio.size == catalogAudio.size) {
                        "Listening metadata does not match the catalog revision"
                    }
                }
            }
            val totalBytes = file.size + (prepared?.downloadBytes ?: 0L)
            var lastUpdate = 0L
            suspend fun report(bytes: Long, force: Boolean = false) {
                val now = System.currentTimeMillis()
                if (!force && now - lastUpdate < 300) return
                val progress = downloadFraction(bytes, totalBytes)
                if (!dao.setDownloadStateIfCurrent(itemId, aggregate.files, "DOWNLOADING", progress)) {
                    throw CancellationException("book changed while downloading")
                }
                setProgress(Data.Builder().putLong(KEY_BYTES, bytes).putLong(KEY_TOTAL, totalBytes).build())
                lastUpdate = now
            }
            val local = BookStorage(app).open(file.toMediaFile()) { received ->
                if (isStopped) throw CancellationException("download cancelled")
                report(received)
            }
            report(file.size, force = true)
            val offline = prepared?.let { value ->
                extrasStore.download(value) { received, _ ->
                    if (isStopped) throw CancellationException("download cancelled")
                    report(file.size + received)
                }
            } ?: run {
                extrasStore.remove(itemId)
                null
            }
            if (isStopped) throw CancellationException("download cancelled")
            if (!dao.setDownloadStateIfCurrent(itemId, aggregate.files, "VERIFYING", 1f)) return@withContext Result.failure()
            val localUris = buildMap {
                put(file.id, Uri.fromFile(local).toString())
                if (narrationFile != null && offline != null) put(narrationFile.id, Uri.fromFile(offline.audioFile).toString())
            }
            if (!dao.publishDownloadedBookPackage(itemId, aggregate.files, file.id, localUris)) return@withContext Result.failure()
            Result.success()
        } catch (cancelled: CancellationException) {
            val current = dao.item(itemId)
            if (current?.item?.downloadState in ACTIVE_STATES) {
                dao.setDownloadStateIfCurrent(itemId, aggregate.files, "REMOTE", 0f)
            }
            throw cancelled
        } catch (error: Exception) {
            val failed = fail(itemId, aggregate.files, error.message ?: "Book download failed")
            if (runAttemptCount < MAX_ATTEMPTS && (error is java.io.IOException || error is CloudShelfApiException && error.status in setOf(null, 408, 429, 500, 502, 503, 504))) Result.retry()
            else failed
        }
    }

    private suspend fun fail(itemId: String, files: List<MediaFileEntity>, message: String): Result {
        val current = dao.item(itemId)
        if (current?.item?.downloadState in ACTIVE_STATES) {
            dao.setDownloadStateIfCurrent(itemId, files, "ERROR", 0f, message.take(300))
        }
        return Result.failure(Data.Builder().putString(KEY_ERROR, message.take(300)).build())
    }

    companion object {
        private const val KEY_ITEM_ID = "itemId"
        const val KEY_BYTES = "bytes"
        const val KEY_TOTAL = "total"
        const val KEY_ERROR = "error"
        private val ACTIVE_STATES = setOf("QUEUED", "DOWNLOADING", "VERIFYING")
        private const val CHANNEL = "cloudshelf-offline-books"
        private const val NOTIFICATION_ID = 7421
        private const val MAX_ATTEMPTS = 4

        fun enqueue(context: Context, itemId: String, refreshDetachedMedia: Boolean = false) {
            val app = context.applicationContext as CloudShelfApplication
            app.applicationScope.launch {
                val dao = app.database.catalogDao()
                val aggregate = dao.item(itemId) ?: return@launch
                if (aggregate.item.downloadState in ACTIVE_STATES ||
                    !refreshDetachedMedia && aggregate.files.requiredOfflineBookFiles().all { !it.localUri.isNullOrBlank() }) return@launch
                if (aggregate.files.primaryEpub() == null) return@launch
                if (!dao.setDownloadStateIfCurrent(itemId, aggregate.files, "QUEUED", 0f)) return@launch
                val request = OneTimeWorkRequestBuilder<BookDownloadWorker>()
                    .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                    .setInputData(Data.Builder().putString(KEY_ITEM_ID, itemId).build())
                    .build()
                WorkManager.getInstance(context).enqueueUniqueWork(workName(itemId), ExistingWorkPolicy.KEEP, request)
            }
        }

        internal fun workName(itemId: String) = "book-download-$itemId"
    }

    private fun foregroundInfo(title: String): ForegroundInfo {
        val manager = applicationContext.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Offline books", NotificationManager.IMPORTANCE_LOW))
        val pending = PendingIntent.getActivity(
            applicationContext,
            0,
            Intent(applicationContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = NotificationCompat.Builder(applicationContext, CHANNEL)
            .setSmallIcon(R.drawable.app_icon_monochrome)
            .setContentTitle("Downloading complete book")
            .setContentText(title)
            .setContentIntent(pending)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setProgress(0, 0, true)
            .build()
        return if (Build.VERSION.SDK_INT >= 34) ForegroundInfo(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        else ForegroundInfo(NOTIFICATION_ID, notification)
    }
}

internal class BookActions(private val context: Context) {
    private val app = context.applicationContext as CloudShelfApplication
    private val dao = app.database.catalogDao()

    fun download(itemId: String) = BookDownloadWorker.enqueue(context, itemId)

    suspend fun remove(itemId: String) = withContext(Dispatchers.IO) {
        WorkManager.getInstance(context).cancelUniqueWork(BookDownloadWorker.workName(itemId)).await()
        val aggregate = dao.item(itemId) ?: return@withContext
        val file = aggregate.files.primaryEpub() ?: return@withContext
        if (!dao.removeDownloadedBook(itemId, aggregate.files, file.id)) return@withContext
        BookOfflinePackageStore(app).remove(itemId)
        val removedUri = file.localUri
        if (removedUri.isNullOrBlank() || dao.allFiles().none { it.localUri == removedUri }) {
            BookStorage(app).remove(file.toMediaFile())
        }
    }
}

private fun List<MediaFileEntity>.primaryEpub(): MediaFileEntity? =
    (firstOrNull { it.role == "primary" } ?: firstOrNull())?.takeIf { it.name.endsWith(".epub", ignoreCase = true) }

private fun List<MediaFileEntity>.requiredOfflineBookFiles(): List<MediaFileEntity> =
    listOfNotNull(primaryEpub(), firstOrNull { it.role == "narration" })

private fun MediaFileEntity.toMediaFile() = MediaFile(
    id = id,
    role = role,
    order = ordinal,
    relativePath = relativePath,
    name = name,
    mediaType = mediaType,
    size = size,
    sha256 = sha256,
    contentUrl = contentUrl,
    localUri = localUri,
)

private fun downloadFraction(bytes: Long, total: Long): Float =
    if (total <= 0) 0f else (bytes.toDouble() / total).toFloat().coerceIn(0f, 1f)
