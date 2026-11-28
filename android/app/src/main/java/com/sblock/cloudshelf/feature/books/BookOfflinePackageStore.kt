package com.sblock.cloudshelf.feature.books

import android.net.Uri
import android.os.StatFs
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.data.api.CloudShelfApiException
import com.sblock.cloudshelf.data.api.RemoteBookIllustration
import com.sblock.cloudshelf.data.api.RemoteBookIllustrations
import com.sblock.cloudshelf.data.api.RemoteBookNarration
import com.sblock.cloudshelf.data.api.RemoteBookNarrationAudio
import com.sblock.cloudshelf.data.api.RemoteBookNarrationChapter
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject

internal data class PreparedBookOfflinePackage(
    val itemId: String,
    val sourceSha256: String,
    val narration: RemoteBookNarration,
    val illustrations: RemoteBookIllustrations?,
) {
    val downloadBytes: Long get() = narration.audio.size + illustrations?.images.orEmpty().sumOf { it.size }
}

internal data class LocalBookOfflinePackage(
    val narration: RemoteBookNarration,
    val illustrations: RemoteBookIllustrations?,
    val audioFile: File,
)

/**
 * Owns detached book media as one revision-bound offline package. A marker is
 * published only after every audio and image byte has passed size and SHA-256
 * verification. Partial members remain resumable but are never exposed.
 */
