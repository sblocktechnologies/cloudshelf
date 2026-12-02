package com.sblock.cloudshelf.feature.games

import android.content.ClipData
import android.content.ComponentName
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import androidx.core.content.ContextCompat
import androidx.work.WorkManager
import androidx.work.await
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.data.download.GameDownloadWorker
import com.sblock.cloudshelf.data.download.GameStorage
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlin.coroutines.resume

private const val LAUNCH_PREPARATION_TIMEOUT_MS = 8_000L
private const val SETTINGS_NAME = "cloudshelf_settings"

class GameActions(private val context: Context) {
    private val dao = CloudShelfDatabase.get(context).catalogDao()
    private val storage = GameStorage(context)

    fun download(itemId: String) = GameDownloadWorker.enqueue(context, itemId)

    suspend fun remove(itemId: String) = (context.applicationContext as com.sblock.cloudshelf.CloudShelfApplication).gameSaveSync.remove(itemId) {
        withContext(Dispatchers.IO) {
            WorkManager.getInstance(context).cancelUniqueWork("game-download-$itemId").await()
            dao.files(itemId).forEach {
                storage.delete(it)
                dao.setLocalUri(it.id, null)
            }
            dao.setDownloadState(itemId, "REMOTE", 0f)
        }
    }

    suspend fun launch(item: MediaItem): Result<Unit> {
        val intent = prepareGameLaunch(LAUNCH_PREPARATION_TIMEOUT_MS) { prepareLaunch(item) }
            .getOrElse { return Result.failure(it) }
        return prepareGameLaunch(90_000) {
            val gameSaveSync = (context.applicationContext as com.sblock.cloudshelf.CloudShelfApplication).gameSaveSync
            gameSaveSync.bindDefault(item, intent)
            gameSaveSync.launch(item, intent) {
                withContext(Dispatchers.Main.immediate) {
                    ContextCompat.startActivity(context, intent, null)
                    com.sblock.cloudshelf.feature.activity.ActivityTimerService.start(
                        context,
                        item.id,
                        item.title,
                        com.sblock.cloudshelf.data.ActivityKind.PLAY,
                        monitoredPackage = intent.component?.packageName
                            ?.takeIf { (item.details as? MediaDetails.Game)?.launchType == "retroarch" },
                    )
                }
            }
        }
    }

    internal suspend fun prepareForSave(item: MediaItem): Result<Intent> = prepareGameLaunch(LAUNCH_PREPARATION_TIMEOUT_MS) { prepareLaunch(item) }

    private suspend fun prepareLaunch(item: MediaItem): Intent {
        val details = item.details as? MediaDetails.Game ?: error("Game launch metadata is unavailable")
        val preferences = context.getSharedPreferences(SETTINGS_NAME, Context.MODE_PRIVATE)
        val launcher = when (details.launchType) {
            "retroarch" -> selectedRetroArchContract(
                preferences.getString(RETROARCH_PACKAGE_PREFERENCE, null),
                ::isActivityResolvable,
            )
            else -> gameLauncherContract(details.launchType)
        }
        val primary = item.files.firstOrNull { it.id == details.contentFileId }
            ?: item.primaryFile
            ?: error("Primary game file is unavailable")
        val localFiles = requireReadableGameFiles(item.files) { uri ->
            canReadContentUri(context.contentResolver, Uri.parse(uri))
        }
        val primaryUri = localFiles.firstOrNull { it.id == primary.id }?.uri?.let(Uri::parse)
            ?: error("Download this game before launching it")
        val intent = when (launcher.type) {
            "retroarch" -> {
                val core = preferences.getString("core_${details.platformId}", details.suggestedCore)?.takeIf { it.isNotBlank() }
                    ?: error("Choose a RetroArch core for ${details.platformName}")
                retroArchLaunchIntent(
                    contentResolver = context.contentResolver,
                    primaryName = primary.name,
                    primaryUri = primaryUri,
                    siblingUris = localFiles.filter { it.id != primary.id }.map { Uri.parse(it.uri) },
                    core = core,
                    launcher = launcher,
                    romPath = retroArchCuePath(primary.name, primaryUri)?.also {
                        check(retroArchCanReadSharedStorage(context, launcher.packageName)) {
                            "RetroArch needs storage access to open this CUE. Allow file access for ${launcher.packageName} in Android settings (All files access on Android 11 or later), then try again."
                        }
                    },
                )
            }
            "play" -> playLaunchIntent(context.contentResolver, primary.name, primaryUri, launcher)
            "dolphin" -> dolphinLaunchIntent(context.contentResolver, primary.name, primaryUri, launcher)
            else -> error("Unsupported launcher: ${launcher.type}")
        }
        check(canResolve(context, intent)) { "${launcher.displayName} cannot open games on this device" }
        return intent
    }

