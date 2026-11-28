package com.sblock.cloudshelf.feature.reader

import org.json.JSONObject

/**
 * Ties a PDF's text edition to its pages. The server stores it inside the edition as
 * OEBPS/cloudshelf-pages.json: for each chapter, the PDF pages it holds and how far into the chapter's
 * text each page starts. With it the text reader can say which PDF page it is on, and open at one,
 * without parsing a chapter.
 */
class PdfPageMap(val pageCount: Int, private val chapters: List<Chapter>) {
    /** [starts] has one entry per page from [firstPage] to [lastPage]: the fraction of the chapter before it. */
    data class Chapter(val firstPage: Int, val lastPage: Int, val starts: List<Float>)

    data class Position(val chapter: Int, val fraction: Float)

    val chapterCount: Int get() = chapters.size

    /** The zero-based PDF page shown at [fraction] of chapter [chapter]. */
    fun pageAt(chapter: Int, fraction: Float): Int {
        val entry = chapters.getOrNull(chapter.coerceIn(0, chapters.lastIndex.coerceAtLeast(0))) ?: return 0
        val position = if (fraction.isFinite()) fraction.coerceIn(0f, 1f) else 0f
        // The last page whose text starts at or before the position. A tiny allowance keeps a bookmark
        // that sits exactly on a page start from rounding down to the page before.
        val within = entry.starts.indexOfLast { it <= position + 0.0005f }.coerceAtLeast(0)
        return (entry.firstPage + within).coerceIn(entry.firstPage, entry.lastPage)
    }

    /** Where PDF page [page] starts in the text edition. */
    fun positionOf(page: Int): Position {
        if (chapters.isEmpty()) return Position(0, 0f)
        val target = page.coerceIn(0, (pageCount - 1).coerceAtLeast(0))
        val index = chapters.indexOfFirst { target in it.firstPage..it.lastPage }.takeIf { it >= 0 }
            ?: chapters.indexOfLast { it.firstPage <= target }.coerceAtLeast(0)
        val entry = chapters[index]
        val start = entry.starts.getOrNull(target - entry.firstPage) ?: 0f
        return Position(index, start.coerceIn(0f, 1f))
    }

    companion object {
        const val PATH = "OEBPS/cloudshelf-pages.json"
        const val VERSION = 1

        /** Parses the map, or returns null when it does not describe [expectedChapters] chapters in page order. */
        fun parse(json: JSONObject, expectedChapters: Int): PdfPageMap? = runCatching {
            require(json.getInt("version") == VERSION)
            val pageCount = json.getInt("pageCount")
            val list = json.getJSONArray("chapters")
            require(pageCount > 0 && list.length() == expectedChapters)
            var next = 0
            val chapters = List(list.length()) { index ->
                val chapter = list.getJSONObject(index)
                val first = chapter.getInt("firstPage")
                val last = chapter.getInt("lastPage")
                val starts = chapter.getJSONArray("starts")
                require(first == next && last >= first && last < pageCount && starts.length() == last - first + 1)
                next = last + 1
                Chapter(first, last, List(starts.length()) { starts.getDouble(it).toFloat().coerceIn(0f, 1f) })
            }
            require(next == pageCount)
            PdfPageMap(pageCount, chapters)
        }.getOrNull()
    }
}
