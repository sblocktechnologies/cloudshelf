package com.sblock.cloudshelf.feature.comics.reader.document

import kotlinx.coroutines.CancellationException
import java.io.Closeable
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.zip.CRC32
import java.util.zip.ZipFile

data class CbzLimits(
    val maxEntries: Int = 100_000,
    val maxEntryNameBytes: Int = 4_096,
    val maxTotalEntryNameBytes: Long = 16L * 1024 * 1024,
    val maxPageBytes: Long = 256L * 1024 * 1024,
    val maxCompressionRatio: Long = 1_000,
)

data class CbzEntry(
    val index: Int,
    val name: String,
    val size: Long,
    val compressedSize: Long,
    val crc32: Long,
    val mediaType: String,
)

/** Opens one ZipFile, indexes it once, and materializes pages only to generated filenames. */
class CbzArchive(
    file: File,
    private val limits: CbzLimits = CbzLimits(),
) : Closeable {
    private val zip = try {
        ZipFile(file)
    } catch (error: Exception) {
        throw ComicDocumentException.Corrupt("The CBZ archive could not be opened.", error)
    }

    val entries: List<CbzEntry>

    init {
        try {
            val all = zip.entries().toList()
            if (all.size > limits.maxEntries) corrupt("The CBZ contains too many entries.")
            val seen = HashSet<String>(all.size)
            val pages = mutableListOf<java.util.zip.ZipEntry>()
            var totalNameBytes = 0L
            for (entry in all) {
                if (!seen.add(entry.name)) corrupt("The CBZ contains duplicate entry ${entry.name}.")
                val nameBytes = entry.name.toByteArray(Charsets.UTF_8).size
                if (nameBytes > limits.maxEntryNameBytes) corrupt("A CBZ entry name is too long.")
                totalNameBytes += nameBytes
                if (totalNameBytes > limits.maxTotalEntryNameBytes) corrupt("The CBZ directory metadata is too large.")
                if (entry.isDirectory || mediaType(entry.name) == null) continue
                if (entry.size < 0 || entry.size > limits.maxPageBytes) corrupt("CBZ page ${entry.name} is too large.")
                if (entry.compressedSize > 0 && entry.size / entry.compressedSize > limits.maxCompressionRatio) corrupt("CBZ page ${entry.name} has an unsafe compression ratio.")
                pages += entry
            }
            pages.sortWith(compareBy<java.util.zip.ZipEntry>({ it.name.lowercase(Locale.ROOT) }, { it.name }))
            if (pages.isEmpty()) corrupt("The CBZ contains no supported image pages.")
            entries = pages.mapIndexed { index, entry ->
                CbzEntry(index, entry.name, entry.size, entry.compressedSize, entry.crc, mediaType(entry.name)!!)
            }
        } catch (error: ComicDocumentException.Corrupt) {
            zip.close()
            throw error
        } catch (error: Exception) {
            zip.close()
            throw ComicDocumentException.Corrupt("The CBZ directory is invalid.", error)
        }
    }

    fun materialize(index: Int, store: MaterializedPageStore, isActive: () -> Boolean = { true }): MaterializedFile {
        val page = entries.getOrNull(index) ?: throw IndexOutOfBoundsException("Page $index")
        store.acquire(page)?.let { return it }
        val zipEntry = zip.getEntry(page.name) ?: throw ComicDocumentException.Corrupt("CBZ page ${page.name} disappeared.")
        val temporary = store.temporary(page)
        try {
            val crc = CRC32()
            var written = 0L
            zip.getInputStream(zipEntry).use { input ->
                FileOutputStream(temporary.file).use { output ->
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    while (true) {
                        if (!isActive()) throw CancellationException("CBZ materialization cancelled")
                        val count = input.read(buffer)
                        if (count < 0) break
                        written += count
                        if (written > page.size || written > limits.maxPageBytes) corrupt("CBZ page ${page.name} exceeded its declared size.")
                        output.write(buffer, 0, count)
                        crc.update(buffer, 0, count)
                    }
                    output.fd.sync()
                }
            }
            if (written != page.size || crc.value != page.crc32) corrupt("CBZ page ${page.name} failed CRC validation.")
            return store.publish(page, temporary)
        } catch (error: CancellationException) {
            store.discard(temporary)
            throw error
        } catch (error: ComicDocumentException.Corrupt) {
            store.discard(temporary)
            throw error
        } catch (error: Exception) {
            store.discard(temporary)
            throw ComicDocumentException.Corrupt("CBZ page ${page.name} could not be read.", error)
        }
    }

    override fun close() = zip.close()

    private fun corrupt(message: String): Nothing = throw ComicDocumentException.Corrupt(message)

    companion object {
        fun mediaType(name: String): String? = when (name.substringAfterLast('.', "").lowercase(Locale.ROOT)) {
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            else -> null
        }
    }
}
