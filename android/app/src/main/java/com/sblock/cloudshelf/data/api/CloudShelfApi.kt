package com.sblock.cloudshelf.data.api

import com.sblock.cloudshelf.data.local.ActivitySessionEntity
import com.sblock.cloudshelf.data.local.AnimeEntity
import com.sblock.cloudshelf.data.local.ArtworkEntity
import com.sblock.cloudshelf.data.local.BookEntity
import com.sblock.cloudshelf.data.local.ComicEntity
import com.sblock.cloudshelf.data.local.GameEntity
import com.sblock.cloudshelf.data.local.LibraryEntity
import com.sblock.cloudshelf.data.local.MediaFileEntity
import com.sblock.cloudshelf.data.local.MediaItemEntity
import com.sblock.cloudshelf.data.local.MusicEntity
import com.sblock.cloudshelf.data.local.NotebookEntity
import com.sblock.cloudshelf.data.local.VideoWatchStateEntity
import com.sblock.cloudshelf.feature.notebooks.InkDocument
import com.sblock.cloudshelf.feature.notebooks.InkJson
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL

data class RemoteLibraryCatalog(
    val library: LibraryEntity,
    val items: List<MediaItemEntity>,
    val files: List<MediaFileEntity>,
    val artwork: List<ArtworkEntity>,
    val games: List<GameEntity>,
    val comics: List<ComicEntity>,
    val books: List<BookEntity>,
    val music: List<MusicEntity>,
    val anime: List<AnimeEntity>,
    val notebooks: List<NotebookEntity>,
    val videoInventories: Map<String, String> = emptyMap(),
)

data class RemoteMusicPlaylist(val id: String, val name: String, val trackIds: List<String>, val createdAt: String, val updatedAt: String)
data class RemoteMusicHistory(val id: Long, val trackId: String, val playedAt: String)
data class RemoteLyricLine(val timeMs: Long?, val text: String)
data class RemoteLyrics(val kind: String, val source: String, val lines: List<RemoteLyricLine>)
data class RemoteMusicState(val favorites: List<String>, val playlists: List<RemoteMusicPlaylist>, val history: List<RemoteMusicHistory>)
data class RemoteVideoState(val items: List<VideoWatchStateEntity>, val favorites: List<String>)
data class RemoteVideoPlayback(val fileSha256: String, val directUrl: String, val directMediaType: String, val hlsMasterUrl: String?, val textTracks: List<RemoteVideoTextTrack>, val inventoryJson: String = "{}")
data class RemoteVideoTextTrack(val fileId: String, val name: String, val url: String)
data class RemoteBookNarrationAudio(val url: String, val mediaType: String, val size: Long, val sha256: String, val durationMs: Long)
data class RemoteBookNarrationChapter(
    val index: Int,
    val href: String,
    val title: String,
    val wordStartsMs: LongArray,
    val wordEndsMs: LongArray,
    val sentenceEnds: IntArray,
)
data class RemoteBookNarration(
    val version: Int,
    val itemId: String,
    val sourceSha256: String,
    val title: String,
    val narrator: String,
    val audio: RemoteBookNarrationAudio,
    val chapters: List<RemoteBookNarrationChapter>,
)
data class RemoteBookIllustration(
    val id: String,
    val url: String,
    val mediaType: String,
    val size: Long,
    val sha256: String,
    val timeMs: Long,
    val chapterIndex: Int,
    val alt: String,
)
data class RemoteBookIllustrations(
    val version: Int,
    val itemId: String,
    val sourceSha256: String,
    val audioSha256: String,
    val audioDurationMs: Long,
    val title: String,
    val images: List<RemoteBookIllustration>,
)

data class RemoteNotebookPage(
    val notebookId: String,
    val pageIndex: Int,
    val revision: Int,
    val updatedAt: String,
    val etag: String,
    val ink: InkDocument,
)

sealed interface NotebookApiResult<out T> {
    data class Success<T>(val value: T) : NotebookApiResult<T>
    data class Conflict(val message: String) : NotebookApiResult<Nothing>
    data class HttpError(val status: Int, val message: String) : NotebookApiResult<Nothing>
    data class NetworkError(val message: String) : NotebookApiResult<Nothing>
}

