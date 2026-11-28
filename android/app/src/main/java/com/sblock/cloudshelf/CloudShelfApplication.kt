package com.sblock.cloudshelf

import android.app.Application
import com.sblock.cloudshelf.data.ActivityRepository
import com.sblock.cloudshelf.data.CatalogRepository
import com.sblock.cloudshelf.data.MusicStateRepository
import com.sblock.cloudshelf.data.VideoStateRepository
import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.api.artworkAuthorizationHeader
import com.sblock.cloudshelf.data.api.artworkCacheDefaults
import com.sblock.cloudshelf.data.local.CloudShelfDatabase
import com.sblock.cloudshelf.feature.comics.reader.data.ComicStorage
import com.sblock.cloudshelf.feature.notebooks.NotebookRepository
import com.sblock.cloudshelf.data.download.MusicStorage
import android.net.Uri
import coil.ImageLoader
import coil.ImageLoaderFactory
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import okhttp3.OkHttpClient

class CloudShelfApplication : Application(), ImageLoaderFactory {
    internal val applicationScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val preferences by lazy { getSharedPreferences("cloudshelf_settings", MODE_PRIVATE) }
    private fun serverUrl() = preferences.getString("server_url", BuildConfig.SERVER_URL) ?: BuildConfig.SERVER_URL
    private fun accessToken() = preferences.getString("access_token", null)
    // Repositories and their queued writes share one immutable server profile.
    // A settings change takes effect after app restart, never halfway through a session.
    private val serverProfile by lazy { serverUrl() to accessToken() }

    override fun onCreate() {
        super.onCreate()
        com.sblock.cloudshelf.ui.theme.AppThemeStore.load(this)
    }

    internal fun playbackAuthorization(url: String): String? = artworkAuthorizationHeader(serverProfile.first, serverProfile.second, url)
    internal fun bookNarration(itemId: String) = api.bookNarration(itemId)
    internal fun bookIllustrations(itemId: String) = api.bookIllustrations(itemId)

    /** PDF outlines, text layers and text editions, cached per file revision. */
    internal val pdfDocuments by lazy { com.sblock.cloudshelf.feature.reader.PdfDocumentStore(this, { serverProfile.first }, { serverProfile.second }) }

    internal val progressSync by lazy { com.sblock.cloudshelf.feature.sync.ProgressSync(this, { serverProfile.first }, { serverProfile.second }) }

    internal val gameSaveSync by lazy { com.sblock.cloudshelf.feature.sync.GameSaveCoordinator(this, progressSync) }

    val database: CloudShelfDatabase by lazy { CloudShelfDatabase.get(this) }
    private val api: CloudShelfApi by lazy {
        CloudShelfApi(baseUrl = serverProfile.first, token = { serverProfile.second })
    }

    override fun newImageLoader(): ImageLoader = ImageLoader.Builder(this)
        .artworkCacheDefaults()
        .okHttpClient {
            OkHttpClient.Builder().addInterceptor { chain ->
                val request = chain.request()
                val authorization = artworkAuthorizationHeader(serverUrl(), accessToken(), request.url.toString())
                chain.proceed(if (authorization == null) request else request.newBuilder().header("Authorization", authorization).build())
            }.build()
        }
        .build()
    val notebookRepository: NotebookRepository by lazy { NotebookRepository(api, database.notebookPageDao()) }
    val activityRepository: ActivityRepository by lazy { ActivityRepository(this, api, database.activityDao(), database.catalogDao()) }
    val musicStateRepository: MusicStateRepository by lazy { MusicStateRepository(api, database.musicStateDao()) }
    val musicPlayer: com.sblock.cloudshelf.feature.music.MusicPlayerConnection by lazy { com.sblock.cloudshelf.feature.music.MusicPlayerConnection(this) }
    val lyricsStore: com.sblock.cloudshelf.feature.music.LyricsStore by lazy { com.sblock.cloudshelf.feature.music.LyricsStore(api) }
    val videoStateRepository: VideoStateRepository by lazy {
        val progress = progressSync.session()
        VideoStateRepository(api, database.videoStateDao()) { value ->
            progress.save(value.itemId, value.fileSha256.lowercase(), "video", org.json.JSONObject()
                .put("position", value.positionSeconds).put("duration", value.durationSeconds).put("completed", value.completed))
        }
    }

    val repository: CatalogRepository by lazy {
        CatalogRepository(
            api,
            database.catalogDao(),
            saveVideoInventory = { id, json -> com.sblock.cloudshelf.feature.video.VideoInventoryStore(this).save(id, json) },
            comicCache = { id, sha256 ->
                if (!id.matches(Regex("[A-Za-z0-9_-]{1,128}"))) null else {
                    val directory = File(filesDir, "books")
                    val archive = File(directory, "$id.cbz")
                    val checksum = File(directory, "$id.sha256")
                    if (archive.isFile && checksum.isFile && runCatching { checksum.readText().trim().equals(sha256, true) }.getOrDefault(false)) Uri.fromFile(archive).toString() else null
                }
            },
            cleanupComicCache = {
                ComicStorage(this).cleanupOrphans(it)
                MusicStorage(this).cleanupOrphans(it)
            },
        )
    }
}
