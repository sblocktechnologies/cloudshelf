package com.sblock.cloudshelf.feature.sync

import android.content.Context
import android.content.Intent
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import java.io.File
import java.security.MessageDigest

/** Hash the exact launch core through the selected emulator's read-granted
 * DocumentsProvider. Missing/revoked access stays unknown. Never substitute
 * an exported copy, version label or a root/ADB runtime dependency. */
internal fun installedCoreIdentity(context: Context, item: MediaItem, intent: Intent): SaveCompatibility {
    val game = item.details as MediaDetails.Game
    val packageName = intent.component?.packageName ?: "unknown"
    val path = intent.getStringExtra("LIBRETRO")
    val disc = item.files.firstOrNull { it.id == game.contentFileId }?.relativePath ?: "unknown"
    val unknown = SaveCompatibility(game.platformId, disc, packageName, "unknown", path?.substringAfterLast('/') ?: "unknown", "unknown", "unknown", "unknown")
    return try {
        val info = context.packageManager.getPackageInfo(packageName, 0)
        val app = info.applicationInfo ?: return unknown
        val corePath = path ?: return unknown
        if (installedCoreName(packageName, app.dataDir, corePath) == null) return unknown
        val binary = CoreReadAccess.open(context, packageName, corePath).verifiedBytes(64L shl 20)
        val architecture = elfArchitecture(binary) ?: return unknown
        val hash = sha256(binary)
        val apks = (listOf(app.sourceDir) + app.splitSourceDirs.orEmpty()).map(::File).sortedBy { it.name }
        val parts = apks.mapIndexed { index, apk ->
            val digest = MessageDigest.getInstance("SHA-256"); var size = 0L
            apk.inputStream().use { input ->
                val buffer = ByteArray(65536)
                while (true) { val count = input.read(buffer); if (count < 0) break; size += count; check(size <= 512L shl 20); digest.update(buffer, 0, count) }
            }
            ContentPart("apk", index, apk.name, size, digest.digest().joinToString("") { "%02x".format(it) })
        }
        // Recheck the core after hashing the APK set. Version labels are exact
        // content-addressed identities, not a guessed human version number.
        check(sha256(CoreReadAccess.open(context, packageName, corePath).verifiedBytes(64L shl 20)) == hash)
        val current = context.packageManager.getPackageInfo(packageName, 0)
        check(androidx.core.content.pm.PackageInfoCompat.getLongVersionCode(current) == androidx.core.content.pm.PackageInfoCompat.getLongVersionCode(info) && current.applicationInfo?.sourceDir == app.sourceDir &&
            current.applicationInfo?.splitSourceDirs.orEmpty().toList() == app.splitSourceDirs.orEmpty().toList())
        // coreBuild carries the cross-platform libretro version label; coreVersion pins the exact binary.
        unknown.copy(packageVersion = "apk-set-sha256:${contentIdentity(parts)}", coreVersion = "binary-sha256:$hash", coreBuild = libretroVersionLabel(binary), architecture = architecture)
    } catch (_: Exception) { unknown }
}

internal fun elfArchitecture(bytes: ByteArray): String? {
    if (bytes.size < 64 || !bytes.take(4).toByteArray().contentEquals(byteArrayOf(0x7f, 69, 76, 70)) || bytes[5] != 1.toByte() || bytes[6] != 1.toByte()) return null
    fun word(offset: Int) = (bytes[offset].toInt() and 255) or ((bytes[offset + 1].toInt() and 255) shl 8)
    if (word(16) != 3) return null // ET_DYN, little-endian Android shared library.
    return when (word(18) to bytes[4].toInt()) {
        183 to 2 -> "arm64-v8a"
        40 to 1 -> "armeabi-v7a"
        62 to 2 -> "x86_64"
        3 to 1 -> "x86"
        else -> null
    }
}
