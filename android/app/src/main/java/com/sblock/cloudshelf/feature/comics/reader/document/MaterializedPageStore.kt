package com.sblock.cloudshelf.feature.comics.reader.document

import java.io.File
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.zip.CRC32

class MaterializedFile internal constructor(val file: File, private val release: () -> Unit) : AutoCloseable {
    private var closed = false
    @Synchronized override fun close() {
        if (!closed) { closed = true; release() }
    }
}

class TemporaryPage internal constructor(val file: File, internal val release: () -> Unit)

class MaterializedPageStore(
    root: File,
    revisionSha256: String,
    private val maxBytes: Long = 512L * 1024 * 1024,
) {
    private val cacheRoot = root.canonicalFile
    private val coordinator: Coordinator
    private val directory: File

    init {
        require(revisionSha256.matches(Regex("(?i)[0-9a-f]{64}"))) { "Invalid document revision" }
        require(maxBytes > 0) { "Page cache budget must be positive" }
        if (!cacheRoot.isDirectory && !cacheRoot.mkdirs()) error("Could not create reader cache root")
        coordinator = coordinator(cacheRoot, maxBytes)
        directory = File(cacheRoot, revisionSha256.lowercase()).also {
            if (!it.isDirectory && !it.mkdirs()) error("Could not create reader page cache")
        }
        coordinator.prune()
    }

    fun acquire(page: CbzEntry): MaterializedFile? {
        val target = target(page)
        if (!coordinator.pinIfExpectedSize(target, page.size)) return null
        if (!hasExpectedCrc(target, page.crc32)) {
            coordinator.release(target)
            coordinator.delete(target)
            return null
        }
        target.setLastModified(System.currentTimeMillis())
        return MaterializedFile(target) { coordinator.release(target) }
    }

    fun temporary(page: CbzEntry): TemporaryPage {
        val file = coordinator.createTemporary(directory, "page-${page.index}-", page.size)
        return TemporaryPage(file) { coordinator.release(file) }
    }

    fun publish(page: CbzEntry, temporary: TemporaryPage): MaterializedFile {
        require(temporary.file.length() == page.size && hasExpectedCrc(temporary.file, page.crc32)) { "Materialized page failed validation" }
        val target = target(page)
        coordinator.replaceOrKeepPinned(temporary.file, target)
        temporary.release()
        coordinator.pin(target)
        target.setLastModified(System.currentTimeMillis())
        coordinator.prune()
        return MaterializedFile(target) { coordinator.release(target) }
    }

    /** A cached screen-sized JPEG from the server's maxEdge option, sharing this store's budget and pins. */
    fun acquireDerived(index: Int, edge: Int): MaterializedFile? {
        val target = derivedTarget(index, edge)
        if (!coordinator.pinIfNonEmpty(target)) return null
        if (!isJpeg(target)) {
            coordinator.release(target)
            coordinator.delete(target)
            return null
        }
        target.setLastModified(System.currentTimeMillis())
        return MaterializedFile(target) { coordinator.release(target) }
    }

    fun temporaryDerived(index: Int, reservedBytes: Long): TemporaryPage {
        val file = coordinator.createTemporary(directory, "derived-$index-", reservedBytes)
        return TemporaryPage(file) { coordinator.release(file) }
    }

    fun publishDerived(index: Int, edge: Int, temporary: TemporaryPage): MaterializedFile {
        require(temporary.file.length() > 0 && isJpeg(temporary.file)) { "Screen-sized page is not a JPEG" }
        val target = derivedTarget(index, edge)
        coordinator.replaceOrKeepPinned(temporary.file, target)
        temporary.release()
        coordinator.pin(target)
        target.setLastModified(System.currentTimeMillis())
        coordinator.prune()
        return MaterializedFile(target) { coordinator.release(target) }
    }

    fun discard(temporary: TemporaryPage) {
        temporary.file.delete()
        temporary.release()
    }

    fun prune() = coordinator.prune()

    private fun target(page: CbzEntry): File = File(directory, "%06d-%08x.page".format(page.index, page.crc32))

    private fun derivedTarget(index: Int, edge: Int): File = File(directory, "%06d-e%d.jpg".format(index, edge))

    private fun isJpeg(file: File): Boolean = runCatching {
        file.inputStream().use { it.read() == 0xFF && it.read() == 0xD8 }
    }.getOrDefault(false)

    private fun hasExpectedCrc(file: File, expected: Long): Boolean = runCatching {
        val crc = CRC32()
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                crc.update(buffer, 0, count)
            }
        }
        crc.value == expected
    }.getOrDefault(false)

    private class Coordinator(private val root: File, private val maxBytes: Long) {
        private val pins = mutableMapOf<String, Int>()
        private val reservations = mutableMapOf<String, Long>()

        @Synchronized fun pinIfExpectedSize(file: File, size: Long): Boolean {
            if (!file.isFile || file.length() != size) return false
            pinLocked(file)
            return true
        }

        @Synchronized fun pin(file: File) = pinLocked(file)

        @Synchronized fun pinIfNonEmpty(file: File): Boolean {
            if (!file.isFile || file.length() == 0L) return false
            pinLocked(file)
            return true
        }

        @Synchronized fun createTemporary(directory: File, prefix: String, reservedBytes: Long): File {
            pruneLocked((maxBytes - reservedBytes).coerceAtLeast(0))
            return File.createTempFile(prefix, ".part", directory).also {
                pinLocked(it)
                reservations[it.canonicalPath] = reservedBytes
            }
        }

        @Synchronized fun release(file: File) {
            val key = file.canonicalPath
            val count = pins[key] ?: return
            if (count <= 1) {
                pins.remove(key)
                reservations.remove(key)
            } else pins[key] = count - 1
        }

        @Synchronized fun prune() = pruneLocked(maxBytes)

        @Synchronized fun delete(file: File) {
            if (!isPinned(file)) file.delete()
        }

        @Synchronized fun replaceOrKeepPinned(source: File, target: File) {
            if (target.isFile && isPinned(target)) {
                if (!source.delete()) error("Could not discard duplicate materialized page")
                return
            }
            try {
                Files.move(source.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            } catch (_: AtomicMoveNotSupportedException) {
                Files.move(source.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
        }

        private fun pruneLocked(targetBytes: Long) {
            val files = allFiles().sortedBy { it.lastModified() }
            var total = files.sumOf { maxOf(it.length(), reservations[it.canonicalPath] ?: 0) }
            for (file in files) {
                if (total <= targetBytes) break
                if (isPinned(file)) continue
                val size = maxOf(file.length(), reservations[file.canonicalPath] ?: 0)
                if (file.delete()) total -= size
            }
        }

        private fun allFiles(): List<File> = root.listFiles()?.flatMap { revision -> revision.listFiles()?.toList().orEmpty() }
            ?.filter(File::isFile).orEmpty()

        private fun pinLocked(file: File) {
            val key = file.canonicalPath
            pins[key] = (pins[key] ?: 0) + 1
        }

        private fun isPinned(file: File): Boolean = pins.containsKey(file.canonicalPath)
    }

    companion object {
        private val coordinators = mutableMapOf<String, Coordinator>()
        @Synchronized private fun coordinator(root: File, maxBytes: Long): Coordinator =
            coordinators.getOrPut(root.canonicalPath) { Coordinator(root, maxBytes) }
    }
}
