package com.sblock.cloudshelf.data

import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.local.MusicFavoriteEntity
import com.sblock.cloudshelf.data.local.MusicPlayHistoryEntity
import com.sblock.cloudshelf.data.local.MusicPlaylistEntity
import com.sblock.cloudshelf.data.local.MusicPlaylistTrackEntity
import com.sblock.cloudshelf.data.local.MusicPlaylistWithTracks
import com.sblock.cloudshelf.data.local.MusicStateDao
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.withContext
import org.json.JSONArray
import java.time.Instant
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong

data class MusicState(
    val favorites: Set<String> = emptySet(),
    val playlists: List<MusicPlaylist> = emptyList(),
    val history: List<MusicPlayHistoryEntity> = emptyList(),
)

data class MusicPlaylist(val id: String, val name: String, val trackIds: List<String>, val createdAt: String, val updatedAt: String) {
    /** Created on this device while offline and not yet known to the server. */
    val isLocal: Boolean get() = id.startsWith(LOCAL_PLAYLIST_PREFIX)
}

internal const val LOCAL_PLAYLIST_PREFIX = "local-"

/**
 * Favorites, playlists, and play history. Every change lands in Room first and is replayed to the
 * server on the next refresh, so edits made offline stay visible and are not lost.
 */
class MusicStateRepository(private val api: CloudShelfApi, private val dao: MusicStateDao) {
    private val nextLocalHistoryId = AtomicLong(-System.currentTimeMillis())
    /** Local playlist IDs that a replay has exchanged for server IDs. */
    private val createdIds = java.util.concurrent.ConcurrentHashMap<String, String>()
    val state: Flow<MusicState> = combine(dao.observeFavorites(), dao.observePlaylists(), dao.observeHistory()) { favorites, playlists, history ->
        MusicState(favorites.toSet(), playlists.map(::toModel), history)
    }

    suspend fun refresh() = withContext(Dispatchers.IO) {
        dao.favoriteMutations().forEach { mutation ->
            api.setMusicFavorite(mutation.trackId, mutation.favorite)
            dao.removeFavoriteMutation(mutation.trackId, mutation.favorite, mutation.createdAt)
        }
        dao.historyMutations().forEach { mutation ->
            api.recordMusicHistory(mutation.trackId)
            dao.removeHistoryMutation(mutation.id, mutation.trackId)
        }
        replayPlaylistMutations()
        val remote = api.musicState()
        dao.replace(
            remote.favorites.map(::MusicFavoriteEntity),
            remote.playlists.map { MusicPlaylistEntity(it.id, it.name, it.createdAt, it.updatedAt) },
            remote.playlists.flatMap { playlist -> playlist.trackIds.mapIndexed { position, trackId -> MusicPlaylistTrackEntity(playlist.id, trackId, position) } },
            remote.history.map { MusicPlayHistoryEntity(it.id, it.trackId, it.playedAt) },
        )
    }

    /** Replays queued playlist edits in order. A failure leaves the rest queued for the next refresh. */
    private suspend fun replayPlaylistMutations() {
        var pending = dao.playlistMutations()
        while (pending.isNotEmpty()) {
            val mutation = pending.first()
            if (mutation.playlistId.startsWith(LOCAL_PLAYLIST_PREFIX) && mutation.kind != "create") {
                // Its create was dropped (deleted before it ever reached the server); nothing to send.
                dao.removePlaylistMutation(mutation.id)
            } else when (mutation.kind) {
                "create" -> {
                    val later = pending.drop(1).filter { it.playlistId == mutation.playlistId }
                    if (later.any { it.kind == "delete" }) {
                        // Created and deleted offline: never tell the server.
                        later.forEach { dao.removePlaylistMutation(it.id) }
                        dao.removePlaylistMutation(mutation.id)
                    } else {
                        val created = api.createMusicPlaylist(mutation.name.orEmpty().ifBlank { "Playlist" })
                        createdIds[mutation.playlistId] = created.id
                        dao.rewritePlaylistMutations(mutation.playlistId, created.id)
                        dao.removePlaylistMutation(mutation.id)
                    }
                }
                "rename" -> { api.renameMusicPlaylist(mutation.playlistId, mutation.name.orEmpty()); dao.removePlaylistMutation(mutation.id) }
                "delete" -> { api.deleteMusicPlaylist(mutation.playlistId); dao.removePlaylistMutation(mutation.id) }
                "tracks" -> { api.replaceMusicPlaylistTracks(mutation.playlistId, decodeTrackIds(mutation.trackIdsJson)); dao.removePlaylistMutation(mutation.id) }
                else -> dao.removePlaylistMutation(mutation.id)
            }
            pending = dao.playlistMutations()
        }
    }

