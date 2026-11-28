package com.sblock.cloudshelf.feature.books

import com.sblock.cloudshelf.feature.reader.SearchText
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlin.coroutines.coroutineContext

/**
 * One place a search found its words in a book. [occurrence] counts the matches before it in its
 * chapter, which is how the page finds the same one; [chapterMatches] and [offsetFraction] let the page
 * pick the nearest match if the counts ever disagree.
 */
internal data class BookSearchHit(
    val chapter: Int,
    val occurrence: Int,
    val chapterMatches: Int,
    val offsetFraction: Float,
    val snippet: String,
)

/**
 * The searchable text of a chapter: what the reader shows inside `<body>`, with runs of space collapsed
 * as [SearchText.collapse] does, and the places a new block (paragraph, heading, line break) starts, so
 * a snippet does not run two paragraphs together.
 */
internal class ChapterText(val display: String, val folded: String, private val blocks: IntArray) {
    /** The words around a match, about a line and a half, with "…" where it was cut. */
    fun snippet(at: Int, length: Int): String {
        val ideographic = display.getOrNull(at)?.let { it.code >= 0x2E80 } == true
        val before = if (ideographic) 16 else 40
        val after = if (ideographic) 40 else 70
        val start = (at - before).coerceAtLeast(0)
        val end = (at + length + after).coerceAtMost(display.length)
        val out = StringBuilder()
        var block = java.util.Arrays.binarySearch(blocks, start).let { if (it < 0) -it - 1 else it }
        for (i in start until end) {
            // A block starting here reads as a space (Latin text) unless one is already there.
            var startsBlock = false
            while (block < blocks.size && blocks[block] <= i) { if (blocks[block] == i) startsBlock = true; block++ }
            if (startsBlock && !ideographic && out.isNotEmpty() && out.last() != ' ' && display[i] != ' ') out.append(' ')
            out.append(display[i])
        }
        val text = out.toString().trim()
        return (if (start > 0) "…" else "") + text + (if (end < display.length) "…" else "")
    }

