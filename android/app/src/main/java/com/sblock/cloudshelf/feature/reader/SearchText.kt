package com.sblock.cloudshelf.feature.reader

/**
 * How the readers compare words when searching: case does not matter, a run of spaces or line breaks
 * counts as one space, and invisible marks (zero-width spaces, soft hyphens) are ignored. The text
 * reader's page script (`CloudShelfReader.search` in `clients/reader/cloudshelf-reader.js`) folds the
 * page the same way, character for character, so a match counted here is the same match on the page.
 */
object SearchText {
    /** The characters JavaScript's `\s` matches. */
    fun isSpace(c: Char): Boolean = c == ' ' || c in '\t'..'\r' || c == '\u00a0' || c == '\u1680' ||
        c in '\u2000'..'\u200a' || c == '\u2028' || c == '\u2029' || c == '\u202f' || c == '\u205f' ||
        c == '\u3000' || c == '\ufeff'

    /** Marks that change nothing a reader sees or types. */
    fun isIgnorable(c: Char): Boolean = c == '\u200b' || c == '\u200c' || c == '\u200d' || c == '\u2060' || c == '\u00ad'

    fun fold(c: Char): Char = c.lowercaseChar()

    /** The query as it is matched: folded, spaces collapsed, trimmed. */
    fun foldQuery(query: String): String {
        val out = StringBuilder(query.length)
        for (c in query) {
            when {
                isIgnorable(c) -> Unit
                isSpace(c) -> if (out.isNotEmpty() && out.last() != ' ') out.append(' ')
                else -> out.append(fold(c))
            }
        }
        return out.toString().trimEnd()
    }

    /** True when the folded query is worth searching for: two characters, or one ideograph or kana. */
    fun searchable(folded: String): Boolean = folded.length >= 2 || folded.length == 1 && folded[0].code >= 0x2E80

    /**
     * Collapses [source] for searching, the way the page script does: each run of spaces becomes one
     * space and ignorable marks go. Returns the collapsed text and, for each of its characters, where it
     * came from in [source].
     */
    fun collapse(source: CharSequence): Pair<String, IntArray> {
        val out = StringBuilder(source.length)
        val origin = IntArray(source.length + 1)
        var lastSpace = false
        for (i in source.indices) {
            val c = source[i]
            when {
                isIgnorable(c) -> Unit
                isSpace(c) -> if (!lastSpace) { origin[out.length] = i; out.append(' '); lastSpace = true }
                else -> { origin[out.length] = i; out.append(c); lastSpace = false }
            }
        }
        return out.toString() to origin.copyOf(out.length)
    }

    /** Where [needle] (already folded) starts in [folded], left to right without overlaps. */
    fun occurrences(folded: String, needle: String, limit: Int = Int.MAX_VALUE): List<Int> {
        if (needle.isEmpty()) return emptyList()
        val found = ArrayList<Int>()
        var from = 0
        while (found.size < limit) {
            val at = folded.indexOf(needle, from)
            if (at < 0) break
            found += at
            from = at + needle.length
        }
        return found
    }

    /** The places [query] appears in [text], as index ranges into [text]. */
    fun matchRanges(text: String, query: String): List<IntRange> {
        val needle = foldQuery(query)
        if (needle.isEmpty()) return emptyList()
        val (collapsed, origin) = collapse(text)
        val folded = foldAll(collapsed)
        return occurrences(folded, needle).map { at ->
            val end = at + needle.length - 1
            origin[at]..origin[end]
        }
    }

    /** Folds every character, keeping the length so positions still line up. */
    fun foldAll(text: String): String {
        val chars = CharArray(text.length) { fold(text[it]) }
        return String(chars)
    }
}
