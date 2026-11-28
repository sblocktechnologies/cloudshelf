package com.sblock.cloudshelf.feature.comics.reader.document

import com.sblock.cloudshelf.feature.comics.reader.render.PreviewKey
import com.sblock.cloudshelf.feature.comics.reader.render.PreviewRenderer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.InternalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLEncoder
import java.util.zip.CRC32
import kotlin.coroutines.coroutineContext

@OptIn(InternalCoroutinesApi::class)
class RemoteCbzDocument private constructor(
    override val revision: DocumentRevision,
    private val serverBaseUrl: URL,
    private val token: () -> String?,
    private val pages: List<RemotePage>,
    cacheRoot: File,
    private val renderer: PreviewRenderer,
    /** Longest edge to request when streaming, or null for original pages. */
    private val maxEdge: Int? = null,
) : ComicDocument {
    private val pageStore = MaterializedPageStore(cacheRoot, revision.sha256)
    private val downloadMutex = Mutex()
    override val pageCount: Int get() = pages.size

    override suspend fun pageInfo(index: Int): PageInfo = pages.getOrNull(index)?.info
        ?: throw IndexOutOfBoundsException("Page $index")

    override suspend fun render(request: RenderRequest): RenderResult = withContext(Dispatchers.IO) {
        val page = pages.getOrNull(request.pageIndex) ?: throw IndexOutOfBoundsException("Page ${request.pageIndex}")
        val entry = page.cacheEntry()
        val materialized = downloadMutex.withLock {
            screenSized(page) ?: pageStore.acquire(entry) ?: download(page, entry)
        }
        val lease = materialized.use {
            renderer.render(PreviewKey("${revision.sha256}:${page.info.id}"), it.file, request.targetWidth, request.targetHeight)
        }
        RenderResult(page.info, lease)
    }

    private suspend fun download(page: RemotePage, entry: CbzEntry): MaterializedFile = withTimeout(REQUEST_DEADLINE_MS) {
        val url = revisionUrl(page.url)
        requireSameOrigin(serverBaseUrl, url)
        val connection = url.openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        connection.instanceFollowRedirects = false
        connection.setRequestProperty("Accept", page.info.mediaType)
        token()?.takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
        val temporary = pageStore.temporary(entry)
        val cancellation = coroutineContext[Job]?.invokeOnCompletion(onCancelling = true, invokeImmediately = true) { if (it is CancellationException) connection.disconnect() }
        try {
            when (val status = connection.responseCode) {
                HttpURLConnection.HTTP_CONFLICT -> throw ComicDocumentException.RevisionChanged()
                !in 200..299 -> throw ComicDocumentException.Remote("Page request failed with HTTP $status")
            }
            val responseType = connection.contentType?.substringBefore(';')?.trim()?.lowercase()
            if (responseType != page.info.mediaType) throw ComicDocumentException.Remote("Remote page MIME type did not match its manifest")
            val crc = CRC32()
            var written = 0L
            connection.inputStream.use { input ->
                FileOutputStream(temporary.file).use { output ->
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    while (true) {
                        coroutineContext.ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        written += count
                        if (written > page.info.byteSize || written > MAX_PAGE_BYTES) throw ComicDocumentException.Remote("Remote page exceeded its declared size")
                        output.write(buffer, 0, count)
                        crc.update(buffer, 0, count)
                    }
                    output.fd.sync()
                }
            }
            if (written != page.info.byteSize || crc.value != page.info.crc32) throw ComicDocumentException.Remote("Remote page failed size or CRC validation")
            return@withTimeout pageStore.publish(entry, temporary)
        } catch (error: CancellationException) {
            pageStore.discard(temporary)
            throw error
        } catch (error: ComicDocumentException) {
            pageStore.discard(temporary)
            throw error
        } catch (error: Exception) {
            pageStore.discard(temporary)
            coroutineContext.ensureActive()
            throw ComicDocumentException.Remote("Remote page could not be loaded", error)
        } finally {
            cancellation?.dispose()
            connection.disconnect()
        }
    }

    /**
     * A screen-sized JPEG of the page, 15 to 20 times smaller than a scanned PNG, which matters on a
     * slow remote link. Returns null whenever the server sends anything else, including the original
     * page when it cannot convert, so the caller falls back to the verified original path.
     */
    private suspend fun screenSized(page: RemotePage): MaterializedFile? {
        val edge = maxEdge ?: return null
        pageStore.acquireDerived(page.info.index, edge)?.let { return it }
        return try {
            downloadDerived(page, edge)
        } catch (error: CancellationException) {
            throw error
        } catch (error: ComicDocumentException.RevisionChanged) {
            throw error
        } catch (_: Exception) {
            null
        }
    }

    private suspend fun downloadDerived(page: RemotePage, edge: Int): MaterializedFile? = withTimeout(REQUEST_DEADLINE_MS) {
        val url = URL(revisionUrl(page.url).toString() + "&maxEdge=" + edge)
        requireSameOrigin(serverBaseUrl, url)
        val connection = url.openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        connection.instanceFollowRedirects = false
        connection.setRequestProperty("Accept", "image/jpeg")
        token()?.takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
        val cancellation = coroutineContext[Job]?.invokeOnCompletion(onCancelling = true, invokeImmediately = true) { if (it is CancellationException) connection.disconnect() }
        var temporary: TemporaryPage? = null
        try {
            when (connection.responseCode) {
                HttpURLConnection.HTTP_CONFLICT -> throw ComicDocumentException.RevisionChanged()
                !in 200..299 -> return@withTimeout null
            }
            val responseType = connection.contentType?.substringBefore(';')?.trim()?.lowercase()
            val etag = connection.getHeaderField("ETag").orEmpty()
            if (responseType != "image/jpeg" || !etag.endsWith("-e$edge\"")) return@withTimeout null
            val pending = pageStore.temporaryDerived(page.info.index, DERIVED_RESERVE_BYTES)
            temporary = pending
            var written = 0L
            connection.inputStream.use { input ->
                FileOutputStream(pending.file).use { output ->
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    while (true) {
                        coroutineContext.ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        written += count
                        if (written > MAX_PAGE_BYTES) return@withTimeout null
                        output.write(buffer, 0, count)
                    }
                    output.fd.sync()
                }
            }
            pageStore.publishDerived(page.info.index, edge, pending).also { temporary = null }
        } finally {
            temporary?.let(pageStore::discard)
            cancellation?.dispose()
            connection.disconnect()
        }
    }

    private fun revisionUrl(value: URL): URL {
        val separator = if (value.query.isNullOrEmpty()) "?" else "&"
        return URL(value.toString() + separator + "documentSha256=" + URLEncoder.encode(revision.sha256, Charsets.UTF_8.name()))
    }

    override fun close() = Unit

    private data class RemotePage(val info: PageInfo, val url: URL) {
        fun cacheEntry() = CbzEntry(info.index, info.name, info.byteSize, info.byteSize, info.crc32, info.mediaType)
    }

    companion object {
        private const val MAX_MANIFEST_BYTES = 2 * 1024 * 1024
        private const val MAX_PAGES = 100_000
        private const val MAX_PAGE_BYTES = 256L * 1024 * 1024
        private const val REQUEST_DEADLINE_MS = 45_000L
        private const val DERIVED_RESERVE_BYTES = 4L * 1024 * 1024

        /**
         * The page edge to stream for a display: its longest side plus 10 percent, rounded up to the
         * server's 256 px steps and kept within 512 to 2816, so the ETag suffix can be checked exactly.
         */
        fun streamEdge(displayLongestPx: Int): Int {
            val wanted = (displayLongestPx * 1.1).toInt().coerceIn(512, 2816)
            return ((wanted + 255) / 256 * 256).coerceIn(512, 4096)
        }

        suspend fun open(
            itemId: String,
            expectedSha256: String,
            serverBaseUrl: String,
            token: () -> String?,
            cacheRoot: File,
            renderer: PreviewRenderer,
            maxEdge: Int? = null,
        ): RemoteCbzDocument = withContext(Dispatchers.IO) {
            withTimeout(REQUEST_DEADLINE_MS) {
            require(itemId.matches(Regex("[A-Za-z0-9_-]{1,128}")))
            require(expectedSha256.matches(Regex("(?i)[0-9a-f]{64}")))
            val base = URL(serverBaseUrl.trimEnd('/') + "/")
            val manifestUrl = URL(base, "api/v1/items/$itemId/pages")
            val connection = manifestUrl.openConnection() as HttpURLConnection
            connection.connectTimeout = 15_000
            connection.readTimeout = 30_000
            connection.instanceFollowRedirects = false
            connection.setRequestProperty("Accept", "application/json")
            token()?.takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
            val cancellation = coroutineContext[Job]?.invokeOnCompletion(onCancelling = true, invokeImmediately = true) { if (it is CancellationException) connection.disconnect() }
            try {
                val status = connection.responseCode
                if (status !in 200..299) throw ComicDocumentException.Remote("Manifest request failed with HTTP $status")
                val bytes = connection.inputStream.use { it.readBounded(MAX_MANIFEST_BYTES) }
                val data = JSONObject(bytes.toString(Charsets.UTF_8)).getJSONObject("data")
                val documentSha = data.getString("documentSha256")
                if (!documentSha.equals(expectedSha256, ignoreCase = true)) throw ComicDocumentException.RevisionChanged()
                val manifestVersion = data.optInt("manifestVersion", 1)
                val values = data.getJSONArray("pages")
                if (values.length() !in 1..MAX_PAGES || data.getInt("pageCount") != values.length()) throw ComicDocumentException.Corrupt("Remote CBZ manifest has an invalid page count")
                val pages = ArrayList<RemotePage>(values.length())
                for (index in 0 until values.length()) {
                    val value = values.getJSONObject(index)
                    if (value.getInt("number") != index) throw ComicDocumentException.Corrupt("Remote CBZ manifest indices are not contiguous")
                    val name = value.getString("name")
                    if (name.toByteArray().size > 4_096) throw ComicDocumentException.Corrupt("Remote CBZ page name is too long")
                    val size = value.getLong("size")
                    if (size !in 1..MAX_PAGE_BYTES) throw ComicDocumentException.Corrupt("Remote CBZ page is too large")
                    val mediaType = value.getString("mediaType")
                    if (mediaType !in setOf("image/jpeg", "image/png", "image/webp", "image/gif")) throw ComicDocumentException.Corrupt("Remote CBZ page type is unsupported")
                    val pageUrl = URL(base, value.getString("url"))
                    requireSameOrigin(base, pageUrl)
                    pages += RemotePage(PageInfo(index, "$index-${value.getLong("crc32")}", name, size, value.getLong("crc32"), mediaType), pageUrl)
                }
                RemoteCbzDocument(DocumentRevision(itemId, expectedSha256, manifestVersion), base, token, pages, cacheRoot, renderer, maxEdge)
            } catch (error: CancellationException) {
                throw error
            } catch (error: ComicDocumentException) {
                throw error
            } catch (error: Exception) {
                coroutineContext.ensureActive()
                throw ComicDocumentException.Remote("Remote CBZ manifest could not be loaded", error)
            } finally {
                cancellation?.dispose()
                connection.disconnect()
            }
            }
        }

        private fun requireSameOrigin(base: URL, candidate: URL) {
            val left = URI(base.protocol, null, base.host, effectivePort(base), null, null, null)
            val right = URI(candidate.protocol, null, candidate.host, effectivePort(candidate), null, null, null)
            if (left != right) throw ComicDocumentException.Remote("Server returned a page URL from another origin")
        }

        private fun effectivePort(url: URL): Int = if (url.port >= 0) url.port else url.defaultPort

        private suspend fun java.io.InputStream.readBounded(limit: Int): ByteArray {
            val output = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            var total = 0
            while (true) {
                coroutineContext.ensureActive()
                val count = read(buffer)
                if (count < 0) return output.toByteArray()
                total += count
                if (total > limit) throw ComicDocumentException.Remote("Remote manifest is too large")
                output.write(buffer, 0, count)
            }
        }
    }
}
