package com.sblock.cloudshelf.feature.sync

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import java.util.concurrent.TimeUnit
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.sblock.cloudshelf.BuildConfig
import java.io.File
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** Adapters keep existing reader/video stores. This class supplies their shared
 * durable operation log, not a replacement catalog or ink database. */
internal class ProgressSync(private val context: Context, private val serverOrigin: () -> String, private val accessToken: () -> String?) {
    private val preferences = context.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
    private val sessions = java.util.concurrent.ConcurrentHashMap<String, ProgressSession>()
    val changes = MutableStateFlow(0L)
    val message = MutableStateFlow<String?>(if (available() && preferences.getBoolean("progress_sync_enabled", false) && !preferences.contains(progressSyncPreferenceKey(serverOrigin()))) REENABLE_MESSAGE else null)
    fun origin(): String = serverOrigin()
    /** Save sync goes over HTTPS only ([SyncHttpTransport]). A plain-HTTP server offers this
     * device no sync, so sync is off there: saves stay in the local queue and nothing reports a failure. */
    fun available(): Boolean = runCatching { java.net.URL(origin()).protocol == "https" }.getOrDefault(false)
    fun enabled() = available() && preferences.getBoolean(progressSyncPreferenceKey(origin()), !accessToken().isNullOrBlank())
    fun setEnabled(value: Boolean) {
        check(!value || available()) { UNAVAILABLE_MESSAGE }
        check(preferences.edit().putBoolean(progressSyncPreferenceKey(origin()), value).commit())
        if (value) { schedule(); message.compareAndSet(REENABLE_MESSAGE, null) }
        changed()
    }
    fun session(): ProgressSession {
        val origin = origin(); val scope = serverScope(origin)
        val device = synchronized(deviceLock) {
            preferences.getString("sync_device_id", null) ?: UUID.randomUUID().toString().also {
                check(preferences.edit().putString("sync_device_id", it).commit())
            }
        }
        return sessions.computeIfAbsent(scope) { ProgressSession(SyncOutbox(File(context.noBackupFilesDir, "sync-outbox"), scope), device, scope, this) }
    }
    fun changed() { synchronized(changes) { changes.value += 1 } }
    fun failed(error: Exception) { message.value = error.message ?: "Progress is local. Sync needs attention."; changed() }
    fun schedule(scope: String = serverScope(origin())) {
        if (!enabled()) return
        val work = OneTimeWorkRequestBuilder<ProgressSyncWorker>()
            .setInputData(workDataOf("serverScope" to scope))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build()
        val manager = WorkManager.getInstance(context)
        // REPLACE, not KEEP: after failed runs WorkManager delays the kept work by up to five hours,
        // so nothing uploaded while reading on a device that had been off the tailnet. A new save
        // is a reason to try now. There is still one work per server, so nothing chains while
        // offline. A periodic pass covers a checkpoint queued just as a foreground worker finishes.
        manager.enqueueUniqueWork("progress-sync-$scope", ExistingWorkPolicy.REPLACE, work)
        manager.enqueueUniquePeriodicWork("progress-sync-periodic-$scope", ExistingPeriodicWorkPolicy.KEEP,
            PeriodicWorkRequestBuilder<ProgressSyncWorker>(15, TimeUnit.MINUTES).setInputData(workDataOf("serverScope" to scope))
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()).build())
    }
    suspend fun downloadGameVersion(itemId: String, operation: String): GameSaveVersion = withContext(Dispatchers.IO) {
        val session = session()
        val record = session.outbox.gameVersions(itemId).single { it.getJSONObject("record").getString("operation") == operation }.getJSONObject("record")
        val version = GameSaveVersion(record)
        var transport: SyncHttpTransport? = null
        for (file in version.files) {
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            if (session.outbox.savedBlob(file.hash, file.size) == null) {
                val client = transport ?: SyncHttpTransport(origin(), accessToken().orEmpty()).also { transport = it }
                val bytes = client.getBlob(file.hash)
                check(bytes.size.toLong() == file.size) { "Downloaded save size does not match its manifest." }
                session.outbox.retainDownloadedBlob(file.hash, bytes)
            }
        }
        changed()
        version
    }
    /** How long a reader waits for [refresh] before it resumes: briefly as a rule, longer while
     * this device has never downloaded the server's history and so knows nobody's place. */
    fun resumeWaitMillis(): Long = if (runCatching { session().outbox.caughtUp() }.getOrDefault(true)) 4_000L else 20_000L
    suspend fun refresh() {
        if (enabled()) synchronize(serverScope(origin()))
    }
    suspend fun synchronize(scope: String) = withContext(Dispatchers.IO) {
        check(scope == serverScope(origin())) { "This queue belongs to another server. Switch back to sync it." }
        if (!enabled()) return@withContext
        (context.applicationContext as com.sblock.cloudshelf.CloudShelfApplication).gameSaveSync.replayCaptured()
        val token = accessToken().orEmpty()
        check(token.isNotBlank()) { "Configure a personal-server access token before enabling sync." }
        // HTTPS only until the Android Tailnet socket binding is verified.
        val transport = SyncHttpTransport(origin(), token)
        session().outbox.synchronize(transport)
        message.value = null; changed()
    }
    companion object {
        private val deviceLock = Any()
        const val REENABLE_MESSAGE = "Turn sync on again for this server. Nothing waiting to upload was lost."
        const val UNAVAILABLE_MESSAGE = "Cloud sync needs an HTTPS server address."
    }
}

