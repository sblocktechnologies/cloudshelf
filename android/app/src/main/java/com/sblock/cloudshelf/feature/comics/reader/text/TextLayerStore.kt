package com.sblock.cloudshelf.feature.comics.reader.text

import android.content.Context
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/**
 * Loads a comic's text layer, keyed by the document SHA-256. A cached copy under files/comics/text-layers
 * is used immediately and offline; when the server is reachable a conditional request refreshes it, so
 * regenerated layers replace stale ones without ever blocking the reader.
 */
class TextLayerStore(
    context: Context,
    private val serverBaseUrl: () -> String,
    private val token: () -> String?,
) {
    private val root = File(context.filesDir, "comics/text-layers")

    /** The cached layer for this document, if any. Never touches the network. */
    suspend fun cached(documentSha256: String): TextLayer? = withContext(Dispatchers.IO) {
        val file = layerFile(documentSha256) ?: return@withContext null
        if (!file.isFile) return@withContext null
        runCatching { TextLayer.parse(JSONObject(file.readText())) }.getOrElse { file.delete(); null }
            ?.takeIf { it.documentSha256 == documentSha256.lowercase() }
    }

    /**
     * Fetches the layer from the server, revalidating a cached copy with its ETag. Returns the fresh
     * layer, or null when the server has none (HTTP 404) or the cached copy is still current.
     */
    suspend fun refresh(itemId: String, documentSha256: String): TextLayer? = withContext(Dispatchers.IO) {
        val file = layerFile(documentSha256) ?: return@withContext null
        require(itemId.matches(Regex("[A-Za-z0-9_-]{1,128}")))
        val etagFile = File(file.path + ".etag")
        val url = URL(serverBaseUrl().trimEnd('/') + "/api/v1/items/$itemId/text-layer")
        val connection = url.openConnection() as HttpURLConnection
        connection.connectTimeout = 15_000
        connection.readTimeout = 30_000
        connection.instanceFollowRedirects = false
        connection.setRequestProperty("Accept", "application/json")
        token()?.takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
        if (file.isFile && etagFile.isFile) etagFile.readText().takeIf { it.isNotBlank() }?.let { connection.setRequestProperty("If-None-Match", it) }
        try {
            when (val status = connection.responseCode) {
                HttpURLConnection.HTTP_NOT_MODIFIED -> null
                HttpURLConnection.HTTP_NOT_FOUND -> { file.delete(); etagFile.delete(); null }
                in 200..299 -> {
                    val bytes = connection.inputStream.use { it.readBounded(MAX_BYTES) }
                    val layer = TextLayer.parse(JSONObject(bytes.toString(Charsets.UTF_8)))
                    if (layer.documentSha256 != documentSha256.lowercase()) throw IOException("Text layer is for another document")
                    root.mkdirs()
                    val staged = File(file.path + ".tmp")
                    staged.writeBytes(bytes)
                    if (!staged.renameTo(file)) throw IOException("Could not store text layer")
                    etagFile.writeText(connection.getHeaderField("ETag").orEmpty())
                    layer
                }
                else -> throw IOException("Text layer request failed with HTTP $status")
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun layerFile(documentSha256: String): File? =
        documentSha256.lowercase().takeIf { it.matches(Regex("[0-9a-f]{64}")) }?.let { File(root, "$it.json") }

    private fun java.io.InputStream.readBounded(limit: Int): ByteArray {
        val output = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val read = read(buffer)
            if (read < 0) break
            if (output.size() + read > limit) throw IOException("Text layer exceeds $limit bytes")
            output.write(buffer, 0, read)
        }
        return output.toByteArray()
    }

    companion object {
        const val MAX_BYTES = 16 * 1024 * 1024
    }
}