    companion object {
        private val SKIPPED = setOf("script", "style", "noscript", "rt", "rp", "title", "template", "head")
        private val BLOCKS = setOf(
            "p", "div", "br", "h1", "h2", "h3", "h4", "h5", "h6", "li", "dt", "dd", "tr", "td", "th", "blockquote",
            "section", "article", "aside", "header", "footer", "figure", "figcaption", "hr", "pre", "table", "ul", "ol", "dl",
        )
        private val ENTITIES = mapOf(
            "amp" to "&", "lt" to "<", "gt" to ">", "quot" to "\"", "apos" to "'", "nbsp" to "\u00a0",
            "ensp" to "\u2002", "emsp" to "\u2003", "thinsp" to "\u2009", "zwnj" to "\u200c", "zwj" to "\u200d",
            "shy" to "\u00ad", "mdash" to "—", "ndash" to "–", "hellip" to "…", "lsquo" to "‘", "rsquo" to "’",
            "ldquo" to "“", "rdquo" to "”", "laquo" to "«", "raquo" to "»", "middot" to "·", "bull" to "•",
            "copy" to "©", "reg" to "®", "trade" to "™", "deg" to "°", "times" to "×", "eacute" to "é",
            "egrave" to "è", "agrave" to "à", "ccedil" to "ç", "uuml" to "ü", "ouml" to "ö", "auml" to "ä",
            "szlig" to "ß",
        )

        /**
         * Reads the text of a chapter the way the reader's WebView builds it: only `<body>`, without
         * scripts, styles or ruby readings (`<rt>`), with entities decoded. The reader serves chapters as
         * HTML, so CDATA sections are comments there and are dropped here too.
         */
        fun parse(html: String): ChapterText {
            val bodyStart = Regex("<body\\b[^>]*>", RegexOption.IGNORE_CASE).find(html)?.range?.last?.plus(1) ?: 0
            val bodyEnd = html.lastIndexOf("</body", ignoreCase = true).takeIf { it >= bodyStart } ?: html.length
            val raw = StringBuilder()
            val rawBlocks = ArrayList<Int>()
            var i = bodyStart
            while (i < bodyEnd) {
                val c = html[i]
                if (c == '&') {
                    val semi = html.indexOf(';', i)
                    val decoded = if (semi in (i + 2)..(i + 12)) decodeEntity(html.substring(i + 1, semi)) else null
                    if (decoded != null) { raw.append(decoded); i = semi + 1 } else { raw.append(c); i++ }
                    continue
                }
                if (c != '<') { raw.append(c); i++; continue }
                if (html.startsWith("<!--", i)) {
                    i = html.indexOf("-->", i + 4).let { if (it < 0) bodyEnd else it + 3 }
                    continue
                }
                if (html.startsWith("<!", i) || html.startsWith("<?", i)) {
                    i = html.indexOf('>', i).let { if (it < 0) bodyEnd else it + 1 }
                    continue
                }
                val closing = html.getOrNull(i + 1) == '/'
                var nameEnd = i + if (closing) 2 else 1
                while (nameEnd < bodyEnd && (html[nameEnd].isLetterOrDigit() || html[nameEnd] in ":-_.")) nameEnd++
                val name = html.substring(i + if (closing) 2 else 1, nameEnd).substringAfter(':').lowercase()
                if (name.isEmpty()) { raw.append(c); i++; continue }
                val tagEnd = tagEnd(html, nameEnd, bodyEnd)
                val selfClosing = tagEnd > 0 && html[tagEnd - 1] == '/'
                i = tagEnd + 1
                if (name in BLOCKS) rawBlocks += raw.length
                if (!closing && !selfClosing && name in SKIPPED) {
                    val end = Regex("</(?:\\w+:)?$name\\s*>", RegexOption.IGNORE_CASE).find(html, i)
                    i = end?.range?.last?.plus(1) ?: bodyEnd
                }
            }
            val (display, origin) = SearchText.collapse(raw)
            // Move each block start from raw positions to collapsed ones.
            val blocks = IntArray(rawBlocks.size)
            var cursor = 0
            rawBlocks.forEachIndexed { index, rawAt ->
                while (cursor < origin.size && origin[cursor] < rawAt) cursor++
                blocks[index] = cursor
            }
            return ChapterText(display, SearchText.foldAll(display), blocks)
        }

        private fun tagEnd(html: String, from: Int, limit: Int): Int {
            var quote = 0.toChar()
            var i = from
            while (i < limit) {
                val c = html[i]
                if (quote != 0.toChar()) { if (c == quote) quote = 0.toChar() }
                else if (c == '"' || c == '\'') quote = c
                else if (c == '>') return i
                i++
            }
            return limit - 1
        }

        private fun decodeEntity(name: String): String? {
            if (name.startsWith("#")) {
                val code = if (name.startsWith("#x") || name.startsWith("#X")) name.substring(2).toIntOrNull(16)
                    else name.substring(1).toIntOrNull()
                return code?.takeIf { it in 1..0x10FFFF }?.let { String(Character.toChars(it)) }
            }
            return ENTITIES[name] ?: ENTITIES[name.lowercase()]
        }
    }
}

/**
 * Searches a whole book offline, chapter by chapter, keeping each chapter's text once it has been read.
 * Run it off the main thread: [search] reads the archive and emits each chapter's hits as it goes.
 */
internal class BookSearchIndex(val archive: EpubArchive) {
    private val texts = arrayOfNulls<ChapterText>(archive.chapters.size)

    @Synchronized fun chapter(index: Int): ChapterText = texts[index] ?: ChapterText.parse(
        archive.read(archive.chapters[index].path).toString(Charsets.UTF_8),
    ).also { texts[index] = it }

    /** Emits the hits of each chapter that has any, in book order, until [limit] hits in all. */
    fun search(query: String, limit: Int = MAX_HITS): Flow<List<BookSearchHit>> = flow {
        val needle = SearchText.foldQuery(query)
        if (!SearchText.searchable(needle)) return@flow
        var total = 0
        for (index in archive.chapters.indices) {
            coroutineContext.ensureActive()
            val text = runCatching { chapter(index) }.getOrNull() ?: continue
            val found = SearchText.occurrences(text.folded, needle)
            if (found.isEmpty()) continue
            val hits = found.take(limit - total).mapIndexed { occurrence, at ->
                BookSearchHit(index, occurrence, found.size, at.toFloat() / text.folded.length.coerceAtLeast(1), text.snippet(at, needle.length))
            }
            total += hits.size
            emit(hits)
            if (total >= limit) break
        }
    }

    companion object {
        const val MAX_HITS = 500
    }
}
