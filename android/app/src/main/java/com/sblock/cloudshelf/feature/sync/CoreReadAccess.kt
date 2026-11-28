package com.sblock.cloudshelf.feature.sync

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import java.io.InputStream

/** RetroArch's own DocumentsProvider exposes the installed cores through SAF.
 * Only a user-selected, read-granted cores tree belonging to the launcher
 * package is accepted. No file copies, root access or core writes are used. */
internal object CoreReadAccess {
    private fun preferences(context: Context) = context.getSharedPreferences("core-read-access", Context.MODE_PRIVATE)
    private fun authority(packageName: String) = "$packageName.documents"
    private fun dataDirectory(context: Context, packageName: String): String {
        val provider = context.packageManager.resolveContentProvider(authority(packageName), 0)
        require(provider?.packageName == packageName) { "This emulator does not expose its own core document provider." }
        return context.packageManager.getApplicationInfo(packageName, 0).dataDir
    }
    fun picker(context: Context, packageName: String): Intent {
        val directory = dataDirectory(context, packageName)
        return Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
            .putExtra(DocumentsContract.EXTRA_INITIAL_URI, DocumentsContract.buildDocumentUri(authority(packageName), "$directory/cores"))
    }
    private fun validateTree(context: Context, packageName: String, tree: Uri): String {
        require(tree.scheme == "content" && tree.authority == authority(packageName) && DocumentsContract.isTreeUri(tree)) { "Choose the cores folder from the selected RetroArch app." }
        val directory = dataDirectory(context, packageName)
        val document = DocumentsContract.getTreeDocumentId(tree)
        require(coreDirectoryMatches(packageName, directory, document)) { "Choose the cores folder itself, not another folder or an exported copy." }
        return document
    }
    fun rememberSelection(context: Context, packageName: String, tree: Uri) {
        validateTree(context, packageName, tree)
        context.contentResolver.takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        require(context.contentResolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission }) { "Read access was not retained. Select the cores folder again." }
        check(preferences(context).edit().putString(packageName, tree.toString()).commit()) { "Core access could not be saved." }
    }
    fun open(context: Context, packageName: String, launchPath: String): InputStream {
        val tree = preferences(context).getString(packageName, null)?.let(Uri::parse)
            ?: error("Choose the RetroArch cores folder for read-only verification under Saves > Advanced on the game's page.")
        val directory = validateTree(context, packageName, tree)
        require(context.contentResolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission }) { "Core read access was revoked. Select the cores folder again." }
        val name = installedCoreName(packageName, dataDirectory(context, packageName), launchPath)
            ?: error("The launch core is not directly inside this emulator's installed cores folder.")
        val document = DocumentsContract.buildDocumentUriUsingTree(tree, "$directory/$name")
        return context.contentResolver.openInputStream(document) ?: error("The installed core cannot be read.")
    }
}

/** RetroArch uses absolute file paths as document IDs. Accept only the exact
 * data directory or Android's legacy /data/data alias for user zero. Do not
 * resolve arbitrary symlinks or accept an ancestor/filename-only match. */
internal fun coreDirectoryMatches(packageName: String, dataDirectory: String, documentId: String): Boolean {
    if (!packageName.matches(Regex("[A-Za-z0-9_]+(?:\\.[A-Za-z0-9_]+)+"))) return false
    val allowed = mutableSetOf("$dataDirectory/cores")
    if (dataDirectory == "/data/user/0/$packageName" || dataDirectory == "/data/data/$packageName") {
        allowed += "/data/user/0/$packageName/cores"
        allowed += "/data/data/$packageName/cores"
    }
    return documentId in allowed
}
internal fun installedCoreName(packageName: String, dataDirectory: String, launchPath: String): String? {
    val name = launchPath.substringAfterLast('/')
    return name.takeIf { it.matches(Regex("[A-Za-z0-9_][A-Za-z0-9_.-]*\\.so")) &&
        coreDirectoryMatches(packageName, dataDirectory, launchPath.substringBeforeLast('/', "")) }
}
