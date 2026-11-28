package com.sblock.cloudshelf.feature.reader

import org.json.JSONArray
import org.json.JSONObject

/** One entry of a PDF's table of contents. [page] is zero-based; [level] is zero at the top. */
data class PdfOutlineItem(val title: String, val page: Int, val level: Int)

/**
 * What the server knows about a PDF besides its pages: the outline and whether it has a text layer.
 * Served at /api/v1/items/{id}/document and keyed by the file's SHA-256.
 */
data class PdfDocumentSummary(
    val documentSha256: String,
    val pageCount: Int,
    val outline: List<PdfOutlineItem>,
    val hasText: Boolean,
    val hasTextEdition: Boolean,
) {
    /** The title of the outline entry [page] falls under, or null before the first entry. */
    fun sectionAt(page: Int): String? = outline.lastOrNull { it.page <= page }?.title

    companion object {
        const val VERSION = 1

        fun parse(json: JSONObject): PdfDocumentSummary {
            val data = json.optJSONObject("data") ?: json
            require(data.getInt("version") == VERSION) { "Unsupported PDF document version" }
            val pageCount = data.getInt("pageCount")
            val outline = data.optJSONArray("outline").objects().mapNotNull { item ->
                val title = item.optString("title").trim()
                val page = item.optInt("page", -1)
                if (title.isEmpty() || page !in 0 until pageCount) null
                else PdfOutlineItem(title, page, item.optInt("level", 0).coerceIn(0, 8))
            }
            val text = data.optJSONObject("text")
            return PdfDocumentSummary(
                documentSha256 = data.getString("documentSha256").lowercase(),
                pageCount = pageCount,
                outline = outline,
                hasText = text?.optBoolean("available", false) ?: false,
                hasTextEdition = text?.optBoolean("edition", false) ?: false,
            )
        }
    }
}

/** A line of text on a PDF page. Coordinates are in the page's own units, the same as its width and height. */
data class PdfTextLine(
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
    val text: String,
    /** Left and right edge of each word, in order. */
    val wordEdges: IntArray,
    /** The block (roughly a paragraph) this line belongs to on its page. */
    val block: Int,
) {
    val wordCount: Int get() = wordEdges.size / 2
}

/** A rectangle on a page as fractions of its width and height. */
data class PageRect(val left: Float, val top: Float, val right: Float, val bottom: Float)

data class PdfTextPage(val index: Int, val width: Int, val height: Int, val lines: List<PdfTextLine>) {
    val text: String by lazy { lines.joinToString(" ") { it.text } }

    /** The block under a point given as fractions of the page, or null. A small margin forgives fingers. */
    fun blockAt(fractionX: Float, fractionY: Float, marginFraction: Float = 0.01f): Int? {
        if (width <= 0 || height <= 0) return null
        val x = fractionX * width
        val y = fractionY * height
        val margin = marginFraction * maxOf(width, height)
        return lines.firstOrNull { x >= it.left - margin && x <= it.right + margin && y >= it.top - margin && y <= it.bottom + margin }?.block
    }

    fun blockText(block: Int): String = joinLines(lines.filter { it.block == block }.map { it.text })

    fun blockRects(block: Int): List<PageRect> = lines.filter { it.block == block }.map(::rectOf)

    /** Where [query] appears on this page: one rectangle per line it touches, per match. Case is ignored. */
    fun find(query: String): List<List<PageRect>> {
        val needle = query.trim().lowercase()
        if (needle.isEmpty() || lines.isEmpty()) return emptyList()
        // Search the page as one string so a phrase broken across two lines is still found.
        val starts = IntArray(lines.size)
        val joined = StringBuilder()
        lines.forEachIndexed { index, line ->
            if (index > 0) joined.append(' ')
            starts[index] = joined.length
            joined.append(line.text.lowercase())
        }
        val matches = mutableListOf<List<PageRect>>()
        var from = joined.indexOf(needle)
        while (from >= 0 && matches.size < MAX_MATCHES_PER_PAGE) {
            val until = from + needle.length
            val rects = lines.indices.mapNotNull { index ->
                val lineStart = starts[index]
                val lineEnd = lineStart + lines[index].text.length
                if (until <= lineStart || from >= lineEnd) null
                else spanRect(lines[index], (from - lineStart).coerceAtLeast(0), (until - lineStart).coerceAtMost(lines[index].text.length))
            }
            if (rects.isNotEmpty()) matches += rects
            from = joined.indexOf(needle, until)
        }
        return matches
    }

