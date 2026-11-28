package com.sblock.cloudshelf.feature.sync

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream

internal data class ContentPart(val role: String, val ordinal: Int, val path: String, val size: Long, val hash: String)

/** Version 1: all launch-package files, including every CUE sibling. UTF-8
 * fields have unsigned 32-bit byte lengths; integers are big-endian. */
internal fun contentIdentity(parts: List<ContentPart>): String {
    require(parts.isNotEmpty() && parts.all { it.size >= 0 && it.hash.matches(Regex("[a-f0-9]{64}")) && safeSaveMapping(it.path) })
    require(parts.map { it.path }.distinct().size == parts.size)
    val bytes = ByteArrayOutputStream()
    DataOutputStream(bytes).use { output ->
        fun field(value: String) { val utf8 = value.toByteArray(Charsets.UTF_8); output.writeInt(utf8.size); output.write(utf8) }
        field("cloudshelf-content-v1")
        parts.sortedWith(compareBy<ContentPart> { it.ordinal }.thenComparator { a, b ->
            // Match Go's UTF-8 byte order, not Java's UTF-16 code-unit order.
            val left = a.path.toByteArray(Charsets.UTF_8); val right = b.path.toByteArray(Charsets.UTF_8)
            val differing = (0 until minOf(left.size, right.size)).firstOrNull { left[it] != right[it] }
            if (differing == null) left.size.compareTo(right.size) else (left[differing].toInt() and 255).compareTo(right[differing].toInt() and 255)
        }).forEach { part ->
            field(part.role); output.writeInt(part.ordinal); field(part.path); output.writeLong(part.size); field(part.hash)
        }
    }
    return sha256(bytes.toByteArray())
}

internal data class SaveCompatibility(val platform: String, val disc: String, val packageName: String, val packageVersion: String, val core: String, val coreVersion: String, val coreBuild: String, val architecture: String) {
    fun json() = org.json.JSONObject().put("platform", platform).put("disc", disc).put("package", packageName).put("packageVersion", packageVersion)
        .put("core", core).put("coreVersion", coreVersion).put("coreBuild", coreBuild).put("architecture", architecture)
    companion object {
        fun parse(value: org.json.JSONObject) = SaveCompatibility(value.getString("platform"), value.getString("disc"), value.getString("package"), value.getString("packageVersion"),
            value.getString("core"), value.getString("coreVersion"), value.getString("coreBuild"), value.getString("architecture"))
    }

    /** The exact same, fully known emulator: package, core binary (`coreVersion` is its SHA-256)
     * and architecture. `coreBuild` is left out: it now carries the libretro version label, and
     * older records repeat the core hash there, which `coreVersion` already pins. */
    fun verifiedFor(other: SaveCompatibility): Boolean = exactFields() == other.exactFields() && exactFields().all(::knownSaveMetadata)
    private fun exactFields() = listOf(platform, disc, packageName, packageVersion, core, coreVersion, architecture)

    /** The core without its platform suffix: `mgba_libretro_android.so` and `mgba_libretro.dylib` are both `mgba`. */
    val coreName: String? get() = normalizedCoreName(core)

    /** The libretro version label recorded in `coreBuild`, or null when unknown. */
    val versionLabel: String? get() = coreBuild.takeIf { it.startsWith(LIBRETRO_VERSION_PREFIX) && it.length > LIBRETRO_VERSION_PREFIX.length }

    /** Same platform, core and core version on any device or operating system. */
    fun sameCoreRelease(other: SaveCompatibility): Boolean = platform.equals(other.platform, ignoreCase = true) &&
        coreName != null && coreName == other.coreName && versionLabel != null && versionLabel == other.versionLabel

    /** Save states depend on the emulator, so one restores only into the exact same build or the
     * same core and version. Battery, memory card and clock files restore from any device. */
    fun stateRestorableInto(local: SaveCompatibility): Boolean = verifiedFor(local) || sameCoreRelease(local)
}

internal fun knownSaveMetadata(value: String): Boolean = value.isNotBlank() && value.lowercase(java.util.Locale.ROOT) !in setOf("unknown", "unverified-import", "null")

internal fun normalizedCoreName(core: String): String? {
    val name = core.substringAfterLast('/').lowercase(java.util.Locale.ROOT)
    if (!knownSaveMetadata(name)) return null
    val stem = listOf("_libretro_android.so", "_libretro.dylib", "_libretro.so", "_libretro.dll", ".so", ".dylib", ".dll").firstOrNull(name::endsWith)?.let { name.removeSuffix(it) } ?: name
    return stem.takeIf { it.isNotEmpty() }
}

internal const val LIBRETRO_VERSION_PREFIX = "libretro-versions:"
private const val LIBRETRO_VERSION_HASH_PREFIX = "libretro-versions:sha256-"
private val versionString = Regex("v?(0|[1-9][0-9]*)\\.[0-9]+([.+-][0-9A-Za-z]+)*")

/**
 * A core's version label for cross-device comparison: every version-like printable string in the
 * binary (runs of 4 to 64 bytes in 0x21..0x7E), sorted by byte value and joined with commas. Builds
 * of the same core source give the same label on Android and macOS (mGBA: `0.11-212-7a12d6d`,
 * Snes9x: `1.63,44.1`); a different version changes it. A long label is replaced by its SHA-256.
 * The Mac app computes the same label from its `.dylib`.
 */
internal fun libretroVersionLabel(binary: ByteArray): String {
    val found = sortedSetOf<String>()
    var start = -1
    for (index in 0..binary.size) {
        val printable = index < binary.size && (binary[index].toInt() and 255) in 0x21..0x7e
        if (printable) { if (start < 0) start = index; continue }
        if (start >= 0) {
            val length = index - start
            if (length in 4..64) {
                val text = String(binary, start, length, Charsets.US_ASCII)
                if (versionString.matches(text)) found += text
            }
            start = -1
        }
    }
    if (found.isEmpty()) return "unknown"
    val joined = found.joinToString(",")
    return if (LIBRETRO_VERSION_PREFIX.length + joined.length <= 200) LIBRETRO_VERSION_PREFIX + joined
    else LIBRETRO_VERSION_HASH_PREFIX + sha256(joined.toByteArray(Charsets.US_ASCII))
}
