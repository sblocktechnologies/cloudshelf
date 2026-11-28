package com.sblock.cloudshelf.feature.comics.reader.data

import android.content.SharedPreferences
import com.sblock.cloudshelf.data.local.ReaderProgressDao
import com.sblock.cloudshelf.data.local.ReaderProgressEntity
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode
import org.json.JSONObject

/** Temporary, bounded adapter between one-based Web localStorage and native Room progress. */
class LegacyReaderProgressBridge(
    private val progressDao: ReaderProgressDao,
    private val preferences: SharedPreferences,
) {
    fun importProgress(itemId: String, oneBasedPage: Int, total: Int, legacyLayout: String): Boolean {
        if (!validItemId(itemId) || total !in 1..MAX_PAGE_COUNT || oneBasedPage !in 1..MAX_PAGE_COUNT) return false
        val mode = modeFromLegacy(legacyLayout) ?: return false
        return runCatching {
            val fileSha256 = progressDao.currentPrimarySha(itemId) ?: return false
            val existing = progressDao.progress(itemId, fileSha256)
            val pageIndex = (oneBasedPage - 1).coerceIn(0, total - 1)
            val preserveFraction = existing?.pageIndex == pageIndex && existing.mode == mode.name
            progressDao.put(
                ReaderProgressEntity(
                    itemId = itemId,
                    fileSha256 = fileSha256,
                    manifestVersion = existing?.manifestVersion ?: 1,
                    pageIndex = pageIndex,
                    withinPageFraction = if (preserveFraction) existing.withinPageFraction else 0.0,
                    mode = mode.name,
                    directionOverride = existing?.directionOverride,
                    updatedAt = System.currentTimeMillis(),
                ),
            )
            true
        }.getOrDefault(false)
    }

    fun nativeProgress(itemId: String): String? {
        if (!validItemId(itemId)) return null
        val fileSha256 = progressDao.currentPrimarySha(itemId) ?: return null
        val progress = progressDao.progress(itemId, fileSha256) ?: return null
        val layout = legacyFromMode(ReaderMode.parse(progress.mode) ?: return null)
        return JSONObject()
            .put("page", progress.pageIndex + 1)
            .put("layout", layout)
            .put("updatedAt", progress.updatedAt)
            .toString()
    }

    /** Imports a legacy default once; a native default already present remains authoritative. */
    fun importLayout(legacyLayout: String): Boolean {
        val mode = modeFromLegacy(legacyLayout) ?: return false
        if (!preferences.contains(DEFAULT_MODE_KEY)) {
            preferences.edit().putString(DEFAULT_MODE_KEY, mode.name).commit()
        }
        return true
    }

    fun setLayout(legacyLayout: String): Boolean {
        val mode = modeFromLegacy(legacyLayout) ?: return false
        return preferences.edit().putString(DEFAULT_MODE_KEY, mode.name).commit()
    }

    fun nativeLayout(): String? = preferences.getString(DEFAULT_MODE_KEY, null)
        ?.let(ReaderMode::parse)
        ?.let(::legacyFromMode)

    private fun modeFromLegacy(value: String): ReaderMode? = when (value) {
        "scroll" -> ReaderMode.SCROLL
        "single" -> ReaderMode.PAGE
        // Spread is now Page with Two pages, a setting of its own.
        "spread" -> ReaderMode.PAGE
        "manga" -> ReaderMode.MANGA
        else -> null
    }

    private fun legacyFromMode(value: ReaderMode): String = when (value) {
        ReaderMode.SCROLL -> "scroll"
        ReaderMode.PAGE -> "single"
        ReaderMode.MANGA -> "manga"
    }

    private fun validItemId(value: String): Boolean = ITEM_ID.matches(value)

    companion object {
        const val DEFAULT_MODE_KEY = ReaderLayoutSettings.MODE_KEY
        private const val MAX_PAGE_COUNT = 1_000_000
        private val ITEM_ID = Regex("[A-Za-z0-9_-]{1,128}")
    }
}