class CloudShelfApi(private val baseUrl: String, private val token: () -> String? = { null }) {
    fun libraries(): List<LibraryEntity> {
        val root = get("/api/v1/libraries")
        val data = root.getJSONArray("data")
        return buildList {
            for (index in 0 until data.length()) {
                val value = data.getJSONObject(index)
                add(LibraryEntity(value.getString("id"), value.getString("name"), value.getString("type")))
            }
        }
    }

    fun catalog(library: LibraryEntity): RemoteLibraryCatalog {
        val root = get("/api/v1/libraries/${encodeSegment(library.id)}/items")
        val values = root.getJSONObject("data").getJSONArray("items")
        val items = mutableListOf<MediaItemEntity>()
        val files = mutableListOf<MediaFileEntity>()
        val artwork = mutableListOf<ArtworkEntity>()
        val games = mutableListOf<GameEntity>()
        val comics = mutableListOf<ComicEntity>()
        val books = mutableListOf<BookEntity>()
        val music = mutableListOf<MusicEntity>()
        val anime = mutableListOf<AnimeEntity>()
        val notebooks = mutableListOf<NotebookEntity>()
        val videoInventories = mutableMapOf<String, String>()
        for (index in 0 until values.length()) {
            val value = values.getJSONObject(index)
            val id = value.getString("id")
            items += MediaItemEntity(
                id = id,
                libraryId = value.getString("libraryId"),
                type = value.getString("type"),
                title = value.getString("title"),
                sortTitle = value.optString("sortTitle", value.getString("title")),
                summary = value.optNullable("summary"),
                description = value.optNullable("description"),
                series = value.optNullable("series"),
                number = if (value.has("number")) value.optDouble("number") else null,
                packageJson = value.optJSONObject("package")?.toString(),
                addedAt = catalogAddedAt(value),
            )
            val fileValues = value.getJSONArray("files")
            for (fileIndex in 0 until fileValues.length()) {
                val file = fileValues.getJSONObject(fileIndex)
                files += MediaFileEntity(
                    id = file.getString("id"), itemId = id, role = file.getString("role"),
                    ordinal = file.optInt("order", fileIndex), relativePath = file.getString("relativePath"),
                    name = file.optString("name"), mediaType = file.optString("mediaType", "application/octet-stream"),
                    size = file.getLong("size"), sha256 = file.getString("sha256"), contentUrl = file.getString("contentUrl"),
                )
            }
            val assetValues = value.optJSONObject("assets") ?: JSONObject()
            for (role in assetValues.keys()) {
                val urls = assetValues.optJSONArray(role) ?: continue
                for (assetIndex in 0 until urls.length()) artwork += ArtworkEntity(id, role, assetIndex, urls.getString(assetIndex))
            }
            val media = value.optJSONObject("media") ?: JSONObject()
            media.optJSONObject("game")?.let { game ->
                val launch = game.optJSONObject("launch") ?: JSONObject()
                games += GameEntity(
                    itemId = id,
                    platformId = game.optString("platformId"),
                    platformName = game.optString("platformName", game.optString("platformId")),
                    launchType = launch.optString("type", "retroarch"),
                    contentFileId = launch.optString("contentFileId", files.firstOrNull { it.itemId == id && it.role == "primary" }?.id.orEmpty()),
                    suggestedCore = launch.optNullable("suggestedCore"),
                    language = game.optNullable("language"),
                )
            }
            media.optJSONObject("comic")?.let { comic ->
                comics += ComicEntity(
                    itemId = id, series = comic.optNullable("series"), number = comic.optDoubleOrNull("number"),
                    volume = comic.optIntOrNull("volume"), publisher = comic.optNullable("publisher"), year = comic.optIntOrNull("year"),
                    pageCount = comic.optIntOrNull("pageCount"), readingDirection = comic.optNullable("readingDirection"), genres = comic.stringList("genres").joinToString("\u001f"),
                    language = comic.optNullable("language"),
                )
            }
            media.optJSONObject("book")?.let { book ->
                books += BookEntity(
                    itemId = id, author = book.optNullable("author"), series = book.optNullable("series"), number = book.optDoubleOrNull("number"),
                    publisher = book.optNullable("publisher"), published = book.optNullable("published"), language = book.optNullable("language"),
                    isbn = book.optNullable("isbn"), genres = book.stringList("genres").joinToString("\u001f"),
                    pageCount = book.optIntOrNull("pageCount"),
                )
            }
            media.optJSONObject("music")?.let { track ->
                music += MusicEntity(
                    itemId = id,
                    artist = track.optString("artist", "Unknown Artist"),
                    artistSort = track.optNullable("artistSort"),
                    artistId = track.getString("artistId"),
                    album = track.optString("album", "Unknown Album"),
                    albumSort = track.optNullable("albumSort"),
                    albumId = track.getString("albumId"),
                    albumArtist = track.optNullable("albumArtist"),
                    trackNumber = track.optIntOrNull("trackNumber"),
                    trackTotal = track.optIntOrNull("trackTotal"),
                    discNumber = track.optIntOrNull("discNumber"),
                    discTotal = track.optIntOrNull("discTotal"),
                    year = track.optIntOrNull("year"),
                    date = track.optNullable("date"),
                    genres = track.stringList("genres").joinToString("\u001f"),
                    durationSeconds = track.optDoubleOrNull("durationSeconds"),
                    codec = track.optNullable("codec"),
                    trackGainDb = track.optJSONObject("loudness")?.optDoubleOrNull("trackGainDb"),
                    trackPeakDbtp = track.optJSONObject("loudness")?.optDoubleOrNull("trackPeakDbtp"),
                    albumGainDb = track.optJSONObject("loudness")?.optDoubleOrNull("albumGainDb"),
                    albumPeakDbtp = track.optJSONObject("loudness")?.optDoubleOrNull("albumPeakDbtp"),
                    lyricsKind = track.optJSONObject("lyrics")?.optNullable("kind"),
                )
            }
            media.optJSONObject("anime")?.let { video ->
                val primary = files.firstOrNull { it.itemId == id && it.role == "primary" }
                if (primary != null) {
                    val inventory = JSONObject(video.toString()).put("fileId", primary.id).put("fileSha256", primary.sha256)
                    val sidecars = org.json.JSONArray()
                    files.filter { it.itemId == id && it.role == "subtitle" }.forEach { file ->
                        sidecars.put(JSONObject().put("fileId", file.id).put("fileSha256", file.sha256).put("name", file.name).put("url", file.contentUrl).put("mediaType", file.mediaType))
                    }
                    videoInventories[id] = inventory.put("sourceTextTracks", sidecars).toString()
                }
                val videoStreams = video.optJSONArray("videoStreams")
                val audioStreams = video.optJSONArray("audioStreams")
                val subtitleStreams = video.optJSONArray("subtitleStreams")
                anime += AnimeEntity(
                    itemId = id, kind = video.optString("kind", "movie"), series = video.optString("series", value.getString("title")),
                    seriesId = video.optString("seriesId"), season = video.optInt("season"), seasonId = video.optString("seasonId"),
                    episode = video.optInt("episode"), episodeEnd = video.optIntOrNull("episodeEnd"), episodeTitle = video.optNullable("episodeTitle"),
                    year = video.optIntOrNull("year"), durationSeconds = video.optDoubleOrNull("durationSeconds"), container = video.optNullable("container"),
                    videoCodec = videoStreams?.optJSONObject(0)?.optNullable("codec"),
                    audioLanguages = audioStreams.jsonObjectStrings("language").joinToString("\u001f"),
                    subtitleLanguages = subtitleStreams.jsonObjectStrings("language").joinToString("\u001f"),
                )
            }
            media.optJSONObject("notebook")?.let { notebook ->
                notebooks += NotebookEntity(
                    itemId = id,
                    description = notebook.optNullable("description"),
                    coverColor = notebook.getString("coverColor"),
                    coverStyle = notebook.getString("coverStyle"),
                    bindingStyle = notebook.getString("bindingStyle"),
                    pageWidthMm = notebook.getDouble("pageWidthMm").toFloat(),
                    pageHeightMm = notebook.getDouble("pageHeightMm").toFloat(),
                    paperStyle = notebook.getString("paperStyle"),
                    lineSpacingMm = notebook.getDouble("lineSpacingMm").toFloat(),
                    pageCount = notebook.getInt("pageCount"),
                    revision = notebook.getInt("revision"),
                    updatedAt = notebook.getString("updatedAt"),
                )
            }
        }
        return RemoteLibraryCatalog(library, items, files, artwork, games, comics, books, music, anime, notebooks, videoInventories)
    }

