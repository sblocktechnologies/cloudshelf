package com.sblock.cloudshelf.ui.collection

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.data.local.ActivitySessionEntity
import com.sblock.cloudshelf.widget.RecentlyOpenedItem
import com.sblock.cloudshelf.widget.RecentlyOpenedStore

internal const val RECENT_SHELF_TITLE = "Recent"
internal const val RECENT_SHELF_LIMIT = 50

/**
 * The shelf objects opened most recently, newest first. An open is either an entry in the
 * on-device opened history or the start of an activity session, so sessions synced from other
 * devices count too. Music tracks and anime episodes stand for their album or series, exactly
 * as the library shelves present them, and anything no longer in the catalog is dropped.
 */
internal fun recentlyOpenedShelfItems(
    history: List<RecentlyOpenedItem>,
    sessions: List<ActivitySessionEntity>,
    allItems: List<MediaItem>,
    limit: Int = RECENT_SHELF_LIMIT,
): List<MediaItem> {
    val lastOpened = HashMap<String, Long>()
    history.forEach { lastOpened.merge(it.id, it.openedAt, ::maxOf) }
    sessions.filter { it.deletedAt == null }.forEach { lastOpened.merge(it.itemId, it.startedAt, ::maxOf) }
    if (lastOpened.isEmpty() || allItems.isEmpty()) return emptyList()
    val shelfObjects = albumFirstItems(allItems).associateBy(::shelfObjectKey)
    val byShelfObject = HashMap<String, Pair<MediaItem, Long>>()
    allItems.forEach { item ->
        val openedAt = lastOpened[item.id] ?: return@forEach
        val shelfObject = shelfObjects[shelfObjectKey(item)] ?: return@forEach
        byShelfObject.merge(shelfObject.id, shelfObject to openedAt) { current, candidate ->
            if (candidate.second > current.second) candidate else current
        }
    }
    return byShelfObject.values
        .sortedWith(compareByDescending<Pair<MediaItem, Long>> { it.second }.thenBy { it.first.sortTitle }.thenBy { it.first.id })
        .take(limit)
        .map { it.first }
}

/** Albums and series are one shelf object for all of their tracks or episodes. */
private fun shelfObjectKey(item: MediaItem): String = when (val details = item.details) {
    is MediaDetails.Music -> "music:${item.libraryId}:${details.albumId}"
    is MediaDetails.Anime -> "anime:${item.libraryId}:${details.seriesId}"
    else -> "item:${item.id}"
}

internal fun recentShelfSubtitle(recent: List<MediaItem>): String =
    "${recent.size} recently opened"

internal const val RECENTLY_ADDED_SHELF_TITLE = "Recently Added"

internal const val RECENTLY_ADDED_PER_KIND = 5

/**
 * The shelf objects that entered the catalog most recently, newest first, across every library.
 * An album or series counts as added when its newest track or episode was, so a new episode
 * brings its series forward; a comic series is likewise one object, shown as its newest chapter.
 * Each media type keeps its newest few objects so one large import cannot push the other types
 * off the shelf. Items without a known added time are left out.
 */
internal fun recentlyAddedShelfItems(
    allItems: List<MediaItem>,
    limit: Int = RECENT_SHELF_LIMIT,
    perKind: Int = RECENTLY_ADDED_PER_KIND,
): List<MediaItem> {
    if (allItems.none { it.addedAt != null }) return emptyList()
    val shelfObjects = albumFirstItems(allItems).associateBy(::shelfObjectKey)
    val byShelfObject = HashMap<String, Pair<MediaItem, Long>>()
    allItems.forEach { item ->
        val addedAt = item.addedAt ?: return@forEach
        val shelfObject = shelfObjects[shelfObjectKey(item)] ?: return@forEach
        byShelfObject.merge(addedObjectKey(item), shelfObject to addedAt) { current, candidate ->
            if (candidate.second > current.second) candidate else current
        }
    }
    val newestFirst = compareByDescending<Pair<MediaItem, Long>> { it.second }.thenBy { it.first.sortTitle }.thenBy { it.first.id }
    val ranked = byShelfObject.values.sortedWith(newestFirst)
    val reserved = ranked.groupBy { it.first.kind }.values.flatMap { it.take(perKind) }.sortedWith(newestFirst).take(limit)
    val reservedIds = reserved.mapTo(HashSet()) { it.first.id }
    val rest = ranked.filter { it.first.id !in reservedIds }.take(limit - reserved.size)
    return (reserved + rest).sortedWith(newestFirst).map { it.first }
}

/** Chapters of one comic series are one object on this shelf. */
private fun addedObjectKey(item: MediaItem): String {
    val series = (item.details as? MediaDetails.Comic)?.series?.takeIf { it.isNotBlank() }
    return if (series != null) "comic:${item.libraryId}:$series" else shelfObjectKey(item)
}

internal fun recentlyAddedShelfSubtitle(added: List<MediaItem>): String =
    "${added.size} newest in the catalog"

/** The Recent shelf, re-read from the opened history whenever the screen returns to the foreground. */
@Composable
internal fun rememberRecentlyOpenedShelf(
    allItems: List<MediaItem>,
    sessions: List<ActivitySessionEntity>,
    kind: MediaKind?,
): List<MediaItem> {
    val context = LocalContext.current
    var history by remember { mutableStateOf(RecentlyOpenedStore.read(context)) }
    LifecycleResumeEffect(Unit) {
        history = RecentlyOpenedStore.read(context)
        onPauseOrDispose { }
    }
    return remember(history, sessions, allItems, kind) {
        recentlyOpenedShelfItems(history, sessions, allItems).filter { kind == null || it.kind == kind }
    }
}
