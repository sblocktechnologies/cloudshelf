package com.sblock.cloudshelf.feature.reader

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.util.AtomicFile
import com.sblock.cloudshelf.BookNoteActivity
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.time.Instant

/**
 * Pen notes on a fixed page (a PDF or comic page). The page reader hands over the page image it is
 * showing; the note opens in the same ink screen the text reader uses. A page keeps one note however
 * large it is drawn, because strokes are stored as fractions of the page.
 */
internal object PageNotes {
    /** Opens the note for [pageIndex], creating it from [page] the first time. [page] is not kept or recycled. */
    fun open(activity: Activity, itemId: String, title: String, documentSha256: String, pageIndex: Int, pageCount: Int, page: Bitmap) {
        val identity = "fixed-page-v1|${documentSha256.lowercase()}|$pageIndex"
        val key = MessageDigest.getInstance("SHA-256").digest(identity.toByteArray()).joinToString("") { "%02x".format(it) }
        val folder = File(activity.filesDir, "book-notes/$key").apply { mkdirs() }
        val image = File(folder, "page.png")
        if (!image.exists()) {
            val atomic = AtomicFile(image)
            val out = atomic.startWrite()
            try {
                check(page.compress(Bitmap.CompressFormat.PNG, 100, out))
                atomic.finishWrite(out)
            } catch (failure: Exception) {
                atomic.failWrite(out)
                throw failure
            }
        }
        val note = File(folder, "note.json")
        if (!note.exists()) {
            note.writeText(
                JSONObject()
                    .put("schemaVersion", 2).put("bookId", itemId).put("title", title).put("revision", documentSha256.lowercase())
                    // Fixed pages have no chapters; the label is what the note screen and its list show.
                    .put("chapter", 0).put("page", pageIndex).put("chapterPages", pageCount).put("label", "Page ${pageIndex + 1}")
                    .put("theme", "eink").put("layout", "fixed-page")
                    .put("width", page.width).put("height", page.height)
                    .put("createdAt", Instant.now().toString()).put("strokes", JSONArray()).toString(),
            )
        }
        activity.startActivity(Intent(activity, BookNoteActivity::class.java).putExtra("noteId", key))
        @Suppress("DEPRECATION")
        activity.overridePendingTransition(0, 0)
    }
}