    fun musicState(): RemoteMusicState = decodeMusicState(get("/api/v1/music/state").getJSONObject("data"))

    fun activitySessions(): List<ActivitySessionEntity> {
        val values = get("/api/v1/activity/sessions").getJSONArray("data")
        return buildList { for (index in 0 until values.length()) add(decodeActivitySession(values.getJSONObject(index))) }
    }

    fun putActivitySession(value: ActivitySessionEntity): ActivitySessionEntity {
        val body = JSONObject()
            .put("id", value.id).put("itemId", value.itemId).put("itemTitle", value.itemTitle)
            .put("itemCoverUrl", value.itemCoverUrl.orEmpty()).put("kind", value.kind)
            .put("startedAt", java.time.Instant.ofEpochMilli(value.startedAt).toString())
            .put("endedAt", java.time.Instant.ofEpochMilli(value.endedAt).toString())
            .put("timezoneOffsetMinutes", value.timezoneOffsetMinutes).put("activeSeconds", value.activeSeconds)
            .put("source", value.source).put("deviceId", value.deviceId).put("note", value.note)
            .put("revision", value.revision)
        value.deletedAt?.let { body.put("deletedAt", java.time.Instant.ofEpochMilli(it).toString()) }
        return decodeActivitySession(musicRequest("PUT", "/api/v1/activity/sessions/${encodeSegment(value.id)}", body.toString())!!.getJSONObject("data"))
    }