    /** Favorite changes remain visible from Room if the server is temporarily unavailable. */
    suspend fun setFavorite(trackId: String, favorite: Boolean) = withContext(Dispatchers.IO) {
        dao.setFavoriteLocally(trackId, favorite, System.currentTimeMillis())
        syncQuietly()
    }

    suspend fun createPlaylist(name: String): MusicPlaylist = withContext(Dispatchers.IO) {
        val now = System.currentTimeMillis()
        val stamp = Instant.ofEpochMilli(now).toString()
        val local = MusicPlaylistEntity(LOCAL_PLAYLIST_PREFIX + UUID.randomUUID(), name.trim().ifBlank { "Playlist" }, stamp, stamp)
        dao.createPlaylistLocally(local, now)
        syncQuietly()
        MusicPlaylist(resolveId(local.id), local.name, emptyList(), stamp, stamp)
    }

    suspend fun recordHistory(trackId: String) = withContext(Dispatchers.IO) {
        dao.recordHistoryLocally(MusicPlayHistoryEntity(nextLocalHistoryId.decrementAndGet(), trackId, Instant.now().toString()))
        syncQuietly()
    }

    suspend fun renamePlaylist(id: String, name: String) = withContext(Dispatchers.IO) {
        dao.renamePlaylistLocally(resolveId(id), name.trim().ifBlank { "Playlist" }, System.currentTimeMillis())
        syncQuietly()
    }

    suspend fun deletePlaylist(id: String) = withContext(Dispatchers.IO) {
        dao.deletePlaylistLocally(resolveId(id), System.currentTimeMillis())
        syncQuietly()
    }

    suspend fun replacePlaylistTracks(id: String, trackIds: List<String>) = withContext(Dispatchers.IO) {
        dao.replacePlaylistTracksLocally(resolveId(id), trackIds.distinct(), System.currentTimeMillis())
        syncQuietly()
    }

    suspend fun addTrack(id: String, current: List<String>, trackId: String) = replacePlaylistTracks(id, current.filterNot { it == trackId } + trackId)
    suspend fun removeTrack(id: String, current: List<String>, trackId: String) = replacePlaylistTracks(id, current.filterNot { it == trackId })
    suspend fun moveTrack(id: String, current: List<String>, from: Int, to: Int) {
        if (from !in current.indices || to !in current.indices || from == to) return
        val values = current.toMutableList()
        values.add(to, values.removeAt(from))
        replacePlaylistTracks(id, values)
    }

    /** A local playlist ID may have been exchanged for a server ID by a sync since the caller read it. */
    private fun resolveId(id: String): String = createdIds[id] ?: id

    /** Edits are already in Room; a failed sync keeps them queued rather than surfacing an error. */
    private suspend fun syncQuietly() {
        runCatching { refresh() }
    }

    private fun toModel(value: MusicPlaylistWithTracks) = MusicPlaylist(
        value.playlist.id,
        value.playlist.name,
        value.tracks.sortedBy { it.position }.map { it.trackId },
        value.playlist.createdAt,
        value.playlist.updatedAt,
    )
}

internal fun decodeTrackIds(json: String?): List<String> = runCatching {
    val array = JSONArray(json ?: "[]")
    (0 until array.length()).map { array.getString(it) }.filter { it.isNotBlank() }.distinct()
}.getOrDefault(emptyList())