    private fun rectOf(line: PdfTextLine) = PageRect(
        line.left.toFloat() / width, line.top.toFloat() / height, line.right.toFloat() / width, line.bottom.toFloat() / height,
    )

    /** The part of a line between two character offsets, snapped outward to whole words. */
    private fun spanRect(line: PdfTextLine, from: Int, until: Int): PageRect {
        var left = line.left
        var right = line.right
        var offset = 0
        var firstFound = false
        line.text.split(' ').forEachIndexed { index, word ->
            val wordStart = offset
            val wordEnd = offset + word.length
            offset = wordEnd + 1
            if (index >= line.wordCount || wordEnd <= from || wordStart >= until) return@forEachIndexed
            if (!firstFound) { left = line.wordEdges[index * 2]; firstFound = true }
            right = line.wordEdges[index * 2 + 1]
        }
        return PageRect(left.toFloat() / width, line.top.toFloat() / height, right.toFloat() / width, line.bottom.toFloat() / height)
    }

    companion object {
        const val MAX_MATCHES_PER_PAGE = 50

        /** Joins the lines of a block into running text, closing words hyphenated at a line end. */
        fun joinLines(lines: List<String>): String {
            val out = StringBuilder()
            lines.forEach { line ->
                val trimmed = line.trim()
                if (trimmed.isEmpty()) return@forEach
                val hyphenated = out.length >= 2 && out.last() in HYPHENS && out[out.length - 2].isLetter() && trimmed.first().isLowerCase()
                if (hyphenated) out.setLength(out.length - 1) else if (out.isNotEmpty()) out.append(' ')
                out.append(trimmed)
            }
            return out.toString()
        }

        private val HYPHENS = charArrayOf('-', '‐', '­')
    }
}

/** One place a search found its words. */
data class PdfSearchHit(val page: Int, val snippet: String, val rects: List<PageRect>)

/** The text layer of a PDF: every line of every page. Served at /api/v1/items/{id}/document/text. */
class PdfTextLayer(val documentSha256: String, val pages: List<PdfTextPage>) {
    fun page(index: Int): PdfTextPage? = pages.getOrNull(index)?.takeIf { it.index == index }

    /** Every place [query] appears, in page order, up to [limit] hits. */
    fun search(query: String, limit: Int = 200): List<PdfSearchHit> {
        val needle = query.trim()
        if (needle.length < 2) return emptyList()
        val hits = mutableListOf<PdfSearchHit>()
        for (page in pages) {
            val matches = page.find(needle)
            if (matches.isEmpty()) continue
            val text = page.text
            var from = 0
            for (rects in matches) {
                val at = text.indexOf(needle, from, ignoreCase = true)
                from = if (at >= 0) at + needle.length else from
                hits += PdfSearchHit(page.index, snippet(text, at.coerceAtLeast(0), needle.length), rects)
                if (hits.size >= limit) return hits
            }
        }
        return hits
    }

    private fun snippet(text: String, at: Int, length: Int): String {
        val start = (at - 40).coerceAtLeast(0)
        val end = (at + length + 60).coerceAtMost(text.length)
        // Close words split by a line-end hyphen so the snippet reads as a sentence.
        val excerpt = text.substring(start, end).trim().replace(SPLIT_WORD, "$1$2")
        return (if (start > 0) "…" else "") + excerpt + (if (end < text.length) "…" else "")
    }

    companion object {
        const val VERSION = 1
        private val SPLIT_WORD = Regex("(\\p{L})[-\u2010\u00AD] (\\p{Ll})")

        fun parse(json: JSONObject): PdfTextLayer {
            val data = json.optJSONObject("data") ?: json
            require(data.getInt("version") == VERSION) { "Unsupported PDF text version" }
            val pages = data.getJSONArray("pages").objects().map { page ->
                PdfTextPage(
                    index = page.getInt("index"),
                    width = page.getInt("width"),
                    height = page.getInt("height"),
                    lines = page.getJSONArray("lines").objects().map { line ->
                        val box = line.getJSONArray("box")
                        val words = line.getJSONArray("words")
                        PdfTextLine(
                            left = box.getInt(0), top = box.getInt(1), right = box.getInt(2), bottom = box.getInt(3),
                            text = line.getString("text"),
                            wordEdges = IntArray(words.length()) { words.getInt(it) },
                            block = line.optInt("block", 0),
                        )
                    },
                )
            }
            return PdfTextLayer(data.getString("documentSha256").lowercase(), pages)
        }
    }
}

private fun JSONArray?.objects(): List<JSONObject> = if (this == null) emptyList() else List(length()) { getJSONObject(it) }
