package com.sblock.cloudshelf.widget

import android.content.Context
import com.sblock.cloudshelf.core.model.MediaItem
import org.json.JSONArray
import org.json.JSONObject

internal data class RecentlyOpenedItem(
    val id: String,
    val title: String,
    val coverUrl: String?,
    val openedAt: Long,
)

internal object RecentlyOpenedStore {
    private const val PREFERENCES = "recently_opened_widget"
    private const val ITEMS = "items"
    /** Opened items retained for the Recent shelf. The 3×1 and 3×3 widgets show the first [WIDGET_LIMIT]; the tall widget shows eleven. */
    internal const val HISTORY_LIMIT = 50
    internal const val WIDGET_LIMIT = 5

    @Synchronized
    fun record(context: Context, item: MediaItem, openedAt: Long = System.currentTimeMillis()) {
        val entry = RecentlyOpenedItem(item.id, item.title, item.coverUrl, openedAt)
        val updated = updateRecentlyOpened(read(context), entry)
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
            .edit().putString(ITEMS, encodeRecentlyOpened(updated)).apply()
        RecentlyOpenedWidgetProvider.requestUpdate(context)
    }

    fun read(context: Context): List<RecentlyOpenedItem> = decodeRecentlyOpened(
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getString(ITEMS, null),
    )
}

internal fun updateRecentlyOpened(
    existing: List<RecentlyOpenedItem>,
    opened: RecentlyOpenedItem,
): List<RecentlyOpenedItem> {
    val previous = existing.firstOrNull { it.id == opened.id }
    val resolved = if (opened.coverUrl == null && previous?.coverUrl != null) opened.copy(coverUrl = previous.coverUrl) else opened
    return (listOf(resolved) + existing.filterNot { it.id == opened.id })
        .sortedByDescending { it.openedAt }
        .take(RecentlyOpenedStore.HISTORY_LIMIT)
}

internal fun encodeRecentlyOpened(items: List<RecentlyOpenedItem>): String = JSONArray().apply {
    items.forEach { item ->
        put(JSONObject().apply {
            put("id", item.id)
            put("title", item.title)
            item.coverUrl?.let { put("coverUrl", it) }
            put("openedAt", item.openedAt)
        })
    }
}.toString()

internal fun decodeRecentlyOpened(value: String?): List<RecentlyOpenedItem> = runCatching {
    val array = JSONArray(value ?: "[]")
    buildList {
        for (index in 0 until array.length()) {
            val item = array.getJSONObject(index)
            val id = item.getString("id").takeIf { it.isNotBlank() } ?: continue
            add(
                RecentlyOpenedItem(
                    id = id,
                    title = item.optString("title").ifBlank { "CloudShelf item" },
                    coverUrl = item.optString("coverUrl").takeIf { it.isNotBlank() },
                    openedAt = item.optLong("openedAt"),
                ),
            )
        }
    }.distinctBy { it.id }.sortedByDescending { it.openedAt }.take(RecentlyOpenedStore.HISTORY_LIMIT)
}.getOrDefault(emptyList())