internal class BookOfflinePackageStore internal constructor(
    private val filesDir: File,
    private val fetchNarration: (String) -> RemoteBookNarration,
    private val fetchIllustrations: (String) -> RemoteBookIllustrations,
    private val authorizationHeader: (String) -> String?,
    private val httpClient: OkHttpClient = client,
) {
    constructor(app: CloudShelfApplication) : this(
        app.filesDir,
        app::bookNarration,
        app::bookIllustrations,
        app::playbackAuthorization,
    )

    suspend fun prepare(itemId: String, sourceSha256: String): PreparedBookOfflinePackage = withContext(Dispatchers.IO) {
        require(validId(itemId) && validHash(sourceSha256)) { "Invalid book identity" }
        val narration = fetchNarration(itemId)
        require(narration.itemId == itemId && narration.sourceSha256.equals(sourceSha256, true)) {
            "Listening metadata does not match this book edition"
        }
        validateNarration(narration)
        val illustrations = try {
            fetchIllustrations(itemId).also { validateIllustrations(it, narration) }
        } catch (error: CloudShelfApiException) {
            if (error.status == 404) null else throw error
        }
        PreparedBookOfflinePackage(itemId, sourceSha256.lowercase(), narration, illustrations)
    }

    suspend fun download(
        prepared: PreparedBookOfflinePackage,
        onProgress: suspend (downloaded: Long, total: Long) -> Unit = { _, _ -> },
    ): LocalBookOfflinePackage = withContext(Dispatchers.IO) {
        val existing = load(prepared.itemId, prepared.sourceSha256, prepared.narration.audio.sha256)
        if (existing?.matches(prepared) == true) return@withContext existing
        val itemRoot = itemRoot(prepared.itemId, prepared.sourceSha256).apply { mkdirs() }
        val audioHash = prepared.narration.audio.sha256.lowercase()
        val final = File(itemRoot, audioHash)
        val upgrading = existing != null && final.isDirectory
        val staging = File(itemRoot, ".$audioHash.partial")
        val destination = if (upgrading) final else staging.apply { mkdirs() }
        val members = buildList {
            add(DownloadMember(prepared.narration.audio.url, prepared.narration.audio.size, audioHash, File(destination, AUDIO_FILE)))
            prepared.illustrations?.images.orEmpty().forEachIndexed { index, image ->
                add(DownloadMember(image.url, image.size, image.sha256.lowercase(), File(destination, imageFilename(index, image))))
            }
        }
        val expectedFiles = members.mapTo(mutableSetOf()) { it.file.name }.apply { add(MARKER_FILE) }
        if (!upgrading) staging.listFiles()?.filter { it.name !in expectedFiles }?.forEach { it.deleteRecursively() }
        val trustedFiles = existing?.trustedFiles().orEmpty()
        val required = members.sumOf { it.size }
        val present = members.sumOf { member -> member.file.takeIf { it.isFile }?.length()?.coerceAtMost(member.size) ?: 0L }
        val remaining = (required - present).coerceAtLeast(0)
        val available = StatFs(filesDir.absolutePath).availableBytes
        require(available >= remaining + MIN_FREE_BYTES) {
            "Not enough device storage for the complete offline listening package"
        }
        var completed = 0L
        for (member in members) {
            currentCoroutineContext().ensureActive()
            val trusted = trustedFiles[member.sha256]?.takeIf {
                it.absolutePath == member.file.absolutePath && it.isFile && it.length() == member.size
            }
            if (trusted == null) downloadMember(member) { received -> onProgress(completed + received, required) }
            completed += member.size
            onProgress(completed, required)
        }
        val marker = encodePackage(prepared).toString()
        if (upgrading) {
            val temporaryMarker = File(final, ".$MARKER_FILE.tmp")
            temporaryMarker.writeText(marker)
            Files.move(
                temporaryMarker.toPath(),
                File(final, MARKER_FILE).toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
            final.listFiles()?.filter { it.name !in expectedFiles }?.forEach { it.deleteRecursively() }
            staging.deleteRecursively()
        } else {
            File(staging, MARKER_FILE).writeText(marker)
            if (final.exists()) final.deleteRecursively()
            check(staging.renameTo(final)) { "Could not publish the verified offline listening package" }
            itemRoot.listFiles()?.filter { it != final }?.forEach { it.deleteRecursively() }
        }
        val published = load(prepared.itemId, prepared.sourceSha256, audioHash)
            ?: error("Offline listening package failed its publication check")
        File(root(), prepared.itemId).listFiles()?.filter { it != itemRoot }?.forEach { it.deleteRecursively() }
        published
    }

    suspend fun load(itemId: String, sourceSha256: String, audioSha256: String): LocalBookOfflinePackage? =
        withContext(Dispatchers.IO) {
            if (!validId(itemId) || !validHash(sourceSha256) || !validHash(audioSha256)) return@withContext null
            val directory = File(itemRoot(itemId, sourceSha256), audioSha256.lowercase())
            val marker = File(directory, MARKER_FILE)
            if (!marker.isFile || marker.length() !in 1..MAX_MARKER_BYTES) return@withContext null
            runCatching {
                val decoded = decodePackage(JSONObject(marker.readText()), directory)
                require(decoded.narration.itemId == itemId)
                require(decoded.narration.sourceSha256.equals(sourceSha256, true))
                require(decoded.narration.audio.sha256.equals(audioSha256, true))
                require(decoded.audioFile.isFile && decoded.audioFile.length() == decoded.narration.audio.size)
                decoded.illustrations?.images.orEmpty().forEach { image ->
                    val file = File(Uri.parse(image.url).path ?: error("Invalid local illustration path"))
                    require(file.isFile && file.length() == image.size)
                }
                decoded
            }.getOrNull()
        }

    suspend fun remove(itemId: String) = withContext(Dispatchers.IO) {
        if (validId(itemId)) File(root(), itemId).deleteRecursively()
    }

    private fun LocalBookOfflinePackage.matches(prepared: PreparedBookOfflinePackage): Boolean {
        if (!narration.sourceSha256.equals(prepared.sourceSha256, true) ||
            !narration.audio.sha256.equals(prepared.narration.audio.sha256, true) ||
            narration.audio.size != prepared.narration.audio.size) return false
        val localImages = illustrations?.images.orEmpty()
        val remoteImages = prepared.illustrations?.images.orEmpty()
        return localImages.size == remoteImages.size && localImages.indices.all { index ->
            val local = localImages[index]
            val remote = remoteImages[index]
            local.id == remote.id && local.sha256.equals(remote.sha256, true) && local.size == remote.size &&
                local.timeMs == remote.timeMs && local.chapterIndex == remote.chapterIndex
        }
    }

    private fun LocalBookOfflinePackage.trustedFiles(): Map<String, File> = buildMap {
        put(narration.audio.sha256.lowercase(), audioFile)
        illustrations?.images.orEmpty().forEach { image ->
            Uri.parse(image.url).path?.let { put(image.sha256.lowercase(), File(it)) }
        }
    }

    private suspend fun downloadMember(member: DownloadMember, progress: suspend (Long) -> Unit) {
        member.file.parentFile?.mkdirs()
        var offset = member.file.takeIf { it.isFile }?.length() ?: 0L
        if (offset > member.size) {
            member.file.delete()
            offset = 0
        }
        if (offset == member.size) {
            if (sha256(member.file).equals(member.sha256, true)) {
                progress(offset)
                return
            }
            member.file.delete()
            offset = 0
        }
        val authorization = authorizationHeader(member.url)
            ?: error("Offline media URL does not match the configured authenticated server")
        RandomAccessFile(member.file, "rw").use { output ->
            while (offset < member.size) {
                currentCoroutineContext().ensureActive()
                val end = minOf(member.size - 1, offset + RANGE_BYTES - 1)
                val request = Request.Builder().url(member.url)
                    .header("Authorization", authorization)
                    .header("Range", "bytes=$offset-$end")
                    .header("If-Match", "\"sha256-${member.sha256}\"")
                    .build()
                httpClient.newCall(request).execute().use { response ->
                    if (response.code != 206) throw IOException("Offline media download returned HTTP ${response.code}")
                    val expectedRange = "bytes $offset-$end/${member.size}"
                    if (response.header("Content-Range") != expectedRange) throw IOException("Offline media returned an invalid byte range")
                    val body = response.body ?: throw IOException("Offline media response was empty")
                    output.seek(offset)
                    body.byteStream().use { input ->
                        val buffer = ByteArray(BUFFER_BYTES)
                        var chunk = 0L
                        val expected = end - offset + 1
                        while (chunk < expected) {
                            currentCoroutineContext().ensureActive()
                            val count = input.read(buffer, 0, minOf(buffer.size.toLong(), expected - chunk).toInt())
                            if (count < 0) throw IOException("Offline media download was interrupted")
                            output.write(buffer, 0, count)
                            chunk += count
                            progress(offset + chunk)
                        }
                    }
                }
                offset = end + 1
            }
        }
        if (!sha256(member.file).equals(member.sha256, true)) {
            member.file.delete()
            throw IOException("Offline media checksum did not match")
        }
    }

    private fun itemRoot(itemId: String, sourceSha256: String) =
        File(File(root(), itemId), sourceSha256.lowercase())

    private fun root() = File(filesDir, "book-offline")

    private data class DownloadMember(val url: String, val size: Long, val sha256: String, val file: File)

    companion object {
        private const val VERSION = 1
        private const val MARKER_FILE = "package.json"
        private const val AUDIO_FILE = "narration.audio"
        private const val MAX_MARKER_BYTES = 8L * 1024 * 1024
        private const val RANGE_BYTES = 8L * 1024 * 1024
        private const val BUFFER_BYTES = 64 * 1024
        private const val MIN_FREE_BYTES = 128L * 1024 * 1024
        private const val MAX_AUDIO_BYTES = 8L * 1024 * 1024 * 1024
        private const val MAX_IMAGE_BYTES = 32L * 1024 * 1024
        private const val MAX_IMAGE_PACKAGE_BYTES = 1L * 1024 * 1024 * 1024
        private const val MAX_IMAGES = 10_000
        private const val MAX_CHAPTERS = 10_000
        private const val MAX_WORDS = 5_000_000L
        private val idPattern = Regex("[A-Za-z0-9_-]{1,128}")
        private val hashPattern = Regex("[a-fA-F0-9]{64}")
        private val client = OkHttpClient.Builder()
            .followRedirects(false).followSslRedirects(false)
            .connectTimeout(20, TimeUnit.SECONDS).readTimeout(60, TimeUnit.SECONDS)
            .callTimeout(0, TimeUnit.MILLISECONDS).build()

        private fun validId(value: String) = idPattern.matches(value)
        private fun validHash(value: String) = hashPattern.matches(value)

        private fun imageFilename(index: Int, image: RemoteBookIllustration): String {
            val extension = when (image.mediaType) {
                "image/jpeg" -> "jpg"
                "image/png" -> "png"
                else -> "webp"
            }
            return "%05d-%s.%s".format(index, image.sha256.lowercase().take(24), extension)
        }

        private fun encodePackage(value: PreparedBookOfflinePackage) = JSONObject()
            .put("version", VERSION)
            .put("itemId", value.itemId)
            .put("sourceSha256", value.sourceSha256.lowercase())
            .put("narration", encodeNarration(value.narration))
            .put("illustrations", value.illustrations?.let(::encodeIllustrations) ?: JSONObject.NULL)

        private fun encodeNarration(value: RemoteBookNarration) = JSONObject()
            .put("version", value.version).put("itemId", value.itemId).put("sourceSha256", value.sourceSha256.lowercase())
            .put("title", value.title).put("narrator", value.narrator)
            .put("audio", JSONObject().put("mediaType", value.audio.mediaType).put("size", value.audio.size)
                .put("sha256", value.audio.sha256.lowercase()).put("durationMs", value.audio.durationMs))
            .put("chapters", JSONArray().apply { value.chapters.forEach { chapter ->
                put(JSONObject().put("index", chapter.index).put("href", chapter.href).put("title", chapter.title)
                    .put("wordStartsMs", chapter.wordStartsMs.toJson()).put("wordEndsMs", chapter.wordEndsMs.toJson())
                    .put("sentenceEnds", chapter.sentenceEnds.toJson()))
            } })

        private fun encodeIllustrations(value: RemoteBookIllustrations) = JSONObject()
            .put("version", value.version).put("itemId", value.itemId).put("sourceSha256", value.sourceSha256.lowercase())
            .put("audioSha256", value.audioSha256.lowercase()).put("audioDurationMs", value.audioDurationMs).put("title", value.title)
            .put("images", JSONArray().apply { value.images.forEach { image ->
                put(JSONObject().put("id", image.id).put("mediaType", image.mediaType).put("size", image.size)
                    .put("sha256", image.sha256.lowercase()).put("timeMs", image.timeMs)
                    .put("chapterIndex", image.chapterIndex).put("alt", image.alt))
            } })

        private fun decodePackage(value: JSONObject, directory: File): LocalBookOfflinePackage {
            require(value.getInt("version") == VERSION)
            val narration = decodeNarration(value.getJSONObject("narration"), directory)
            val illustrations = value.optJSONObject("illustrations")?.let { decodeIllustrations(it, directory) }
            validateNarration(narration)
            illustrations?.let { validateIllustrations(it, narration) }
            return LocalBookOfflinePackage(narration, illustrations, File(directory, AUDIO_FILE))
        }

        private fun decodeNarration(value: JSONObject, directory: File): RemoteBookNarration {
            val audio = value.getJSONObject("audio")
            val chapters = value.getJSONArray("chapters")
            return RemoteBookNarration(
                value.getInt("version"), value.getString("itemId"), value.getString("sourceSha256"),
                value.getString("title"), value.optString("narrator"),
                RemoteBookNarrationAudio(Uri.fromFile(File(directory, AUDIO_FILE)).toString(), audio.getString("mediaType"),
                    audio.getLong("size"), audio.getString("sha256"), audio.getLong("durationMs")),
                (0 until chapters.length()).map { index -> chapters.getJSONObject(index).let { chapter ->
                    RemoteBookNarrationChapter(chapter.getInt("index"), chapter.getString("href"), chapter.getString("title"),
                        chapter.getJSONArray("wordStartsMs").longArray(), chapter.getJSONArray("wordEndsMs").longArray(),
                        chapter.getJSONArray("sentenceEnds").intArray())
                } },
            )
        }

        private fun decodeIllustrations(value: JSONObject, directory: File): RemoteBookIllustrations {
            val images = value.getJSONArray("images")
            return RemoteBookIllustrations(
                value.getInt("version"), value.getString("itemId"), value.getString("sourceSha256"),
                value.getString("audioSha256"), value.getLong("audioDurationMs"), value.getString("title"),
                (0 until images.length()).map { index -> images.getJSONObject(index).let { image ->
                    val decoded = RemoteBookIllustration(image.getString("id"), "", image.getString("mediaType"), image.getLong("size"),
                        image.getString("sha256"), image.getLong("timeMs"), image.getInt("chapterIndex"), image.getString("alt"))
                    decoded.copy(url = Uri.fromFile(File(directory, imageFilename(index, decoded))).toString())
                } },
            )
        }

        private fun validateNarration(value: RemoteBookNarration) {
            require(value.version == 1 && validId(value.itemId) && validHash(value.sourceSha256))
            require(value.audio.mediaType.startsWith("audio/") && value.audio.size in 1..MAX_AUDIO_BYTES &&
                validHash(value.audio.sha256) && value.audio.durationMs > 0)
            require(value.chapters.isNotEmpty() && value.chapters.size <= MAX_CHAPTERS)
            require(value.chapters.map { it.index }.toSet().size == value.chapters.size)
            var words = 0L
            value.chapters.forEach { chapter ->
                require(chapter.href.isNotBlank() && chapter.wordStartsMs.size == chapter.wordEndsMs.size)
                words += chapter.wordStartsMs.size
                require(words <= MAX_WORDS)
                chapter.wordStartsMs.indices.forEach { index ->
                    require(chapter.wordStartsMs[index] in 0 until value.audio.durationMs)
                    require(chapter.wordEndsMs[index] in chapter.wordStartsMs[index]..value.audio.durationMs)
                    if (index > 0) require(chapter.wordStartsMs[index] >= chapter.wordStartsMs[index - 1])
                }
                require(chapter.sentenceEnds.all { it in chapter.wordStartsMs.indices } &&
                    (1 until chapter.sentenceEnds.size).all { chapter.sentenceEnds[it - 1] < chapter.sentenceEnds[it] })
            }
        }

        private fun validateIllustrations(value: RemoteBookIllustrations, narration: RemoteBookNarration) {
            require(value.version == 1 && value.itemId == narration.itemId && value.sourceSha256.equals(narration.sourceSha256, true))
            require(value.audioSha256.equals(narration.audio.sha256, true) && value.audioDurationMs == narration.audio.durationMs)
            require(value.images.size in 1..MAX_IMAGES && value.images.sumOf { it.size } <= MAX_IMAGE_PACKAGE_BYTES)
            val chapterIndexes = narration.chapters.mapTo(mutableSetOf()) { it.index }
            require(value.images.map { it.id }.toSet().size == value.images.size)
            require(value.images.all {
                validId(it.id) && it.mediaType in setOf("image/jpeg", "image/png", "image/webp") &&
                    it.size in 1..MAX_IMAGE_BYTES && validHash(it.sha256) && it.timeMs in 0 until narration.audio.durationMs &&
                    it.chapterIndex in chapterIndexes && it.alt.isNotBlank() && it.alt.length <= 2_000
            })
            require(value.images.zipWithNext().all { (left, right) -> left.timeMs < right.timeMs })
        }

        private fun LongArray.toJson() = JSONArray().apply { forEach { put(it) } }
        private fun IntArray.toJson() = JSONArray().apply { forEach { put(it) } }
        private fun JSONArray.longArray() = LongArray(length()) { getLong(it) }
        private fun JSONArray.intArray() = IntArray(length()) { getInt(it) }
    }
}
