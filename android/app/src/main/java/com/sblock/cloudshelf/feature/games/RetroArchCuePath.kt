package com.sblock.cloudshelf.feature.games

import android.Manifest
import android.app.AppOpsManager
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract

/** PCSX-ReARMed truncates RetroArch's expanded SAF path at 255 bytes. Keep the CUE
 * and its relative siblings, using a local path only for the primary storage provider. */
internal fun retroArchCuePath(primaryName: String, uri: Uri): String? {
    if (!primaryName.endsWith(".cue", ignoreCase = true)) return null
    if (uri.scheme != "content" || uri.authority != "com.android.externalstorage.documents") return null
    if (uri.query != null || uri.fragment != null) return null
    val segments = uri.pathSegments
    if (!(segments.size == 2 && segments[0] == "document" ||
            segments.size == 4 && segments[0] == "tree" && segments[2] == "document")) return null
    val documentId = runCatching { DocumentsContract.getDocumentId(uri) }.getOrNull() ?: return null
    if (segments.size == 4) {
        val treeId = segments[1]
        if (!treeId.startsWith("primary:")) return null
        if (treeId != "primary:" && !documentId.startsWith("$treeId/")) return null
    }
    return primaryStorageCuePath(documentId, primaryName, Environment.getExternalStorageDirectory().absolutePath)
}

internal fun primaryStorageCuePath(documentId: String, primaryName: String, storageRoot: String): String? {
    if (!documentId.startsWith("primary:")) return null
    val relative = documentId.removePrefix("primary:")
    val parts = relative.split('/')
    if (parts.any { it.isEmpty() || it == "." || it == ".." || '\\' in it || it.any(Char::isISOControl) }) return null
    if (parts.last() != primaryName || !primaryName.endsWith(".cue", ignoreCase = true)) return null
    val path = "${storageRoot.trimEnd('/')}/$relative"
    check(path.toByteArray(Charsets.UTF_8).size < 256) {
        "The CUE path is too long for this RetroArch core. Choose a shorter game storage folder and download this game there."
    }
    return path
}

internal fun retroArchCanReadSharedStorage(context: Context, packageName: String): Boolean = try {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        val uid = context.packageManager.getApplicationInfo(packageName, 0).uid
        context.getSystemService(AppOpsManager::class.java)
            .unsafeCheckOpNoThrow("android:manage_external_storage", uid, packageName) == AppOpsManager.MODE_ALLOWED
    } else {
        context.packageManager.checkPermission(Manifest.permission.READ_EXTERNAL_STORAGE, packageName) == PackageManager.PERMISSION_GRANTED
    }
} catch (_: Exception) {
    false
}
