package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.SharedPreferences
import com.sblock.cloudshelf.feature.comics.reader.PageSpread
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode
import org.junit.Assert.assertEquals
import org.junit.Test

class ReaderLayoutSettingsTest {
    @Test fun `a saved Spread layout becomes Page with two pages`() {
        val preferences = MemoryPreferences(mapOf("reader_default_mode" to "SPREAD"))
        val settings = ReaderLayoutSettings(preferences)
        assertEquals(PageSpread.TWO, settings.pages(book = false))
        assertEquals(ReaderMode.PAGE, settings.defaultMode(book = false))
        // The carried-over choice is kept, so a later layout change does not undo it.
        settings.setDefaultMode(book = false, ReaderMode.SCROLL)
        assertEquals(PageSpread.TWO, settings.pages(book = false))
    }

    @Test fun `a saved Manga layout keeps its two pages`() {
        val settings = ReaderLayoutSettings(MemoryPreferences(mapOf("reader_default_mode" to "MANGA")))
        assertEquals(PageSpread.TWO, settings.pages(book = false))
        assertEquals(ReaderMode.MANGA, settings.defaultMode(book = false))
    }

    @Test fun `without a saved choice pages are automatic and books and comics keep their own`() {
        val preferences = MemoryPreferences(mapOf("reader_default_mode" to "SPREAD", "reader_default_mode_book" to "PAGE"))
        val settings = ReaderLayoutSettings(preferences)
        assertEquals(PageSpread.AUTO, settings.pages(book = true))
        settings.setPages(book = true, PageSpread.ONE)
        assertEquals(PageSpread.ONE, settings.pages(book = true))
        assertEquals(PageSpread.TWO, settings.pages(book = false))
        assertEquals("ONE", preferences.getString("reader_pages_book", null))
        assertEquals(PageSpread.AUTO, ReaderLayoutSettings(MemoryPreferences()).pages(book = false))
    }

    @Test fun `a layout changed before the setting was ever read still carries the old Spread over`() {
        val preferences = MemoryPreferences(mapOf("reader_default_mode" to "SPREAD"))
        ReaderLayoutSettings(preferences).setDefaultMode(book = false, ReaderMode.PAGE)
        assertEquals(PageSpread.TWO, ReaderLayoutSettings(preferences).pages(book = false))
    }
}

/** Just enough SharedPreferences for strings, kept in memory. */
private class MemoryPreferences(initial: Map<String, String> = emptyMap()) : SharedPreferences {
    private val values = initial.toMutableMap()
    override fun getAll(): MutableMap<String, *> = values.toMutableMap()
    override fun getString(key: String, defValue: String?): String? = values[key] ?: defValue
    override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? = defValues
    override fun getInt(key: String, defValue: Int): Int = defValue
    override fun getLong(key: String, defValue: Long): Long = defValue
    override fun getFloat(key: String, defValue: Float): Float = defValue
    override fun getBoolean(key: String, defValue: Boolean): Boolean = defValue
    override fun contains(key: String): Boolean = key in values
    override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener) = Unit
    override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener) = Unit
    override fun edit(): SharedPreferences.Editor = MemoryEditor()

    private inner class MemoryEditor : SharedPreferences.Editor {
        private val pending = mutableMapOf<String, String?>()
        override fun putString(key: String, value: String?): SharedPreferences.Editor { pending[key] = value; return this }
        override fun putStringSet(key: String, values: MutableSet<String>?): SharedPreferences.Editor = this
        override fun putInt(key: String, value: Int): SharedPreferences.Editor = this
        override fun putLong(key: String, value: Long): SharedPreferences.Editor = this
        override fun putFloat(key: String, value: Float): SharedPreferences.Editor = this
        override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor = this
        override fun remove(key: String): SharedPreferences.Editor { pending[key] = null; return this }
        override fun clear(): SharedPreferences.Editor { values.keys.forEach { pending[it] = null }; return this }
        override fun commit(): Boolean { apply(); return true }
        override fun apply() {
            pending.forEach { (key, value) -> if (value == null) values.remove(key) else values[key] = value }
            pending.clear()
        }
    }
}