    fun videoState(): RemoteVideoState {
        val data = get("/api/v1/video/state").getJSONObject("data")
        val values = data.getJSONArray("items")
        val items = buildList {
            for (index in 0 until values.length()) values.getJSONObject(index).let { value ->
                add(VideoWatchStateEntity(value.getString("itemId"), value.getString("fileSha256"), value.getDouble("positionSeconds"), value.getDouble("durationSeconds"), value.getBoolean("completed"), value.getLong("revision"), value.getString("updatedAt"), false))
            }
        }
        return RemoteVideoState(items, data.stringList("favorites"))
    }

    fun putVideoProgress(value: VideoWatchStateEntity): VideoWatchStateEntity {
        val body = JSONObject().put("fileSha256", value.fileSha256).put("positionSeconds", value.positionSeconds).put("durationSeconds", value.durationSeconds).put("completed", value.completed)
        if (value.revision > 0) body.put("revision", value.revision)
        val saved = musicRequest("PUT", "/api/v1/video/progress/${encodeSegment(value.itemId)}", body.toString())!!.getJSONObject("data")
        return VideoWatchStateEntity(saved.getString("itemId"), saved.getString("fileSha256"), saved.getDouble("positionSeconds"), saved.getDouble("durationSeconds"), saved.getBoolean("completed"), saved.getLong("revision"), saved.getString("updatedAt"), false)
    }

    fun videoPlayback(itemId: String): RemoteVideoPlayback = get("/api/v1/items/${encodeSegment(itemId)}/playback").getJSONObject("data").let { data ->
        RemoteVideoPlayback(
            data.getString("fileSha256"),
            data.getString("directUrl"),
            data.optString("directMediaType", "video/*"),
            data.optNullable("hlsMasterUrl"),
            data.optJSONArray("textTracks")?.let { tracks ->
                (0 until tracks.length()).map { index -> tracks.getJSONObject(index).let { RemoteVideoTextTrack(it.getString("fileId"), it.getString("name"), it.getString("url")) } }
            }.orEmpty(),
            data.toString(),
        )
    }

    /** Null when the server has no lyrics for the track. */
    fun musicLyrics(itemId: String): RemoteLyrics? {
        val data = try {
            get("/api/v1/items/${encodeSegment(itemId)}/lyrics").getJSONObject("data")
        } catch (error: CloudShelfApiException) {
            if (error.status == 404) return null else throw error
        }
        val lines = data.optJSONArray("lines") ?: org.json.JSONArray()
        return RemoteLyrics(
            kind = data.optString("kind", "plain"),
            source = data.optString("source"),
            lines = (0 until lines.length()).map { index ->
                val line = lines.getJSONObject(index)
                RemoteLyricLine(if (line.has("timeMs") && !line.isNull("timeMs")) line.getLong("timeMs") else null, line.optString("text"))
            },
        )
    }

