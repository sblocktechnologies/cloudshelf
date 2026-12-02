package com.sblock.cloudshelf.data.download

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.DocumentsProvider
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileNotFoundException

/** Whether Android can show a folder picker. Google TV answers the request with
 * an empty stub, so a picker there would only say no app can do it. */
internal fun hasFolderPicker(context: Context): Boolean =
    context.packageManager.queryIntentActivities(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), PackageManager.MATCH_DEFAULT_ONLY)
        .any { !it.activityInfo.packageName.endsWith("packagestubs") }

/** The folder CloudShelf uses for games when there is no picker: its own storage,
 * served as a document tree so downloads and launches take the same path as a
 * picked folder. It lists no roots, so it never shows up in other apps' pickers. */
class AppGameFolderProvider : DocumentsProvider() {
    private val base: File get() = File(requireNotNull(context).filesDir, "game-folder").apply { mkdirs() }

    override fun onCreate() = true

    override fun queryRoots(projection: Array<String>?): Cursor = MatrixCursor(projection ?: arrayOf(DocumentsContract.Root.COLUMN_ROOT_ID))

    override fun queryDocument(documentId: String, projection: Array<String>?): Cursor =
        MatrixCursor(projection ?: DOCUMENT_COLUMNS).apply { addFile(documentId, fileFor(documentId)) }

    override fun queryChildDocuments(parentDocumentId: String, projection: Array<String>?, sortOrder: String?): Cursor =
        MatrixCursor(projection ?: DOCUMENT_COLUMNS).apply {
            fileFor(parentDocumentId).listFiles().orEmpty().forEach { addFile("$parentDocumentId/${it.name}", it) }
        }

    override fun openDocument(documentId: String, mode: String, signal: CancellationSignal?): ParcelFileDescriptor =
        ParcelFileDescriptor.open(fileFor(documentId), ParcelFileDescriptor.parseMode(mode))

    override fun createDocument(parentDocumentId: String, mimeType: String, displayName: String): String {
        val name = safeName(displayName)
        val file = File(fileFor(parentDocumentId), name)
        val created = if (mimeType == Document.MIME_TYPE_DIR) file.mkdir() else file.createNewFile()
        if (!created) throw FileNotFoundException("Could not create $name")
        return "$parentDocumentId/$name"
    }

    override fun renameDocument(documentId: String, displayName: String): String {
        val file = fileFor(documentId)
        val name = safeName(displayName)
        if (!file.renameTo(File(file.parentFile, name))) throw FileNotFoundException("Could not rename to $name")
        return documentId.substringBeforeLast('/') + "/" + name
    }

    override fun deleteDocument(documentId: String) {
        if (documentId == ROOT || !fileFor(documentId).deleteRecursively()) throw FileNotFoundException("Could not delete $documentId")
    }

    override fun isChildDocument(parentDocumentId: String, documentId: String) = documentId.startsWith("$parentDocumentId/")

    override fun getDocumentType(documentId: String): String = mimeType(fileFor(documentId))

    private fun fileFor(documentId: String): File {
        if (documentId != ROOT && !documentId.startsWith("$ROOT/")) throw FileNotFoundException(documentId)
        val file = File(base, documentId.removePrefix(ROOT).trimStart('/')).canonicalFile
        if (file != base.canonicalFile && !file.path.startsWith(base.canonicalPath + "/")) throw FileNotFoundException(documentId)
        return file
    }

    private fun MatrixCursor.addFile(documentId: String, file: File) {
        if (!file.exists()) throw FileNotFoundException(documentId)
        newRow().add(Document.COLUMN_DOCUMENT_ID, documentId)
            // GameStorage puts games directly in a folder named CloudShelf.
            .add(Document.COLUMN_DISPLAY_NAME, if (documentId == ROOT) "CloudShelf" else file.name)
            .add(Document.COLUMN_MIME_TYPE, mimeType(file))
            .add(Document.COLUMN_SIZE, file.length())
            .add(Document.COLUMN_LAST_MODIFIED, file.lastModified())
            .add(Document.COLUMN_FLAGS, Document.FLAG_SUPPORTS_WRITE or Document.FLAG_SUPPORTS_DELETE or Document.FLAG_SUPPORTS_RENAME or
                if (file.isDirectory) Document.FLAG_DIR_SUPPORTS_CREATE else 0)
    }

    private fun mimeType(file: File): String = if (file.isDirectory) Document.MIME_TYPE_DIR
        else MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"

    private fun safeName(name: String): String = name.replace(Regex("[/\\\\]"), "_").takeIf { it.isNotBlank() && it != "." && it != ".." }
        ?: throw FileNotFoundException("Invalid name $name")

    companion object {
        private const val ROOT = "root"
        private val DOCUMENT_COLUMNS = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE,
            Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED, Document.COLUMN_FLAGS,
        )

        fun treeUri(context: Context): Uri = DocumentsContract.buildTreeDocumentUri("${context.packageName}.game-folder", ROOT)
    }
}