    private fun isActivityResolvable(launcher: GameLauncherContract): Boolean =
        canResolve(context, Intent(launcher.action).setComponent(ComponentName(launcher.packageName, launcher.activityName)))
}

/** Intent.resolveActivity returns an explicit component without checking that its app is installed. */
internal fun canResolve(context: Context, intent: Intent): Boolean = context.packageManager.resolveActivity(intent, 0) != null

internal data class LocalLaunchFile(val id: String, val name: String, val uri: String)

internal suspend fun <T> prepareGameLaunch(timeoutMs: Long, prepare: suspend () -> T): Result<T> = try {
    val value = withTimeout(timeoutMs) { withContext(Dispatchers.IO) { prepare() } }
    Result.success(value)
} catch (_: TimeoutCancellationException) {
    Result.failure(IllegalStateException("Checking the downloaded game timed out. Confirm the storage folder is available and try again."))
} catch (error: CancellationException) {
    throw error
} catch (error: Throwable) {
    Result.failure(error)
}

internal suspend fun requireReadableGameFiles(
    files: List<MediaFile>,
    isReadable: suspend (String) -> Boolean,
): List<LocalLaunchFile> {
    check(files.isNotEmpty()) { "No downloaded game files are available" }
    return files.map { file ->
        val uri = file.localUri?.takeIf(String::isNotBlank)
            ?: error("The game download is incomplete (${file.name} is missing). Remove and download it again.")
        check(isReadable(uri)) {
            "The downloaded file ${file.name} is unavailable. Check the storage folder, or remove and download the game again."
        }
        LocalLaunchFile(file.id, file.name, uri)
    }
}

internal suspend fun canReadContentUri(contentResolver: ContentResolver, uri: Uri): Boolean {
    if (uri.scheme != ContentResolver.SCHEME_CONTENT) return false
    return try {
        runCancellationAwareAndroidOperation { cancellationSignal ->
            contentResolver.openFileDescriptor(uri, "r", cancellationSignal)?.use { true } == true
        }
    } catch (error: CancellationException) {
        throw error
    } catch (_: Exception) {
        false
    }
}

internal suspend fun <T> runCancellationAwareAndroidOperation(
    operation: (CancellationSignal) -> T,
): T = withContext(Dispatchers.IO) {
    suspendCancellableCoroutine { continuation ->
        val cancellationSignal = CancellationSignal()
        continuation.invokeOnCancellation { cancellationSignal.cancel() }
        try {
            val value = operation(cancellationSignal)
            if (continuation.isActive) continuation.resume(value)
        } catch (error: Exception) {
            if (continuation.isActive) continuation.resumeWith(Result.failure(error))
        }
    }
}

internal fun retroArchLaunchIntent(
    contentResolver: ContentResolver,
    primaryName: String,
    primaryUri: Uri,
    siblingUris: List<Uri>,
    core: String,
    launcher: GameLauncherContract,
    romPath: String? = null,
): Intent = Intent(launcher.action).apply {
    component = ComponentName(launcher.packageName, launcher.activityName)
    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
    clipData = ClipData.newUri(contentResolver, primaryName, primaryUri).also { clip ->
        // Keep descriptor files as ROM and task-scope access to every required sibling.
        siblingUris.forEach { clip.addItem(ClipData.Item(it)) }
    }
    putExtra("ROM", romPath ?: primaryUri.toString())
    putExtra("LIBRETRO", "/data/user/0/${launcher.packageName}/cores/$core")
    putExtra("CONFIGFILE", "/storage/emulated/0/Android/data/${launcher.packageName}/files/retroarch.cfg")
}

// Dolphin's exported MainActivity reads ClipData before intent.data.
// Do not target its non-exported EmulationActivity or omit the URI grant.
internal fun dolphinLaunchIntent(
    contentResolver: ContentResolver,
    fileName: String,
    uri: Uri,
    launcher: GameLauncherContract = gameLauncherContract("dolphin"),
): Intent {
    require(uri.scheme == ContentResolver.SCHEME_CONTENT) { "Dolphin requires a verified local content URI" }
    return Intent(launcher.action, uri).apply {
        component = ComponentName(launcher.packageName, launcher.activityName)
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        clipData = ClipData.newUri(contentResolver, fileName, uri)
    }
}

internal fun playLaunchIntent(
    contentResolver: ContentResolver,
    fileName: String,
    uri: Uri,
    launcher: GameLauncherContract = gameLauncherContract("play"),
): Intent {
    require(!launcher.requiresContentUri || uri.scheme == ContentResolver.SCHEME_CONTENT) { "Play! requires a verified local content URI" }
    return Intent(launcher.action, uri).apply {
        component = ComponentName(launcher.packageName, launcher.activityName)
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        clipData = ClipData.newUri(contentResolver, fileName, uri)
    }
}