    fun bookNarration(itemId: String): RemoteBookNarration = get("/api/v1/items/${encodeSegment(itemId)}/narration").getJSONObject("data").let { data ->
        val audio = data.getJSONObject("audio")
        val chapterValues = data.getJSONArray("chapters")
        RemoteBookNarration(
            version = data.getInt("version"),
            itemId = data.getString("itemId"),
            sourceSha256 = data.getString("sourceSha256"),
            title = data.getString("title"),
            narrator = data.optString("narrator"),
            audio = RemoteBookNarrationAudio(
                url = audio.getString("url"), mediaType = audio.getString("mediaType"), size = audio.getLong("size"),
                sha256 = audio.getString("sha256"), durationMs = audio.getLong("durationMs"),
            ),
            chapters = (0 until chapterValues.length()).map { index -> chapterValues.getJSONObject(index).let { chapter ->
                RemoteBookNarrationChapter(
                    index = chapter.getInt("index"), href = chapter.getString("href"), title = chapter.getString("title"),
                    wordStartsMs = chapter.getJSONArray("wordStartsMs").toLongArray(),
                    wordEndsMs = chapter.getJSONArray("wordEndsMs").toLongArray(),
                    sentenceEnds = chapter.getJSONArray("sentenceEnds").toIntArray(),
                )
            } },
        )
    }

    fun bookIllustrations(itemId: String): RemoteBookIllustrations = get("/api/v1/items/${encodeSegment(itemId)}/illustrations").getJSONObject("data").let { data ->
        val imageValues = data.getJSONArray("images")
        RemoteBookIllustrations(
            version = data.getInt("version"), itemId = data.getString("itemId"),
            sourceSha256 = data.getString("sourceSha256"), audioSha256 = data.getString("audioSha256"),
            audioDurationMs = data.getLong("audioDurationMs"), title = data.getString("title"),
            images = (0 until imageValues.length()).map { index -> imageValues.getJSONObject(index).let { image ->
                RemoteBookIllustration(
                    id = image.getString("id"), url = image.getString("url"), mediaType = image.getString("mediaType"),
                    size = image.getLong("size"), sha256 = image.getString("sha256"), timeMs = image.getLong("timeMs"),
                    chapterIndex = image.getInt("chapterIndex"), alt = image.getString("alt"),
                )
            } },
        )
    }

    fun setMusicFavorite(trackId: String, favorite: Boolean) {
        musicRequest(if (favorite) "PUT" else "DELETE", "/api/v1/music/favorites/${encodeSegment(trackId)}")
    }

    fun createMusicPlaylist(name: String): RemoteMusicPlaylist {
        val data = musicRequest("POST", "/api/v1/music/playlists", JSONObject().put("name", name).toString())!!.getJSONObject("data")
        return decodeMusicPlaylist(data)
    }

    fun renameMusicPlaylist(id: String, name: String) {
        musicRequest("PUT", "/api/v1/music/playlists/${encodeSegment(id)}", JSONObject().put("name", name).toString())
    }

    fun deleteMusicPlaylist(id: String) {
        musicRequest("DELETE", "/api/v1/music/playlists/${encodeSegment(id)}")
    }

    fun replaceMusicPlaylistTracks(id: String, trackIds: List<String>) {
        musicRequest("PUT", "/api/v1/music/playlists/${encodeSegment(id)}/tracks", JSONObject().put("trackIds", org.json.JSONArray(trackIds)).toString())
    }

    fun recordMusicHistory(trackId: String) {
        musicRequest("POST", "/api/v1/music/history", JSONObject().put("trackId", trackId).toString())
    }

    fun notebookPage(notebookId: String, pageIndex: Int): NotebookApiResult<RemoteNotebookPage> = request(
        method = "GET",
        path = "/api/v1/notebooks/${encodeSegment(notebookId)}/pages/$pageIndex",
    ) { root, connection ->
        val data = root.getJSONObject("data")
        RemoteNotebookPage(
            notebookId = data.getString("notebookId"),
            pageIndex = data.getInt("pageIndex"),
            revision = data.getInt("revision"),
            updatedAt = data.getString("updatedAt"),
            etag = connection.getHeaderField("ETag").orEmpty(),
            ink = InkJson.decode(data.getJSONObject("ink").toString()),
        )
    }

