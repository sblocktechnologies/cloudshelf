package com.sblock.cloudshelf.data

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.local.ActivityDao
import com.sblock.cloudshelf.data.local.ActivitySessionEntity
import com.sblock.cloudshelf.data.local.CatalogDao
import java.time.Instant
import java.time.ZoneId
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

class ActivityRepository(
    private val context: Context,
    private val api: CloudShelfApi,
    private val dao: ActivityDao,
    private val catalog: CatalogDao,
) {
    val sessions: Flow<List<ActivitySessionEntity>> = dao.observeAll().map { values -> values.filter { it.deletedAt == null } }
    private val syncMutex = Mutex()
    private val preferences = context.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
    private val deviceId: String by lazy {
        preferences.getString("activity_device_id", null) ?: UUID.randomUUID().toString().also {
            check(preferences.edit().putString("activity_device_id", it).commit())
        }
    }

    suspend fun refresh() = withContext(Dispatchers.IO) {
        syncMutex.withLock {
            dao.pending().forEach { pending -> dao.put(api.putActivitySession(pending)) }
            dao.reconcile(api.activitySessions())
        }
    }

    suspend fun add(
        item: MediaItem,
        startedAt: Long,
        endedAt: Long,
        activeSeconds: Long,
        source: ActivitySource,
        note: String = "",
    ): ActivitySessionEntity = add(
        itemId = item.id,
        title = item.title,
        coverUrl = item.coverUrl,
        kind = item.kind.toActivityKind(),
        startedAt = startedAt,
        endedAt = endedAt,
        activeSeconds = activeSeconds,
        source = source,
        note = note,
    )

    suspend fun record(
        itemId: String,
        kind: ActivityKind,
        startedAt: Long,
        endedAt: Long,
        activeSeconds: Long,
        source: ActivitySource = ActivitySource.AUTOMATIC,
        note: String = "",
    ): ActivitySessionEntity? = withContext(Dispatchers.IO) {
        if (activeSeconds < 60 || endedAt <= startedAt) return@withContext null
        val aggregate = catalog.item(itemId) ?: return@withContext null
        val cover = aggregate.artwork.filter { it.role == "cover" }.minByOrNull { it.ordinal }?.url
        add(itemId, aggregate.item.title, cover, kind, startedAt, endedAt, activeSeconds, source, note)
    }

    private suspend fun add(
        itemId: String,
        title: String,
        coverUrl: String?,
        kind: ActivityKind,
        startedAt: Long,
        endedAt: Long,
        activeSeconds: Long,
        source: ActivitySource,
        note: String,
    ): ActivitySessionEntity = withContext(Dispatchers.IO) {
        require(itemId.isNotBlank() && title.isNotBlank())
        require(endedAt > startedAt && endedAt - startedAt <= 7 * 24 * 60 * 60 * 1000L)
        require(activeSeconds in 60..86_400 && activeSeconds <= (endedAt - startedAt) / 1000 + 60)
        require(note.length <= 1000)
        val now = System.currentTimeMillis()
        val offset = ZoneId.systemDefault().rules.getOffset(Instant.ofEpochMilli(startedAt)).totalSeconds / 60
        val value = ActivitySessionEntity(
            id = UUID.randomUUID().toString(), itemId = itemId, itemTitle = title, itemCoverUrl = coverUrl,
            kind = kind.wire, startedAt = startedAt, endedAt = endedAt, timezoneOffsetMinutes = offset,
            activeSeconds = activeSeconds, source = source.wire, deviceId = deviceId, note = note.trim(),
            createdAt = now, updatedAt = now, deletedAt = null, revision = 0, dirty = true,
        )
        dao.put(value)
        schedule()
        value
    }

    suspend fun update(session: ActivitySessionEntity, startedAt: Long, endedAt: Long, activeSeconds: Long, note: String) = withContext(Dispatchers.IO) {
        require(endedAt > startedAt && activeSeconds in 60..86_400)
        require(activeSeconds <= (endedAt - startedAt) / 1000 + 60 && note.length <= 1000)
        dao.put(session.copy(
            startedAt = startedAt,
            endedAt = endedAt,
            timezoneOffsetMinutes = ZoneId.systemDefault().rules.getOffset(Instant.ofEpochMilli(startedAt)).totalSeconds / 60,
            activeSeconds = activeSeconds,
            note = note.trim(),
            updatedAt = System.currentTimeMillis(),
            dirty = true,
        ))
        schedule()
    }

    suspend fun delete(session: ActivitySessionEntity) = withContext(Dispatchers.IO) {
        val now = System.currentTimeMillis()
        dao.put(session.copy(deletedAt = now, updatedAt = now, dirty = true))
        schedule()
    }

    private fun schedule() {
        val constraints = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
        val manager = WorkManager.getInstance(context)
        manager.enqueueUniqueWork(
            "activity-sync",
            ExistingWorkPolicy.KEEP,
            OneTimeWorkRequestBuilder<ActivitySyncWorker>().setConstraints(constraints).build(),
        )
        manager.enqueueUniquePeriodicWork(
            "activity-sync-periodic",
            ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<ActivitySyncWorker>(15, TimeUnit.MINUTES).setConstraints(constraints).build(),
        )
    }
}

enum class ActivityKind(val wire: String, val label: String) {
    READ("read", "Reading"),
    PLAY("play", "Playing"),
    WATCH("watch", "Watching"),
    LISTEN("listen", "Listening"),
    CREATE("create", "Creating");

    companion object { fun fromWire(value: String) = entries.firstOrNull { it.wire == value } ?: READ }
}

enum class ActivitySource(val wire: String) {
    AUTOMATIC("automatic"), MANUAL("manual"), TIMER("timer");
    companion object { fun fromWire(value: String) = entries.firstOrNull { it.wire == value } ?: MANUAL }
}

fun MediaKind.toActivityKind(): ActivityKind = when (this) {
    MediaKind.GAME -> ActivityKind.PLAY
    MediaKind.ANIME, MediaKind.MOVIE -> ActivityKind.WATCH
    MediaKind.MUSIC -> ActivityKind.LISTEN
    MediaKind.NOTEBOOK -> ActivityKind.CREATE
    MediaKind.BOOK, MediaKind.COMIC, MediaKind.UNKNOWN -> ActivityKind.READ
}

class ActivitySyncWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result = try {
        (applicationContext as CloudShelfApplication).activityRepository.refresh()
        Result.success()
    } catch (cancelled: kotlinx.coroutines.CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        Result.retry()
    }
}
