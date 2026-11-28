package com.sblock.cloudshelf.feature.books

import kotlin.math.roundToInt

/** Approximate whole-book position weighted by chapter text, not equal-sized chapter slots. */
internal fun bookProgress(weights: List<Long>, chapter: Int, fraction: Float): Float {
    if (weights.isEmpty()) return 0f
    val index = chapter.coerceIn(weights.indices)
    val safe = weights.map { it.coerceAtLeast(1L).toDouble() }
    return ((safe.take(index).sum() + safe[index] * finitePageFraction(fraction)) / safe.sum()).toFloat()
}

internal fun chapterTextWeight(html: String): Long = html
    .replace(Regex("<(script|style|head)\\b[^>]*>.*?</\\1\\s*>", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL)), " ")
    .replace(Regex("<[^>]*>"), " ")
    .count { !it.isWhitespace() }.toLong().coerceAtLeast(1L)

internal fun finitePageFraction(value: Float): Float = if (value.isFinite()) value.coerceIn(0f, 1f) else 0f

internal fun pageIndexForFraction(fraction: Float, lastPage: Int): Int =
    (finitePageFraction(fraction) * lastPage.coerceAtLeast(0)).roundToInt()

/** The bookmark to keep once a page settles: the old one while it still points at this page, so repeated
 * reflows (theme, font, margins) don't each round it to a page and walk it away from where the reader was. */
internal fun settledPageFraction(bookmark: Float, pageIndex: Int, lastPage: Int): Float =
    if (lastPage > 0 && pageIndexForFraction(bookmark, lastPage) == pageIndex) finitePageFraction(bookmark)
    else if (lastPage == 0) 0f else finitePageFraction(pageIndex.toFloat() / lastPage)

/**
 * Whole-book pages before [chapter] (SHELF-17). The reader lays out one chapter at a time, so chapters it has
 * laid out at this layout count their real pages ([measured], chapter index to pages); the others are estimated
 * from their text length at the measured chapters' text per page (one page each until a chapter is measured).
 */
internal fun pagesBeforeChapter(weights: List<Long>, measured: Map<Int, Int>, chapter: Int): Int {
    val safe = weights.map { it.coerceAtLeast(1L) }
    val known = measured.filter { (index, pages) -> index in safe.indices && pages > 0 }
    // Only chapters that fill more than a page say how much text a page holds: a cover or title page
    // is one page with almost no text, and would make every other chapter thousands of pages long.
    val full = known.filter { it.value > 1 }
    val pages = full.values.sum()
    val textPerPage = if (pages == 0) null else full.keys.sumOf { safe[it] }.toDouble() / pages
    return (0 until chapter.coerceIn(0, safe.size)).sumOf { index ->
        known[index] ?: textPerPage?.let { (safe[index] / it).roundToInt().coerceAtLeast(1) } ?: 1
    }
}

internal fun bookPageCount(weights: List<Long>, measured: Map<Int, Int>): Int =
    pagesBeforeChapter(weights, measured, weights.size).coerceAtLeast(1)

/** Whole-book pages in [chapter], measured or estimated by the rule [pagesBeforeChapter] uses. */
internal fun pagesInChapter(weights: List<Long>, measured: Map<Int, Int>, chapter: Int): Int =
    pagesBeforeChapter(weights, measured, chapter + 1) - pagesBeforeChapter(weights, measured, chapter)

/**
 * Where whole-book page [page] (from 0) is: its chapter and how far into it, the inverse of the page
 * numbers. Pages past the end land on the last page.
 */
internal fun bookPagePosition(weights: List<Long>, measured: Map<Int, Int>, page: Int): Pair<Int, Float> {
    if (weights.isEmpty()) return 0 to 0f
    var before = 0
    for (chapter in weights.indices) {
        val count = pagesInChapter(weights, measured, chapter).coerceAtLeast(1)
        if (page < before + count || chapter == weights.lastIndex) {
            val within = (page - before).coerceIn(0, count - 1)
            return chapter to if (count <= 1) 0f else within.toFloat() / (count - 1)
        }
        before += count
    }
    return weights.lastIndex to 1f
}