    fun saveNotebookPage(notebookId: String, pageIndex: Int, etag: String, ink: InkDocument): NotebookApiResult<RemoteNotebookPage> = request(
        method = "PUT",
        path = "/api/v1/notebooks/${encodeSegment(notebookId)}/pages/$pageIndex",
        body = InkJson.encode(ink),
        ifMatch = etag,
    ) { root, connection ->
        val data = root.getJSONObject("data")
        RemoteNotebookPage(
            notebookId = data.getString("notebookId"),
            pageIndex = data.getInt("pageIndex"),
            revision = data.getInt("revision"),
            updatedAt = data.getString("updatedAt"),
            etag = connection.getHeaderField("ETag").orEmpty(),
            ink = InkJson.decode(data.getJSONObject("ink").toString()),
        )
    }

    fun addNotebookPage(notebookId: String): NotebookApiResult<Pair<Int, Int>> = request(
        method = "POST",
        path = "/api/v1/notebooks/${encodeSegment(notebookId)}/pages",
        body = "",
    ) { root, _ ->
        val data = root.getJSONObject("data")
        data.getInt("pageIndex") to data.getInt("revision")
    }

    private fun get(path: String): JSONObject {
        val connection = URL(baseUrl.trimEnd('/') + path).openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        connection.setRequestProperty("Accept", "application/json")
        token()?.takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
        try {
            val status = connection.responseCode
            if (status !in 200..299) throw CloudShelfApiException(status, "CloudShelf returned HTTP $status")
            return JSONObject(readBounded(connection.inputStream))
        } finally {
            connection.disconnect()
        }
    }

    private fun musicRequest(method: String, path: String, body: String? = null): JSONObject? {
        val connection = URL(baseUrl.trimEnd('/') + path).openConnection() as HttpURLConnection
        connection.requestMethod = method
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        connection.setRequestProperty("Accept", "application/json")
        token()?.takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
        if (body != null) {
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
        }
        try {
            val status = connection.responseCode
            val text = (if (status in 200..299) connection.inputStream else connection.errorStream)?.let(::readBounded).orEmpty()
            if (status !in 200..299) throw CloudShelfApiException(status, runCatching { JSONObject(text).getJSONObject("data").getString("error") }.getOrDefault("CloudShelf returned HTTP $status"))
            return text.takeIf { it.isNotBlank() }?.let(::JSONObject)
        } finally {
            connection.disconnect()
        }
    }

    private fun decodeActivitySession(value: JSONObject): ActivitySessionEntity = ActivitySessionEntity(
        id = value.getString("id"), itemId = value.getString("itemId"), itemTitle = value.getString("itemTitle"),
        itemCoverUrl = value.optNullable("itemCoverUrl"), kind = value.getString("kind"),
        startedAt = java.time.Instant.parse(value.getString("startedAt")).toEpochMilli(),
        endedAt = java.time.Instant.parse(value.getString("endedAt")).toEpochMilli(),
        timezoneOffsetMinutes = value.getInt("timezoneOffsetMinutes"), activeSeconds = value.getLong("activeSeconds"),
        source = value.getString("source"), deviceId = value.getString("deviceId"), note = value.optString("note"),
        createdAt = java.time.Instant.parse(value.getString("createdAt")).toEpochMilli(),
        updatedAt = java.time.Instant.parse(value.getString("updatedAt")).toEpochMilli(),
        deletedAt = value.optNullable("deletedAt")?.let { java.time.Instant.parse(it).toEpochMilli() },
        revision = value.getLong("revision"), dirty = false,
    )

    private fun decodeMusicState(data: JSONObject): RemoteMusicState {
        val favorites = data.getJSONArray("favorites").let { values -> buildList { for (index in 0 until values.length()) add(values.getString(index)) } }
        val playlists = data.getJSONArray("playlists").let { values -> buildList { for (index in 0 until values.length()) add(decodeMusicPlaylist(values.getJSONObject(index))) } }
        val history = data.getJSONArray("history").let { values -> buildList { for (index in 0 until values.length()) values.getJSONObject(index).let { add(RemoteMusicHistory(it.getLong("id"), it.getString("trackId"), it.getString("playedAt"))) } } }
        return RemoteMusicState(favorites, playlists, history)
    }

