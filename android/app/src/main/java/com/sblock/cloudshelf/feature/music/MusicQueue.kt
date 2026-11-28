package com.sblock.cloudshelf.feature.music

import android.net.Uri
import android.os.Bundle
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.util.UnstableApi
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem as CatalogItem
import org.json.JSONArray
import org.json.JSONObject

/** Catalog tracks that can be queued: music with a primary file. */
internal fun playableTracks(items: List<CatalogItem>): List<CatalogItem> =
    items.filter { it.details is MediaDetails.Music && it.primaryFile != null }

/** One Media3 item per catalog track. A verified local copy plays before the stream. */
@OptIn(UnstableApi::class) // setCustomCacheKey
internal fun musicMediaItem(item: CatalogItem): MediaItem {
    val details = item.details as MediaDetails.Music
    val file = item.primaryFile!!
    return MediaItem.Builder()
        .setMediaId(item.id)
        .setUri(file.localUri ?: file.contentUrl)
        .setCustomCacheKey(file.sha256.lowercase())
        .setMediaMetadata(
            MediaMetadata.Builder()
                .setExtras(Bundle().apply {
                    putString(EXTRA_CONTENT_SHA256, file.sha256)
                    putLong(EXTRA_KNOWN_DURATION_MS, ((details.durationSeconds ?: 0.0) * 1000).toLong())
                    putString(EXTRA_ALBUM_ID, details.albumId)
                    putString(EXTRA_ARTIST_ID, details.artistId)
                    putString(EXTRA_LIBRARY_ID, item.libraryId)
                    details.trackGainDb?.let { putDouble(EXTRA_TRACK_GAIN_DB, it) }
                    details.trackPeakDbtp?.let { putDouble(EXTRA_TRACK_PEAK_DBTP, it) }
                    details.albumGainDb?.let { putDouble(EXTRA_ALBUM_GAIN_DB, it) }
                    details.albumPeakDbtp?.let { putDouble(EXTRA_ALBUM_PEAK_DBTP, it) }
                    details.lyricsKind?.let { putString(EXTRA_LYRICS_KIND, it) }
                })
                .setTitle(item.title)
                .setArtist(details.artist)
                .setAlbumTitle(details.album)
                .setAlbumArtist(details.albumArtist ?: details.artist)
                .setTrackNumber(details.trackNumber)
                .setDiscNumber(details.discNumber)
                .setArtworkUri(item.coverUrl?.takeIf { it.isNotBlank() }?.let(Uri::parse))
                .setIsPlayable(true)
                .setIsBrowsable(false)
                .build(),
        )
        .build()
}

internal const val EXTRA_CONTENT_SHA256 = "contentSha256"
internal const val EXTRA_KNOWN_DURATION_MS = "knownDurationMs"
internal const val EXTRA_ALBUM_ID = "albumId"
internal const val EXTRA_ARTIST_ID = "artistId"
internal const val EXTRA_LIBRARY_ID = "libraryId"
internal const val EXTRA_TRACK_GAIN_DB = "trackGainDb"
internal const val EXTRA_TRACK_PEAK_DBTP = "trackPeakDbtp"
internal const val EXTRA_ALBUM_GAIN_DB = "albumGainDb"
internal const val EXTRA_ALBUM_PEAK_DBTP = "albumPeakDbtp"
internal const val EXTRA_LYRICS_KIND = "lyricsKind"

/** What a Play tap should do, given what is already queued. */
internal sealed interface PlayAction {
    /** The tapped track is the current one: pause it, or resume it. */
    data object Toggle : PlayAction
    /** The tapped track is already in the queue: jump to it. */
    data class SeekTo(val index: Int) : PlayAction
    /** Replace the queue with the requested tracks and start at [startIndex]. */
    data class Replace(val startIndex: Int) : PlayAction
}

/**
 * Tapping the playing track pauses it, tapping another track of the queued collection jumps to it,
 * and anything else replaces the queue. A collection play with no specific track (`startId` null)
 * resumes the collection when it is the one already queued.
 */
internal fun decidePlayAction(
    queuedIds: List<String>,
    currentId: String?,
    requestedIds: List<String>,
    startId: String?,
): PlayAction {
    if (requestedIds.isEmpty()) return PlayAction.Replace(0)
    val sameCollection = queuedIds.isNotEmpty() && queuedIds.toSet() == requestedIds.toSet()
    if (startId == null) {
        return if (sameCollection && currentId != null) PlayAction.Toggle else PlayAction.Replace(0)
    }
    if (sameCollection) {
        if (startId == currentId) return PlayAction.Toggle
        val index = queuedIds.indexOf(startId)
        if (index >= 0) return PlayAction.SeekTo(index)
    }
    return PlayAction.Replace(requestedIds.indexOf(startId).coerceAtLeast(0))
}

/** The queue as saved between service starts: track IDs, the current index, and its position. */
/** [playedAtMs] is when audio last played, so a queue left paused for days is not brought back. */
internal data class QueueSnapshot(val trackIds: List<String>, val index: Int, val positionMs: Long, val shuffle: Boolean, val repeatMode: Int, val playedAtMs: Long = 0) {
    fun isFresh(nowMs: Long): Boolean = nowMs - playedAtMs < IDLE_QUEUE_TIMEOUT_MS
}

/** A queue paused this long is closed: the mini player disappears and a fresh start does not restore it. */
internal const val IDLE_QUEUE_TIMEOUT_MS = 2 * 60 * 60 * 1000L

internal fun encodeQueueSnapshot(snapshot: QueueSnapshot): String = JSONObject()
    .put("tracks", JSONArray(snapshot.trackIds))
    .put("index", snapshot.index)
    .put("positionMs", snapshot.positionMs)
    .put("shuffle", snapshot.shuffle)
    .put("repeatMode", snapshot.repeatMode)
    .put("playedAtMs", snapshot.playedAtMs)
    .toString()

internal fun decodeQueueSnapshot(value: String?): QueueSnapshot? = runCatching {
    val json = JSONObject(value ?: return null)
    val tracks = json.getJSONArray("tracks")
    val ids = (0 until tracks.length()).map { tracks.getString(it) }.filter { it.isNotBlank() }
    if (ids.isEmpty()) return null
    QueueSnapshot(
        trackIds = ids,
        index = json.optInt("index").coerceIn(0, ids.lastIndex),
        positionMs = json.optLong("positionMs").coerceAtLeast(0),
        shuffle = json.optBoolean("shuffle"),
        repeatMode = json.optInt("repeatMode").coerceIn(0, 2),
        playedAtMs = json.optLong("playedAtMs"),
    )
}.getOrNull()

internal fun formatPlaybackTime(ms: Long): String {
    val total = (ms / 1000).coerceAtLeast(0)
    val hours = total / 3600
    val minutes = total % 3600 / 60
    val seconds = total % 60
    return if (hours > 0) "%d:%02d:%02d".format(hours, minutes, seconds) else "%d:%02d".format(minutes, seconds)
}
