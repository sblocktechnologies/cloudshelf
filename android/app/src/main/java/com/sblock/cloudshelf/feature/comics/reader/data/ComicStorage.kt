package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.Context
import android.net.Uri
import android.os.StatFs
import com.sblock.cloudshelf.data.local.MediaFileEntity
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.Locale

enum class ComicFileFormat(val suffix: String) { CBZ("cbz"), PDF("pdf") }

/** App-private storage for complete verified comic editions and resumable partials. */
class ComicStorage(private val context: Context) {
    private val root = File(context.filesDir, "comics").also { it.mkdirs() }

    fun format(file: MediaFileEntity): ComicFileFormat? = when {
        file.mediaType.equals("application/vnd.comicbook+zip", true) -> ComicFileFormat.CBZ
        file.mediaType.equals("application/pdf", true) -> ComicFileFormat.PDF
        file.mediaType.equals("application/octet-stream", true) && file.name.endsWith(".cbz", true) -> ComicFileFormat.CBZ
        file.mediaType.equals("application/octet-stream", true) && file.name.endsWith(".pdf", true) -> ComicFileFormat.PDF
        else -> null
    }

    fun finalFile(itemId: String, file: MediaFileEntity): File {
        val format = format(file) ?: throw IOException("Unsupported comic format")
        return File(root, "${safeItemId(itemId)}-${safeSha(file.sha256)}.${format.suffix}")
    }

    fun partialFile(itemId: String, file: MediaFileEntity): File = File(finalFile(itemId, file).path + ".part")

    fun verifiedPublishedFile(file: MediaFileEntity): File? {
        val uri = file.localUri?.let(Uri::parse) ?: return null
        val candidate = if (uri.scheme == "file") uri.path?.let(::File) else null
        return candidate?.takeIf { verify(it, file) }
    }

    fun verifiedLegacyFile(itemId: String, file: MediaFileEntity): File? {
        if (format(file) != ComicFileFormat.CBZ) return null
        val directory = File(context.filesDir, "books")
        val archive = File(directory, "${safeItemId(itemId)}.cbz")
        val checksum = File(directory, "${safeItemId(itemId)}.sha256")
        if (!archive.isFile || archive.length() != file.size || !checksum.isFile) return null
        val sidecar = runCatching { checksum.readText().trim() }.getOrNull() ?: return null
        return archive.takeIf { sidecar.equals(file.sha256, true) }
    }

    fun verify(candidate: File, expected: MediaFileEntity): Boolean = candidate.isFile &&
        candidate.length() == expected.size && sha256(candidate).equals(expected.sha256, true)

    fun requireSpace(expectedAdditionalBytes: Long) {
        if (expectedAdditionalBytes <= 0) return
        val available = StatFs(root.path).availableBytes
        if (available < expectedAdditionalBytes) throw LowComicStorageException()
    }

    /** Publishes bytes already size/hash-verified by the cooperative download engine. */
    fun publishVerified(itemId: String, file: MediaFileEntity, partial: File): File {
        if (!partial.isFile || partial.length() != file.size) throw IOException("Downloaded file size changed before publication")
        val destination = finalFile(itemId, file)
        destination.parentFile?.mkdirs()
        runCatching {
            Files.move(partial.toPath(), destination.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        }.getOrElse {
            if (!partial.renameTo(destination)) throw IOException("Could not publish downloaded comic", it)
        }
        return destination
    }

    fun remove(itemId: String, file: MediaFileEntity) {
        val itemPattern = Regex("^${Regex.escape(safeItemId(itemId))}-[0-9a-fA-F]{64}\\.(cbz|pdf)(\\.part)?$")
        root.listFiles()?.filter { itemPattern.matches(it.name) }?.forEach { it.delete() }
        val legacy = verifiedLegacyFile(itemId, file)
        legacy?.delete()
        if (legacy != null) File(context.filesDir, "books/${safeItemId(itemId)}.sha256").delete()
        val published = file.localUri?.let(Uri::parse)?.takeIf { it.scheme == "file" }?.path?.let(::File)
        if (published != null && isInsideRoot(published) && itemPattern.matches(published.name)) published.delete()
    }

    /** Deletes obsolete complete revisions while retaining active files and resumable partials. */
    fun cleanupOrphans(currentFiles: List<MediaFileEntity>) {
        val active = currentFiles.mapNotNull { file ->
            val itemId = runCatching { safeItemId(file.itemId) }.getOrNull() ?: return@mapNotNull null
            runCatching { finalFile(itemId, file).name }.getOrNull()
        }.toSet()
        val completePattern = Regex("^[A-Za-z0-9_-]{1,128}-[0-9a-fA-F]{64}\\.(cbz|pdf)$")
        root.listFiles()?.filter { completePattern.matches(it.name) && it.name !in active }?.forEach { it.delete() }
    }

    private fun isInsideRoot(file: File): Boolean = runCatching {
        file.canonicalPath.startsWith(root.canonicalPath + File.separator)
    }.getOrDefault(false)

    companion object {
        fun sha256(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            FileInputStream(file).buffered().use { input ->
                val buffer = ByteArray(1024 * 1024)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    digest.update(buffer, 0, count)
                }
            }
            return digest.digest().joinToString("") { String.format(Locale.ROOT, "%02x", it.toInt() and 0xff) }
        }

        private fun safeItemId(itemId: String): String {
            require(itemId.matches(Regex("[A-Za-z0-9_-]{1,128}"))) { "Invalid comic ID" }
            return itemId
        }

        private fun safeSha(value: String): String {
            require(value.matches(Regex("[0-9a-fA-F]{64}"))) { "Invalid comic revision" }
            return value.lowercase(Locale.ROOT)
        }
    }
}

class LowComicStorageException : IOException("Not enough storage to download this comic")
