package com.sblock.cloudshelf.data.download

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import androidx.documentfile.provider.DocumentFile
import com.sblock.cloudshelf.data.local.MediaFileEntity
import java.io.IOException

class GameStorage(private val context: Context) {
    private val preferences = context.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)

    var treeUri: Uri?
        get() = preferences.getString(KEY_TREE, null)?.let(Uri::parse)
            ?: AppGameFolderProvider.treeUri(context).takeUnless { hasFolderPicker(context) }
        set(value) { preferences.edit().putString(KEY_TREE, value?.toString()).apply() }

    fun persistTree(uri: Uri) {
        context.contentResolver.takePersistableUriPermission(uri, android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION or android.content.Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        treeUri = uri
    }

    fun partial(file: MediaFileEntity): DocumentFile {
        val key = partialKey(file)
        // Always look the partial file up through the storage tree. A DocumentFile made
        // from the saved single-document URI cannot be renamed (renameTo throws
        // UnsupportedOperationException), which left a completed download stuck on
        // "Download failed" at the finalize step on every retry.
        val directory = parent(file)
        val partial = directory.findFile(file.name + PART_SUFFIX)
            ?: directory.createFile("application/octet-stream", file.name + PART_SUFFIX)
            ?: throw IOException("Could not create ${file.name}")
        preferences.edit().putString(key, partial.uri.toString()).apply()
        return partial
    }

    fun finalFile(file: MediaFileEntity): DocumentFile? = parent(file).findFile(file.name)

    fun finish(file: MediaFileEntity, partial: DocumentFile): DocumentFile {
        file.localUri?.takeIf { it != partial.uri.toString() }?.let { oldUri ->
            runCatching { DocumentFile.fromSingleUri(context, Uri.parse(oldUri))?.delete() }
        }
        finalFile(file)?.takeIf { it.uri != partial.uri }?.let { existing ->
            if (!existing.delete()) throw IOException("Could not replace ${file.name}")
        }
        if (!rename(partial, file.name)) throw IOException("Could not finalize ${file.name}")
        val finalized = finalFile(file) ?: throw IOException("Could not find finalized ${file.name}")
        preferences.edit().remove(partialKey(file)).apply()
        return finalized
    }

    private fun rename(document: DocumentFile, name: String): Boolean {
        val renamed = runCatching { document.renameTo(name) }.getOrDefault(false)
        if (renamed) return true
        // Tree-backed document URIs can be renamed directly even when the DocumentFile
        // wrapper does not support it.
        return runCatching { DocumentsContract.renameDocument(context.contentResolver, document.uri, name) != null }
            .getOrDefault(false)
    }

    fun delete(file: MediaFileEntity) {
        file.localUri?.let { runCatching { DocumentFile.fromSingleUri(context, Uri.parse(it))?.delete() } }
        preferences.getString(partialKey(file), null)?.let { savedUri ->
            runCatching { DocumentFile.fromSingleUri(context, Uri.parse(savedUri))?.delete() }
        }
        preferences.edit().remove(partialKey(file)).apply()
        runCatching { parent(file).findFile(file.name)?.delete() }
        runCatching { parent(file).findFile(file.name + PART_SUFFIX)?.delete() }
    }

    fun isReadable(uri: String?): Boolean {
        if (uri.isNullOrBlank()) return false
        return runCatching { context.contentResolver.openInputStream(Uri.parse(uri))?.use { true } ?: false }.getOrDefault(false)
    }

    private fun parent(file: MediaFileEntity): DocumentFile {
        var directory = DocumentFile.fromTreeUri(context, treeUri ?: throw StorageNotConfiguredException())
            ?: throw StorageNotConfiguredException()
        // The folder picker commonly returns the CloudShelf folder itself. Do not create
        // CloudShelf/CloudShelf (n) siblings inside it on every retry.
        if (!directory.name.equals("CloudShelf", ignoreCase = true)) {
            directory = directory.childDirectory("CloudShelf")
        }
        directory = directory.childDirectory("Games")
        val safeParts = file.relativePath.replace('\\', '/').split('/').dropLast(1).filter { it.isNotBlank() && it != "." && it != ".." }
        for (part in safeParts) directory = directory.childDirectory(part.replace(Regex("[\\/:*?\"<>|]"), "_"))
        return directory
    }

    private fun DocumentFile.childDirectory(name: String): DocumentFile = findFile(name)?.takeIf { it.isDirectory }
        ?: createDirectory(name)
        ?: throw IOException("Could not create storage folder $name")

    private fun partialKey(file: MediaFileEntity): String = "game_partial_${file.id}_${file.sha256.lowercase()}"

    companion object {
        private const val KEY_TREE = "game_storage_tree"
        private const val PART_SUFFIX = ".cloudshelf.part"
    }
}

class StorageNotConfiguredException : IOException("Choose a game storage folder first")