    private fun decodeMusicPlaylist(value: JSONObject): RemoteMusicPlaylist = RemoteMusicPlaylist(
        value.getString("id"), value.getString("name"), value.stringList("trackIds"), value.getString("createdAt"), value.getString("updatedAt"),
    )

    private fun <T> request(
        method: String,
        path: String,
        body: String? = null,
        ifMatch: String? = null,
        decode: (JSONObject, HttpURLConnection) -> T,
    ): NotebookApiResult<T> = try {
        val connection = URL(baseUrl.trimEnd('/') + path).openConnection() as HttpURLConnection
        connection.requestMethod = method
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        connection.setRequestProperty("Accept", "application/json")
        token()?.takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
        ifMatch?.let { connection.setRequestProperty("If-Match", it) }
        if (body != null) {
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            connection.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
        }
        try {
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val text = stream?.let(::readBounded).orEmpty()
            if (status in 200..299) NotebookApiResult.Success(decode(JSONObject(text), connection))
            else {
                val message = runCatching { JSONObject(text).getJSONObject("data").optString("error") }.getOrNull()
                    ?.takeIf { it.isNotBlank() } ?: "CloudShelf returned HTTP $status"
                if (status == 412) NotebookApiResult.Conflict(message) else NotebookApiResult.HttpError(status, message)
            }
        } finally {
            connection.disconnect()
        }
    } catch (error: Exception) {
        NotebookApiResult.NetworkError(error.message ?: "Could not reach CloudShelf")
    }

    private fun readBounded(stream: InputStream): String {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(8 * 1024)
        var total = 0
        while (true) {
            val count = stream.read(buffer)
            if (count < 0) break
            total += count
            if (total > MAX_RESPONSE_BYTES) throw CloudShelfApiException(null, "CloudShelf response exceeded the 5 MiB limit")
            output.write(buffer, 0, count)
        }
        return output.toString(Charsets.UTF_8.name())
    }

    private fun encodeSegment(value: String): String = java.net.URLEncoder.encode(value, Charsets.UTF_8.name()).replace("+", "%20")

    companion object { private const val MAX_RESPONSE_BYTES = 5 * 1024 * 1024 }
}

class CloudShelfApiException(val status: Int?, message: String) : Exception(message)

/**
 * When a catalog item entered the server catalog, in epoch milliseconds. Servers without the
 * `item-added-at` capability omit `addedAt`; the primary file's modification time stands in,
 * which is also how the server backfills items cataloged before it recorded added times.
 */
internal fun catalogAddedAt(value: JSONObject): Long? {
    value.optNullable("addedAt")?.let { raw ->
        runCatching { java.time.Instant.parse(raw).toEpochMilli() }.getOrNull()?.let { return it }
    }
    val mtime = value.optLong("mtime", 0)
    return if (mtime > 0) mtime * 1000 else null
}

private fun JSONObject.optNullable(key: String): String? = optString(key).takeIf { has(key) && !isNull(key) && it.isNotBlank() }
private fun JSONObject.optDoubleOrNull(key: String): Double? = if (has(key) && !isNull(key)) optDouble(key).takeUnless { it.isNaN() } else null
private fun JSONObject.optIntOrNull(key: String): Int? = if (has(key) && !isNull(key)) optInt(key) else null
private fun org.json.JSONArray.toLongArray(): LongArray = LongArray(length()) { getLong(it) }
private fun org.json.JSONArray.toIntArray(): IntArray = IntArray(length()) { getInt(it) }

private fun org.json.JSONArray?.jsonObjectStrings(key: String): List<String> {
    val values = this ?: return emptyList()
    return buildList { for (index in 0 until values.length()) values.optJSONObject(index)?.optString(key)?.takeIf { it.isNotBlank() }?.let(::add) }
}

private fun JSONObject.stringList(key: String): List<String> {
    val values = optJSONArray(key) ?: return emptyList()
    return buildList { for (index in 0 until values.length()) values.optString(index).takeIf { it.isNotBlank() }?.let(::add) }
}
