package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.SharedPreferences
import com.sblock.cloudshelf.feature.comics.reader.PageSpread
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode

/**
 * The page reader's layout defaults, kept in `cloudshelf_settings`. Books (PDFs in a book library) and
 * comics keep their own, so a manga layout never carries over to a PDF book.
 *
 * - `reader_default_mode` / `reader_default_mode_book`: the layout a document opens in.
 * - `reader_pages` / `reader_pages_book`: the Pages setting, Auto, One or Two.
 *
 * Before the Pages setting, Spread was a layout of its own and Manga always showed two pages. The first
 * read of the Pages setting carries that over: a saved Spread or Manga becomes Two, so nobody's screen
 * changes after the update. A saved "SPREAD" layout then reads as Page.
 */
class ReaderLayoutSettings(private val preferences: SharedPreferences) {
    fun modeKey(book: Boolean): String = if (book) "reader_default_mode_book" else MODE_KEY

    fun pagesKey(book: Boolean): String = if (book) "reader_pages_book" else PAGES_KEY

    fun defaultMode(book: Boolean): ReaderMode = ReaderMode.parse(preferences.getString(modeKey(book), null)) ?: ReaderMode.PAGE

    fun setDefaultMode(book: Boolean, mode: ReaderMode) {
        migratePages(book)
        preferences.edit().putString(modeKey(book), mode.name).apply()
    }

    fun pages(book: Boolean): PageSpread {
        migratePages(book)
        return preferences.getString(pagesKey(book), null)
            ?.let { saved -> PageSpread.entries.firstOrNull { it.name == saved } } ?: PageSpread.AUTO
    }

    fun setPages(book: Boolean, pages: PageSpread) {
        preferences.edit().putString(pagesKey(book), pages.name).apply()
    }

    private fun migratePages(book: Boolean) {
        if (preferences.contains(pagesKey(book))) return
        val pages = when (preferences.getString(modeKey(book), null)) {
            ReaderMode.LEGACY_SPREAD, ReaderMode.MANGA.name -> PageSpread.TWO
            else -> PageSpread.AUTO
        }
        preferences.edit().putString(pagesKey(book), pages.name).apply()
    }

    companion object {
        const val MODE_KEY = "reader_default_mode"
        const val PAGES_KEY = "reader_pages"
    }
}
