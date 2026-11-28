package com.sblock.cloudshelf.feature.reader

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * A PDF's server-made extras, cached under files/documents/{sha256}/ so they work offline once seen:
 * the summary (outline, whether there is text), the text layer (search and selection), and the text
 * edition (the reflowable EPUB the text reader opens). Everything is keyed by the PDF's SHA-256, so a
 * changed file never reuses another revision's data. A server without PDF tools answers 503 and the
 * reader simply has no extras.
 */
class PdfDocumentStore(
    context: Context,
    private val serverBaseUrl: () -> String,
    private val token: () -> String?,
) {
    private val root = File(context.filesDir, "documents")

    suspend fun cachedSummary(documentSha256: String): PdfDocumentSummary? = withContext(Dispatchers.IO) {
        val file = file(documentSha256, SUMMARY) ?: return@withContext null
        if (!file.isFile) return@withContext null
        runCatching { PdfDocumentSummary.parse(JSONObject(file.readText())) }.getOrElse { file.delete(); null }
            ?.takeIf { it.documentSha256 == documentSha256.lowercase() }
    }

    /** Fetches the summary, revalidating a cached copy. Returns the fresh one, or null when unchanged or unavailable. */
    suspend fun refreshSummary(itemId: String, documentSha256: String): PdfDocumentSummary? = withContext(Dispatchers.IO) {
        val file = file(documentSha256, SUMMARY) ?: return@withContext null
        val bytes = fetch(itemId, "", file, MAX_SUMMARY_BYTES) ?: return@withContext null
        val summary = PdfDocumentSummary.parse(JSONObject(bytes.toString(Charsets.UTF_8)))
        if (summary.documentSha256 != documentSha256.lowercase()) throw IOException("PDF summary is for another document")
        store(file, bytes)
        summary
    }

    /** The text layer from the cache, or from the server the first time. Null when the PDF has no text or the server is out of reach. */
    suspend fun textLayer(itemId: String, documentSha256: String): PdfTextLayer? = withContext(Dispatchers.IO) {
        val file = file(documentSha256, TEXT) ?: return@withContext null
        textMutex.withLock {
            if (file.isFile) {
                runCatching { PdfTextLayer.parse(JSONObject(file.readText())) }.getOrNull()
                    ?.takeIf { it.documentSha256 == documentSha256.lowercase() }?.let { return@withContext it }
                file.delete()
                File(file.path + ETAG).delete()
            }
            val bytes = runCatching { fetch(itemId, "/text", file, MAX_TEXT_BYTES) }.getOrNull() ?: return@withContext null
            val layer = PdfTextLayer.parse(JSONObject(bytes.toString(Charsets.UTF_8)))
            if (layer.documentSha256 != documentSha256.lowercase()) return@withContext null
            store(file, bytes)
            layer
        }
    }

    fun cachedTextEdition(documentSha256: String): File? = file(documentSha256, EDITION)?.takeIf { it.isFile && it.length() > 0 }

    /**
     * The text edition, downloading it the first time. The server builds it on the first request for a
     * PDF, which can take a little while for a long book. Throws when it cannot be had.
     */
    suspend fun textEdition(itemId: String, documentSha256: String, onProgress: suspend (Long) -> Unit = {}): File = withContext(Dispatchers.IO) {
        val target = file(documentSha256, EDITION) ?: throw IOException("Invalid document revision")
        editionMutex.withLock {
            cachedTextEdition(documentSha256)?.let { return@withContext it }
            val connection = open(itemId, "/text-edition", readTimeoutMillis = 10 * 60_000)
            try {
                when (val status = connection.responseCode) {
                    in 200..299 -> Unit
                    HttpURLConnection.HTTP_NOT_FOUND -> throw IOException("This PDF has no text to reflow.")
                    HttpURLConnection.HTTP_UNAVAILABLE -> throw IOException("The server cannot read PDF text yet.")
                    else -> throw IOException("Text view request failed with HTTP $status")
                }
                target.parentFile?.mkdirs()
                val staged = File(target.path + ".part")
                try {
                    connection.inputStream.use { input ->
                        staged.outputStream().use { output ->
                            val buffer = ByteArray(64 * 1024)
                            var total = 0L
                            while (true) {
                                currentCoroutineContext().ensureActive()
                                val count = input.read(buffer)
                                if (count < 0) break
                                total += count
                                if (total > MAX_EDITION_BYTES) throw IOException("Text edition is too large")
                                output.write(buffer, 0, count)
                                onProgress(total)
                            }
                        }
                    }
                    if (!staged.renameTo(target)) throw IOException("Could not store the text edition")
                    File(target.path + ETAG).writeText(connection.getHeaderField("ETag").orEmpty())
                } finally {
                    staged.delete()
                }
                target
            } finally {
                connection.disconnect()
            }
        }
    }

    /** Drops a cached text edition, for a PDF the server no longer offers as reflowed text. */
    fun removeTextEdition(documentSha256: String) {
        file(documentSha256, EDITION)?.let { it.delete(); File(it.path + ETAG).delete() }
    }

    /** Deletes everything cached for a document revision. */
    fun remove(documentSha256: String) {
        directory(documentSha256)?.deleteRecursively()
    }

    private fun fetch(itemId: String, resource: String, cache: File, limit: Int): ByteArray? {
        val etagFile = File(cache.path + ETAG)
        val connection = open(itemId, resource, readTimeoutMillis = 3 * 60_000)
        if (cache.isFile && etagFile.isFile) etagFile.readText().takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("If-None-Match", it) }
        try {
            return when (val status = connection.responseCode) {
                HttpURLConnection.HTTP_NOT_MODIFIED, HttpURLConnection.HTTP_UNAVAILABLE -> null
                HttpURLConnection.HTTP_NOT_FOUND -> { cache.delete(); etagFile.delete(); null }
                in 200..299 -> connection.inputStream.use { it.readBounded(limit) }.also {
                    pendingEtags[cache.path] = connection.getHeaderField("ETag").orEmpty()
                }
                else -> throw IOException("PDF document request failed with HTTP $status")
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun store(file: File, bytes: ByteArray) {
        file.parentFile?.mkdirs()
        val staged = File(file.path + ".tmp")
        staged.writeBytes(bytes)
        if (!staged.renameTo(file)) throw IOException("Could not store PDF document data")
        File(file.path + ETAG).writeText(pendingEtags.remove(file.path).orEmpty())
    }

    private fun open(itemId: String, resource: String, readTimeoutMillis: Int): HttpURLConnection {
        require(itemId.matches(Regex("[A-Za-z0-9_-]{1,128}")))
        val connection = URL(serverBaseUrl().trimEnd('/') + "/api/v1/items/$itemId/document$resource").openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = readTimeoutMillis
        // Never forward the token through a redirect to another origin.
        connection.instanceFollowRedirects = false
        token()?.takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
        return connection
    }

    private fun directory(documentSha256: String): File? =
        documentSha256.lowercase().takeIf { it.matches(Regex("[0-9a-f]{64}")) }?.let { File(root, it) }

    private fun file(documentSha256: String, name: String): File? = directory(documentSha256)?.let { File(it, name) }

    private fun java.io.InputStream.readBounded(limit: Int): ByteArray {
        val output = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val read = read(buffer)
            if (read < 0) break
            if (output.size() + read > limit) throw IOException("PDF document data exceeds $limit bytes")
            output.write(buffer, 0, read)
        }
        return output.toByteArray()
    }

    companion object {
        private const val SUMMARY = "summary.json"
        private const val TEXT = "text.json"
        private const val EDITION = "text-edition.epub"
        private const val ETAG = ".etag"
        private const val MAX_SUMMARY_BYTES = 4 * 1024 * 1024
        private const val MAX_TEXT_BYTES = 64 * 1024 * 1024
        private const val MAX_EDITION_BYTES = 256L * 1024 * 1024
        private val textMutex = Mutex()
        private val editionMutex = Mutex()
        private val pendingEtags = java.util.concurrent.ConcurrentHashMap<String, String>()
    }
}
