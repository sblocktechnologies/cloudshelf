package com.sblock.cloudshelf.feature.books

import android.net.Uri
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.MediaFile
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

/** Download once into private persistent storage; publish only a verified complete EPUB. */
internal class BookStorage(private val app: CloudShelfApplication) {
    suspend fun open(file: MediaFile, onProgress: suspend (Long) -> Unit = {}): File = mutex.withLock {
        withContext(Dispatchers.IO) {
            require(file.sha256.matches(Regex("[a-fA-F0-9]{64}"))) { "Book checksum is unavailable" }
            require(file.size in 1..MAX_BOOK_BYTES) { "EPUB exceeds the 256 MB reader limit" }
            val directory = File(app.filesDir, "epubs").apply { mkdirs() }
            val target = File(directory, "${file.sha256.lowercase()}.epub")
            val targetUri = Uri.fromFile(target).toString()
            // A published app-private copy was verified before Room received its URI.
            // Avoid hashing the complete EPUB again on every reader launch.
            if (file.localUri == targetUri && target.isFile && target.length() == file.size) return@withContext target
            if (target.isFile && target.length() == file.size && sha256(target).equals(file.sha256, true)) return@withContext target
            val authorization = app.playbackAuthorization(file.contentUrl)
                ?: error("Book URL does not match the configured authenticated server")
            val request = Request.Builder().url(file.contentUrl).header("Authorization", authorization).build()
            val partial = File(directory, "${file.sha256.lowercase()}.part")
            try {
                client.newCall(request).execute().use { response ->
                    check(response.isSuccessful) { "Book download failed (HTTP ${response.code})" }
                    val body = response.body ?: error("Empty book response")
                    body.byteStream().use { input ->
                        partial.outputStream().use { output ->
                            val buffer = ByteArray(64 * 1024)
                            var total = 0L
                            while (true) {
                                currentCoroutineContext().ensureActive()
                                val count = input.read(buffer)
                                if (count < 0) break
                                total += count
                                check(total <= file.size) { "Book download is larger than its catalog size" }
                                output.write(buffer, 0, count)
                                onProgress(total)
                            }
                            check(total == file.size) { "Book download is incomplete" }
                        }
                    }
                }
                check(sha256(partial).equals(file.sha256, true)) { "Book checksum did not match; please retry" }
                EpubArchive(partial).use { /* Validate before publishing the offline copy. */ }
                if (target.exists()) check(target.delete()) { "Could not replace the previous book copy" }
                check(partial.renameTo(target)) { "Could not save the verified book" }
                target
            } finally {
                partial.delete()
            }
        }
    }

    suspend fun remove(file: MediaFile) = mutex.withLock {
        withContext(Dispatchers.IO) {
            if (!file.sha256.matches(Regex("[a-fA-F0-9]{64}"))) return@withContext
            val directory = File(app.filesDir, "epubs")
            File(directory, "${file.sha256.lowercase()}.epub").delete()
            File(directory, "${file.sha256.lowercase()}.part").delete()
        }
    }

    companion object {
        private const val MAX_BOOK_BYTES = 256L * 1024 * 1024
        private val mutex = Mutex()
        // Never forward credentials through redirects to another origin.
        private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .connectTimeout(20, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS).callTimeout(5, TimeUnit.MINUTES).build()
    }
}

internal fun sha256(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    file.inputStream().use { input ->
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(buffer)
            if (n < 0) break
            digest.update(buffer, 0, n)
        }
    }
    return digest.digest().joinToString("") { "%02x".format(it) }
}