internal fun progressSyncPreferenceKey(origin: String): String = "save_progress_sync_enabled_${serverScope(origin)}"

internal fun notebookIdentity(id: String, details: com.sblock.cloudshelf.core.model.MediaDetails.Notebook): String =
    sha256("notebook-v1:$id:${details.pageWidthMm}:${details.pageHeightMm}".toByteArray(Charsets.UTF_8))

internal class ProgressSession(val outbox: SyncOutbox, val device: String, val scope: String, private val owner: ProgressSync) {
    fun save(itemId: String, content: String, kind: String, locator: JSONObject) {
        require(content.matches(Regex("[a-f0-9]{64}")))
        // When the place was read. Between competing places the one read last wins (SyncOutbox.newerHead).
        val record = JSONObject().put("itemId", itemId).put("content", content).put("kind", kind).put("slot", "progress").put("device", device)
            .put("locator", JSONObject(locator.toString()).put("readAt", System.currentTimeMillis()))
        try { outbox.queue(record); owner.changed(); owner.schedule(scope) }
        catch (error: Exception) { owner.failed(error); throw error }
    }
    /**
     * [save] for callers on the main thread, such as a page turn. The journal write runs on one
     * background thread, in order. While a position waits there, a newer one for the same item
     * replaces it, so a fast run of turns writes once. Every caller that saves a stream from the
     * main thread must use this, never [save], so an older position can't land after a newer one.
     */
    fun saveInBackground(itemId: String, content: String, kind: String, locator: JSONObject) {
        val key = "$scope/$itemId/$content/$kind"
        val waiting = synchronized(pendingSaves) { pendingSaves.put(key, PendingSave(itemId, content, kind, JSONObject(locator.toString()))) != null }
        if (waiting) return
        saveExecutor.execute {
            val next = synchronized(pendingSaves) { pendingSaves.remove(key) } ?: return@execute
            runCatching { save(next.itemId, next.content, next.kind, next.locator) }
        }
    }
    private class PendingSave(val itemId: String, val content: String, val kind: String, val locator: JSONObject)
    private companion object {
        val pendingSaves = HashMap<String, PendingSave>()
        val saveExecutor: java.util.concurrent.ExecutorService = java.util.concurrent.Executors.newSingleThreadExecutor { task ->
            Thread(task, "progress-save").apply { isDaemon = true }
        }
    }
    fun queueGame(record: JSONObject, blobs: Map<String, ByteArray>) {
        require(record.getString("kind") == "game")
        try { outbox.queue(JSONObject(record.toString()).put("device", device), blobs); owner.changed(); owner.schedule(scope) }
        catch (error: Exception) { owner.failed(error); throw error }
    }
    fun local(itemId: String, content: String, kind: String): JSONObject? = try {
        outbox.localRecords(itemId, kind, content).firstOrNull { it.getString("slot") == "progress" }
    } catch (error: Exception) { owner.failed(error); null }
    /** Another device's newer place, or null while this device is current. Changes nothing. */
    fun newer(itemId: String, content: String, kind: String): JSONObject? = try {
        outbox.newerProgress(itemId, kind, content)
    } catch (error: Exception) { owner.failed(error); null }
    fun resolved(itemId: String, content: String, kind: String): JSONObject? = try {
        outbox.resolvedProgress(itemId, kind, content).also { if (it != null) { owner.changed(); owner.schedule(scope) } }
    } catch (error: Exception) { owner.failed(error); null }
    fun status(record: JSONObject): ContinueStatus = outbox.status(record).let { if (it == ContinueStatus.QUEUED && !owner.enabled()) ContinueStatus.LOCAL else it }
    fun chooseGame(itemId: String, operation: String, heads: List<Long>) {
        outbox.chooseGameVersion(itemId, operation, heads, device); owner.changed(); owner.schedule(scope)
    }
    fun choose(value: JSONObject) { require(value.getJSONObject("record").getString("kind") != "game"); outbox.chooseRemote(value); owner.changed(); owner.schedule(scope) }
}

class ProgressSyncWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val app = applicationContext as com.sblock.cloudshelf.CloudShelfApplication
        val sync = app.progressSync
        val scope = inputData.getString("serverScope") ?: return Result.failure()
        if (scope != serverScope(sync.origin()) || !sync.enabled()) return Result.success() // Data stays in its server-scoped outbox.
        return try { sync.synchronize(scope); Result.success() }
        catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
        catch (error: Exception) {
            sync.failed(error)
            if (error is SyncHttpException && error.status in setOf(401, 403, 409, 413, 507) || error is IllegalArgumentException || error is IllegalStateException) Result.failure() else Result.retry()
        }
    }
}
