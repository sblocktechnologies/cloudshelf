package com.sblock.cloudshelf.feature.video

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/** Read-only, one-file grants. No directory root and no network bearer handoff. */
class VideoShareProvider : ContentProvider() {
    override fun onCreate() = true
    private fun entry(uri: Uri): Entry = grants[uri.lastPathSegment]?.takeIf { it.expires > System.currentTimeMillis() } ?: throw FileNotFoundException("Video grant expired")
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException("Read only")
        return ParcelFileDescriptor.open(entry(uri).file, ParcelFileDescriptor.MODE_READ_ONLY)
    }
    override fun getType(uri: Uri) = entry(uri).mime
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor {
        val value = entry(uri)
        val columns = projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(columns).apply { addRow(columns.map { when (it) { OpenableColumns.DISPLAY_NAME -> value.file.name; OpenableColumns.SIZE -> value.file.length(); else -> null } }) }
    }
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException("Read only")
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException("Read only")
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = throw UnsupportedOperationException("Read only")
    private data class Entry(val file: File, val mime: String, val expires: Long)
    companion object {
        private val grants = ConcurrentHashMap<String, Entry>()
        fun grant(context: Context, source: Uri, mime: String): Uri {
            require(source.scheme == "file")
            val file = File(requireNotNull(source.path)).canonicalFile
            require(file.isFile && file.canRead())
            grants.entries.removeIf { it.value.expires <= System.currentTimeMillis() }
            val id = UUID.randomUUID().toString()
            grants[id] = Entry(file, mime, System.currentTimeMillis() + 6 * 60 * 60 * 1000)
            return Uri.parse("content://${context.packageName}.video-share/$id")
        }
    }
}
