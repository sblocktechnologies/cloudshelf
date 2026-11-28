package com.sblock.cloudshelf.feature.sync

import com.sblock.cloudshelf.core.model.MediaFile
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.nio.file.Paths
import java.security.MessageDigest

/** Recreate the identity of package metadata that the download pipeline already
 * verified. This is safe for the launch hot path after binding performed a full
 * byte verification, and avoids rereading a large ROM before every launch. */
internal fun declaredGamePackage(files: List<MediaFile>): String = contentIdentity(files.map { file ->
    require(file.order >= 0 && file.role.isNotBlank() && file.sha256.matches(Regex("[A-Fa-f0-9]{64}")))
    ContentPart(file.role, file.order, file.relativePath, file.size, file.sha256.lowercase(java.util.Locale.ROOT))
})

/** Re-read every declared payload. A descriptor alone never identifies a CUE
 * set. Check its references too, so an incomplete catalog snapshot fails closed. */
internal suspend fun verifiedGamePackage(files: List<MediaFile>, read: (MediaFile) -> InputStream?): String {
    require(files.isNotEmpty())
    require(files.map { it.relativePath }.distinct().size == files.size)
    val paths = files.map { it.relativePath }.toSet()
    val parts = files.map { file ->
        currentCoroutineContext().ensureActive()
        require(safeSaveMapping(file.relativePath) && file.size >= 0 && file.order >= 0 && file.role.isNotBlank())
        val cue = if (file.relativePath.endsWith(".cue", true) || file.name.endsWith(".cue", true)) ByteArrayOutputStream().also {
            require(file.size <= 1L shl 20) { "The CUE descriptor is too large to verify safely." }
        } else null
        val digest = MessageDigest.getInstance("SHA-256"); var size = 0L
        read(file)?.use { input ->
            val buffer = ByteArray(65536)
            while (true) {
                currentCoroutineContext().ensureActive()
                val count = input.read(buffer); if (count < 0) break
                size += count; check(size <= file.size) { "A downloaded game file changed size." }
                digest.update(buffer, 0, count); cue?.write(buffer, 0, count)
            }
        } ?: error("A downloaded game file is unavailable.")
        val hash = digest.digest().joinToString("") { "%02x".format(it) }
        check(size == file.size && hash == file.sha256.lowercase()) { "A downloaded game file changed. No save was captured." }
        cue?.let { bytes ->
            val lines = bytes.toString("UTF-8").removePrefix("\uFEFF").lines().filter { Regex("^\\s*FILE(?:\\s|$)", RegexOption.IGNORE_CASE).containsMatchIn(it) }
            require(lines.isNotEmpty()) { "The CUE has no verified payload references." }
            val references = lines.map { line ->
                val match = Regex("^\\s*FILE\\s+\"([^\"]+)\"", RegexOption.IGNORE_CASE).find(line)
                    ?: error("An unsupported CUE reference needs review before save capture.")
                val name = match.groupValues[1].replace('\\', '/')
                val clean = Paths.get(name).normalize().toString()
                require(!name.startsWith('/') && clean != ".." && !clean.startsWith("../") && safeSaveMapping(clean)) { "The CUE has an unsafe payload reference." }
                val parent = file.relativePath.substringBeforeLast('/', "")
                val path = if (parent.isEmpty()) clean else "$parent/$clean"
                require(path in paths && !path.endsWith(".cue", true)) { "The complete CUE package is not downloaded ($path is missing)." }
                path
            }
            require(references.distinct().size == references.size) { "The CUE has duplicate payload references." }
        }
        ContentPart(file.role, file.order, file.relativePath, size, hash)
    }
    return contentIdentity(parts)
}
