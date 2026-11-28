package com.sblock.cloudshelf.data.local

import android.content.Context
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Embedded
import androidx.room.Entity
import androidx.room.ForeignKey
import androidx.room.Index
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Upsert
import androidx.room.Relation
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.room.Transaction
import kotlinx.coroutines.flow.Flow

@Entity(tableName = "libraries")
data class LibraryEntity(
    @androidx.room.PrimaryKey val id: String,
    val name: String,
    val type: String,
)

@Entity(
    tableName = "media_items",
    foreignKeys = [ForeignKey(entity = LibraryEntity::class, parentColumns = ["id"], childColumns = ["libraryId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("libraryId"), Index("type")],
)
data class MediaItemEntity(
    @androidx.room.PrimaryKey val id: String,
    val libraryId: String,
    val type: String,
    val title: String,
    val sortTitle: String,
    val summary: String?,
    val description: String?,
    val series: String?,
    val number: Double?,
    val downloadState: String = "REMOTE",
    val downloadProgress: Float = 0f,
    val downloadError: String? = null,
    val packageJson: String? = null,
    /** Epoch milliseconds when the item entered the server catalog, if known. */
    val addedAt: Long? = null,
)

@Entity(
    tableName = "media_files",
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["itemId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("itemId")],
)
data class MediaFileEntity(
    @androidx.room.PrimaryKey val id: String,
    val itemId: String,
    val role: String,
    val ordinal: Int,
    val relativePath: String,
    val name: String,
    val mediaType: String,
    val size: Long,
    val sha256: String,
    val contentUrl: String,
    val localUri: String? = null,
)

@Entity(
    tableName = "artwork",
    primaryKeys = ["itemId", "role", "ordinal"],
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["itemId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("itemId")],
)
data class ArtworkEntity(val itemId: String, val role: String, val ordinal: Int, val url: String)

@Entity(
    tableName = "game_details",
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["itemId"], onDelete = ForeignKey.CASCADE)],
)
data class GameEntity(
    @androidx.room.PrimaryKey val itemId: String,
    val platformId: String,
    val platformName: String,
    val launchType: String,
    val contentFileId: String,
    val suggestedCore: String?,
    val language: String? = null,
)

@Entity(
    tableName = "comic_details",
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["itemId"], onDelete = ForeignKey.CASCADE)],
)
data class ComicEntity(
    @androidx.room.PrimaryKey val itemId: String,
    val series: String?, val number: Double?, val volume: Int?, val publisher: String?,
    val year: Int?, val pageCount: Int?, val readingDirection: String?, val genres: String,
    val language: String? = null,
)

@Entity(
    tableName = "book_details",
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["itemId"], onDelete = ForeignKey.CASCADE)],
)
data class BookEntity(
    @androidx.room.PrimaryKey val itemId: String,
    val author: String?, val series: String?, val number: Double?, val publisher: String?,
    val published: String?, val language: String?, val isbn: String?, val genres: String,
    val pageCount: Int? = null,
)

@Entity(
    tableName = "music_details",
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["itemId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("artistId"), Index("albumId")],
)
data class MusicEntity(
    @androidx.room.PrimaryKey val itemId: String,
    val artist: String,
    val artistSort: String?,
    val artistId: String,
    val album: String,
    val albumSort: String?,
    val albumId: String,
    val albumArtist: String?,
    val trackNumber: Int?,
    val trackTotal: Int?,
    val discNumber: Int?,
    val discTotal: Int?,
    val year: Int?,
    val date: String?,
    val genres: String,
    val durationSeconds: Double?,
    val codec: String?,
    val trackGainDb: Double? = null,
    val trackPeakDbtp: Double? = null,
    val albumGainDb: Double? = null,
    val albumPeakDbtp: Double? = null,
    val lyricsKind: String? = null,
)

@Entity(
    tableName = "anime_details",
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["itemId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("seriesId"), Index("seasonId")],
)
data class AnimeEntity(
    @androidx.room.PrimaryKey val itemId: String,
    val kind: String, val series: String, val seriesId: String, val season: Int, val seasonId: String,
    val episode: Int, val episodeEnd: Int?, val episodeTitle: String?, val year: Int?,
    val durationSeconds: Double?, val container: String?, val videoCodec: String?,
    val audioLanguages: String, val subtitleLanguages: String,
)

@Entity(
    tableName = "video_watch_state",
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["itemId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("updatedAt")],
)
data class VideoWatchStateEntity(
    @androidx.room.PrimaryKey val itemId: String,
    val fileSha256: String, val positionSeconds: Double, val durationSeconds: Double,
    val completed: Boolean, val revision: Long, val updatedAt: String, val dirty: Boolean,
)

@Entity(
    tableName = "notebook_details",
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["itemId"], onDelete = ForeignKey.CASCADE)],
)
data class NotebookEntity(
    @androidx.room.PrimaryKey val itemId: String,
    val description: String?,
    val coverColor: String,
    val coverStyle: String,
    val bindingStyle: String,
    val pageWidthMm: Float,
    val pageHeightMm: Float,
    val paperStyle: String,
    val lineSpacingMm: Float,
    val pageCount: Int,
    val revision: Int,
    val updatedAt: String,
)

@Entity(
    tableName = "notebook_page_drafts",
    primaryKeys = ["notebookId", "pageIndex"],
    indices = [Index("notebookId")],
)
data class NotebookPageDraftEntity(
    val notebookId: String,
    val pageIndex: Int,
    val pageJson: String,
    val serverRevision: Int,
    val serverEtag: String,
    val dirty: Boolean,
    val updatedAt: Long,
)

@Entity(tableName = "reader_progress", primaryKeys = ["itemId", "fileSha256"])
data class ReaderProgressEntity(
    val itemId: String,
    val fileSha256: String,
    val manifestVersion: Int,
    val pageIndex: Int,
    val withinPageFraction: Double,
    val mode: String,
    val directionOverride: String?,
    val updatedAt: Long,
)

@Entity(tableName = "music_favorites", foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)])
data class MusicFavoriteEntity(@androidx.room.PrimaryKey val trackId: String)

@Entity(tableName = "music_favorite_mutations", foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)])
data class MusicFavoriteMutationEntity(@androidx.room.PrimaryKey val trackId: String, val favorite: Boolean, val createdAt: Long)

@Entity(tableName = "music_playlists")
data class MusicPlaylistEntity(@androidx.room.PrimaryKey val id: String, val name: String, val createdAt: String, val updatedAt: String)

@Entity(
    tableName = "music_playlist_tracks",
    primaryKeys = ["playlistId", "trackId"],
    foreignKeys = [
        ForeignKey(entity = MusicPlaylistEntity::class, parentColumns = ["id"], childColumns = ["playlistId"], onDelete = ForeignKey.CASCADE),
        ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE),
    ],
    indices = [Index("playlistId"), Index("trackId"), Index(value = ["playlistId", "position"], unique = true)],
)
data class MusicPlaylistTrackEntity(val playlistId: String, val trackId: String, val position: Int)

@Entity(
    tableName = "music_play_history",
    foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)],
    indices = [Index("trackId"), Index("playedAt")],
)
data class MusicPlayHistoryEntity(@androidx.room.PrimaryKey val id: Long, val trackId: String, val playedAt: String)

@Entity(tableName = "music_history_mutations", foreignKeys = [ForeignKey(entity = MediaItemEntity::class, parentColumns = ["id"], childColumns = ["trackId"], onDelete = ForeignKey.CASCADE)], indices = [Index("trackId")])
data class MusicHistoryMutationEntity(@androidx.room.PrimaryKey val id: Long, val trackId: String, val playedAt: String)

/**
 * A playlist edit made while the server was unreachable, replayed in order on the next refresh.
 * `kind` is create, rename, delete, or tracks. A playlist created offline carries a `local-` ID until
 * the server assigns one, and later mutations on it are rewritten to the server ID at replay.
 */
@Entity(tableName = "music_playlist_mutations", indices = [Index("playlistId")])
data class MusicPlaylistMutationEntity(
    @androidx.room.PrimaryKey(autoGenerate = true) val id: Long = 0,
    val kind: String,
    val playlistId: String,
    val name: String?,
    val trackIdsJson: String?,
    val createdAt: Long,
)

@Entity(tableName = "activity_sessions", indices = [Index("itemId"), Index("startedAt"), Index("updatedAt"), Index("dirty")])
data class ActivitySessionEntity(
    @androidx.room.PrimaryKey val id: String,
    val itemId: String,
    val itemTitle: String,
    val itemCoverUrl: String?,
    val kind: String,
    val startedAt: Long,
    val endedAt: Long,
    val timezoneOffsetMinutes: Int,
    val activeSeconds: Long,
    val source: String,
    val deviceId: String,
    val note: String,
    val createdAt: Long,
    val updatedAt: Long,
    val deletedAt: Long?,
    val revision: Long,
    val dirty: Boolean,
)

data class MusicPlaylistWithTracks(
    @Embedded val playlist: MusicPlaylistEntity,
    @Relation(parentColumn = "id", entityColumn = "playlistId") val tracks: List<MusicPlaylistTrackEntity>,
)

data class ItemAggregate(
    @androidx.room.Embedded val item: MediaItemEntity,
    @androidx.room.Relation(parentColumn = "id", entityColumn = "itemId") val files: List<MediaFileEntity>,
    @androidx.room.Relation(parentColumn = "id", entityColumn = "itemId") val artwork: List<ArtworkEntity>,
    @androidx.room.Relation(parentColumn = "id", entityColumn = "itemId") val game: GameEntity?,
    @androidx.room.Relation(parentColumn = "id", entityColumn = "itemId") val comic: ComicEntity?,
    @androidx.room.Relation(parentColumn = "id", entityColumn = "itemId") val book: BookEntity?,
    @androidx.room.Relation(parentColumn = "id", entityColumn = "itemId") val music: MusicEntity?,
    @androidx.room.Relation(parentColumn = "id", entityColumn = "itemId") val anime: AnimeEntity?,
    @androidx.room.Relation(parentColumn = "id", entityColumn = "itemId") val notebook: NotebookEntity?,
)

@Dao
interface CatalogDao {
    @Query("SELECT * FROM libraries ORDER BY name")
    fun observeLibraries(): Flow<List<LibraryEntity>>

    @Transaction
    @Query("SELECT * FROM media_items WHERE libraryId=:libraryId ORDER BY sortTitle COLLATE NOCASE")
    fun observeLibrary(libraryId: String): Flow<List<ItemAggregate>>

    @Transaction
    @Query("SELECT * FROM media_items ORDER BY sortTitle COLLATE NOCASE")
    fun observeAllItems(): Flow<List<ItemAggregate>>

    @Transaction
    @Query("SELECT * FROM media_items WHERE id=:id")
    fun observeItem(id: String): Flow<ItemAggregate?>

    @Transaction
    @Query("SELECT * FROM media_items WHERE id=:id")
    suspend fun item(id: String): ItemAggregate?

    @Query("SELECT * FROM media_files WHERE id=:id")
    suspend fun file(id: String): MediaFileEntity?

    @Query("SELECT * FROM media_files WHERE itemId=:itemId ORDER BY ordinal")
    suspend fun files(itemId: String): List<MediaFileEntity>

    @Query("SELECT * FROM media_files")
    suspend fun allFiles(): List<MediaFileEntity>

    @Query("SELECT * FROM media_files WHERE itemId IN (SELECT id FROM media_items WHERE libraryId=:libraryId)")
    suspend fun localFiles(libraryId: String): List<MediaFileEntity>

    @Query("SELECT * FROM media_items WHERE libraryId=:libraryId")
    suspend fun localItems(libraryId: String): List<MediaItemEntity>

    @Upsert
    suspend fun putLibraries(values: List<LibraryEntity>)

    @Upsert
    suspend fun putItems(values: List<MediaItemEntity>)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putFiles(values: List<MediaFileEntity>)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putArtwork(values: List<ArtworkEntity>)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putGames(values: List<GameEntity>)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putComics(values: List<ComicEntity>)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putBooks(values: List<BookEntity>)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putMusic(values: List<MusicEntity>)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putAnime(values: List<AnimeEntity>)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putNotebooks(values: List<NotebookEntity>)

    @Query("DELETE FROM media_items WHERE libraryId=:libraryId AND id NOT IN (:ids)")
    suspend fun removeMissingItems(libraryId: String, ids: List<String>)

    @Query("DELETE FROM media_items WHERE libraryId=:libraryId")
    suspend fun removeAllItems(libraryId: String)

    @Query("DELETE FROM libraries WHERE id NOT IN (:ids)")
    suspend fun removeMissingLibraries(ids: List<String>)

    @Query("DELETE FROM libraries")
    suspend fun removeAllLibraries()

    @Transaction
    suspend fun reconcileLibraries(ids: List<String>) {
        if (ids.isEmpty()) removeAllLibraries() else removeMissingLibraries(ids)
    }

    @Query("DELETE FROM media_files WHERE itemId=:itemId")
    suspend fun clearFiles(itemId: String)

    @Query("DELETE FROM artwork WHERE itemId=:itemId")
    suspend fun clearArtwork(itemId: String)

    @Query("DELETE FROM game_details WHERE itemId=:itemId")
    suspend fun clearGame(itemId: String)

    @Query("DELETE FROM comic_details WHERE itemId=:itemId")
    suspend fun clearComic(itemId: String)

    @Query("DELETE FROM book_details WHERE itemId=:itemId")
    suspend fun clearBook(itemId: String)

    @Query("DELETE FROM music_details WHERE itemId=:itemId")
    suspend fun clearMusic(itemId: String)

    @Query("DELETE FROM anime_details WHERE itemId=:itemId")
    suspend fun clearAnime(itemId: String)

    @Query("DELETE FROM notebook_details WHERE itemId=:itemId")
    suspend fun clearNotebook(itemId: String)

    @Query("UPDATE media_items SET downloadState=:state, downloadProgress=:progress, downloadError=:error WHERE id=:itemId")
    suspend fun setDownloadState(itemId: String, state: String, progress: Float, error: String? = null)

    @Query("UPDATE media_files SET localUri=:uri WHERE id=:fileId")
    suspend fun setLocalUri(fileId: String, uri: String?)

    @Transaction
    suspend fun publishDownloadedComic(
        itemId: String,
        expectedFiles: List<MediaFileEntity>,
        fileId: String,
        localUri: String,
        requireVerifying: Boolean = false,
    ): Boolean {
        if (!sameFileIdentitySet(expectedFiles, files(itemId))) return false
        if (requireVerifying && item(itemId)?.item?.downloadState != "VERIFYING") return false
        if (expectedFiles.none { it.id == fileId } || localUri.isBlank()) return false
        setLocalUri(fileId, localUri)
        setDownloadState(itemId, "CACHED", 1f)
        return true
    }

    @Transaction
    suspend fun clearDownloadedComic(itemId: String, expectedFiles: List<MediaFileEntity>, fileId: String): Boolean {
        if (!sameFileIdentitySet(expectedFiles, files(itemId))) return false
        setLocalUri(fileId, null)
        setDownloadState(itemId, "REMOTE", 0f)
        return true
    }

    @Transaction
    suspend fun queueComicDownload(itemId: String, expectedFiles: List<MediaFileEntity>): Boolean {
        if (!sameFileIdentitySet(expectedFiles, files(itemId))) return false
        setDownloadState(itemId, "QUEUED", 0f)
        return true
    }

    @Transaction
    suspend fun setDownloadStateIfCurrent(
        itemId: String,
        expectedFiles: List<MediaFileEntity>,
        state: String,
        progress: Float,
        error: String? = null,
    ): Boolean {
        if (!sameFileIdentitySet(expectedFiles, files(itemId))) return false
        setDownloadState(itemId, state, progress, error)
        return true
    }

    @Transaction
    suspend fun setComicDownloadStateIfActive(
        itemId: String,
        expectedFiles: List<MediaFileEntity>,
        state: String,
        progress: Float,
        error: String? = null,
    ): Boolean {
        if (!sameFileIdentitySet(expectedFiles, files(itemId))) return false
        if (item(itemId)?.item?.downloadState !in setOf("QUEUED", "DOWNLOADING", "VERIFYING")) return false
        setDownloadState(itemId, state, progress, error)
        return true
    }

    @Transaction
    suspend fun publishDownloadedBookPackage(
        itemId: String,
        expectedFiles: List<MediaFileEntity>,
        primaryFileId: String,
        localUris: Map<String, String>,
    ): Boolean {
        if (!sameFileIdentitySet(expectedFiles, files(itemId))) return false
        if (item(itemId)?.item?.downloadState != "VERIFYING") return false
        val expectedIds = expectedFiles.mapTo(mutableSetOf()) { it.id }
        val requiredIds = expectedFiles.filter { it.id == primaryFileId || it.role == "narration" }.mapTo(mutableSetOf()) { it.id }
        if (!localUris.keys.containsAll(requiredIds) || localUris.keys.any { it !in expectedIds } || localUris.values.any { it.isBlank() }) return false
        localUris.forEach { (fileId, localUri) -> setLocalUri(fileId, localUri) }
        setDownloadState(itemId, "CACHED", 1f)
        return true
    }

    @Transaction
    suspend fun removeDownloadedBook(itemId: String, expectedFiles: List<MediaFileEntity>, fileId: String): Boolean {
        if (!sameFileIdentitySet(expectedFiles, files(itemId)) || expectedFiles.none { it.id == fileId }) return false
        expectedFiles.forEach { setLocalUri(it.id, null) }
        setDownloadState(itemId, "REMOTE", 0f)
        return true
    }

    @Transaction
    suspend fun publishDownloadedMusic(itemId: String, expectedFile: MediaFileEntity, localUri: String): Boolean {
        val current = file(expectedFile.id) ?: return false
        if (current.itemId != itemId || current.size != expectedFile.size || !current.sha256.equals(expectedFile.sha256, true)) return false
        if (item(itemId)?.item?.downloadState != "VERIFYING" || localUri.isBlank()) return false
        setLocalUri(expectedFile.id, localUri)
        setDownloadState(itemId, "CACHED", 1f)
        return true
    }

    @Transaction
    suspend fun removeDownloadedMusic(itemId: String, expectedFile: MediaFileEntity): Boolean {
        val current = file(expectedFile.id) ?: return false
        if (current.itemId != itemId || current.size != expectedFile.size || !current.sha256.equals(expectedFile.sha256, true)) return false
        setLocalUri(expectedFile.id, null)
        setDownloadState(itemId, "REMOTE", 0f)
        return true
    }

    @Transaction
    suspend fun publishDownloadedFiles(
        itemId: String,
        expectedFiles: List<MediaFileEntity>,
        localUris: Map<String, String>,
    ): Boolean {
        val currentFiles = files(itemId)
        if (!sameFileIdentitySet(expectedFiles, currentFiles)) return false
        if (item(itemId)?.item?.downloadState != "VERIFYING") return false
        if (localUris.keys != expectedFiles.mapTo(mutableSetOf()) { it.id } || localUris.values.any { it.isBlank() }) return false
        currentFiles.forEach { setLocalUri(it.id, localUris.getValue(it.id)) }
        setDownloadState(itemId, "CACHED", 1f)
        return true
    }

    @Transaction
    suspend fun replaceLibrary(
        library: LibraryEntity,
        items: List<MediaItemEntity>,
        files: List<MediaFileEntity>,
        artwork: List<ArtworkEntity>,
        games: List<GameEntity>,
        comics: List<ComicEntity>,
        books: List<BookEntity>,
        notebooks: List<NotebookEntity> = emptyList(),
        music: List<MusicEntity> = emptyList(),
        anime: List<AnimeEntity> = emptyList(),
    ) {
        val oldItems = localItems(library.id).associateBy { it.id }
        val oldFiles = localFiles(library.id)
        val reconciled = reconcileCatalogCache(items, files, oldItems, oldFiles)
        putLibraries(listOf(library))
        putItems(reconciled.items)
        for (item in items) {
            clearFiles(item.id)
            clearArtwork(item.id)
            clearGame(item.id)
            clearComic(item.id)
            clearBook(item.id)
            clearMusic(item.id)
            clearAnime(item.id)
            clearNotebook(item.id)
        }
        putFiles(reconciled.files)
        putArtwork(artwork)
        putGames(games)
        putComics(comics)
        putBooks(books)
        putMusic(music)
        putAnime(anime)
        putNotebooks(notebooks)
        if (items.isEmpty()) removeAllItems(library.id) else removeMissingItems(library.id, items.map { it.id })
    }
}

@Dao
interface NotebookPageDao {
    @Query("SELECT * FROM notebook_page_drafts WHERE notebookId=:notebookId AND pageIndex=:pageIndex LIMIT 1")
    suspend fun page(notebookId: String, pageIndex: Int): NotebookPageDraftEntity?

    @Query("SELECT * FROM notebook_page_drafts WHERE notebookId=:notebookId AND pageIndex=:pageIndex LIMIT 1")
    fun observePage(notebookId: String, pageIndex: Int): Flow<NotebookPageDraftEntity?>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun put(value: NotebookPageDraftEntity)

    @Transaction
    suspend fun saveCompletedStroke(notebookId: String, pageIndex: Int, pageJson: String, now: Long) {
        val current = page(notebookId, pageIndex)
        put(
            NotebookPageDraftEntity(
                notebookId = notebookId,
                pageIndex = pageIndex,
                pageJson = pageJson,
                serverRevision = current?.serverRevision ?: 0,
                serverEtag = current?.serverEtag.orEmpty(),
                dirty = true,
                updatedAt = maxOf(now, (current?.updatedAt ?: 0L) + 1L),
            ),
        )
    }
}

@Dao
interface MusicStateDao {
    @Query("SELECT trackId FROM music_favorites ORDER BY trackId")
    fun observeFavorites(): Flow<List<String>>

    @Transaction
    @Query("SELECT * FROM music_playlists ORDER BY createdAt, id")
    fun observePlaylists(): Flow<List<MusicPlaylistWithTracks>>

    @Query("SELECT * FROM music_play_history ORDER BY playedAt DESC, id DESC LIMIT 500")
    fun observeHistory(): Flow<List<MusicPlayHistoryEntity>>

    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun putFavorite(value: MusicFavoriteEntity)
    @Query("DELETE FROM music_favorites WHERE trackId=:trackId") suspend fun removeFavorite(trackId: String)
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun putFavoriteMutation(value: MusicFavoriteMutationEntity)
    @Query("SELECT * FROM music_favorite_mutations ORDER BY createdAt, trackId") suspend fun favoriteMutations(): List<MusicFavoriteMutationEntity>
    @Query("DELETE FROM music_favorite_mutations WHERE trackId=:trackId AND favorite=:favorite AND createdAt=:createdAt")
    suspend fun removeFavoriteMutation(trackId: String, favorite: Boolean, createdAt: Long)

    @Transaction
    suspend fun setFavoriteLocally(trackId: String, favorite: Boolean, now: Long) {
        if (favorite) putFavorite(MusicFavoriteEntity(trackId)) else removeFavorite(trackId)
        putFavoriteMutation(MusicFavoriteMutationEntity(trackId, favorite, now))
    }
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun putFavoriteRows(values: List<MusicFavoriteEntity>)
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun putPlaylists(values: List<MusicPlaylistEntity>)
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun putPlaylistTracks(values: List<MusicPlaylistTrackEntity>)
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun putHistory(values: List<MusicPlayHistoryEntity>)
    @Insert(onConflict = OnConflictStrategy.REPLACE) suspend fun putHistoryMutation(value: MusicHistoryMutationEntity)
    @Query("SELECT * FROM music_history_mutations ORDER BY playedAt, id") suspend fun historyMutations(): List<MusicHistoryMutationEntity>
    @Query("DELETE FROM music_history_mutations WHERE id=:id AND trackId=:trackId") suspend fun removeHistoryMutation(id: Long, trackId: String)

    @Transaction
    suspend fun recordHistoryLocally(value: MusicPlayHistoryEntity) {
        putHistory(listOf(value))
        putHistoryMutation(MusicHistoryMutationEntity(value.id, value.trackId, value.playedAt))
    }
    @Insert suspend fun putPlaylistMutation(value: MusicPlaylistMutationEntity): Long
    @Query("SELECT * FROM music_playlist_mutations ORDER BY createdAt, id") suspend fun playlistMutations(): List<MusicPlaylistMutationEntity>
    @Query("DELETE FROM music_playlist_mutations WHERE id=:id") suspend fun removePlaylistMutation(id: Long)
    @Query("UPDATE music_playlist_mutations SET playlistId=:serverId WHERE playlistId=:localId") suspend fun rewritePlaylistMutations(localId: String, serverId: String)
    @Query("UPDATE music_playlists SET name=:name, updatedAt=:updatedAt WHERE id=:id") suspend fun renamePlaylistRow(id: String, name: String, updatedAt: String)
    @Query("DELETE FROM music_playlists WHERE id=:id") suspend fun deletePlaylistRow(id: String)
    @Query("DELETE FROM music_playlist_tracks WHERE playlistId=:id") suspend fun clearPlaylistTracksOf(id: String)
    @Query("SELECT * FROM music_playlists WHERE id=:id LIMIT 1") suspend fun playlistRow(id: String): MusicPlaylistEntity?

    @Transaction
    suspend fun createPlaylistLocally(playlist: MusicPlaylistEntity, now: Long) {
        putPlaylists(listOf(playlist))
        putPlaylistMutation(MusicPlaylistMutationEntity(kind = "create", playlistId = playlist.id, name = playlist.name, trackIdsJson = null, createdAt = now))
    }

    @Transaction
    suspend fun renamePlaylistLocally(id: String, name: String, now: Long) {
        renamePlaylistRow(id, name, java.time.Instant.ofEpochMilli(now).toString())
        putPlaylistMutation(MusicPlaylistMutationEntity(kind = "rename", playlistId = id, name = name, trackIdsJson = null, createdAt = now))
    }

    @Transaction
    suspend fun deletePlaylistLocally(id: String, now: Long) {
        clearPlaylistTracksOf(id)
        deletePlaylistRow(id)
        putPlaylistMutation(MusicPlaylistMutationEntity(kind = "delete", playlistId = id, name = null, trackIdsJson = null, createdAt = now))
    }

    @Transaction
    suspend fun replacePlaylistTracksLocally(id: String, trackIds: List<String>, now: Long) {
        clearPlaylistTracksOf(id)
        putPlaylistTracks(trackIds.mapIndexed { position, trackId -> MusicPlaylistTrackEntity(id, trackId, position) })
        putPlaylistMutation(MusicPlaylistMutationEntity(kind = "tracks", playlistId = id, name = null, trackIdsJson = org.json.JSONArray(trackIds).toString(), createdAt = now))
    }

    @Query("DELETE FROM music_favorites") suspend fun clearFavorites()
    @Query("DELETE FROM music_playlist_tracks") suspend fun clearPlaylistTracks()
    @Query("DELETE FROM music_playlists") suspend fun clearPlaylists()
    @Query("DELETE FROM music_play_history") suspend fun clearHistory()

    @Transaction
    suspend fun replace(favorites: List<MusicFavoriteEntity>, playlists: List<MusicPlaylistEntity>, tracks: List<MusicPlaylistTrackEntity>, history: List<MusicPlayHistoryEntity>) {
        clearFavorites(); clearPlaylistTracks(); clearPlaylists(); clearHistory()
        putFavoriteRows(favorites); putPlaylists(playlists); putPlaylistTracks(tracks); putHistory(history)
        favoriteMutations().forEach { pending -> if (pending.favorite) putFavorite(MusicFavoriteEntity(pending.trackId)) else removeFavorite(pending.trackId) }
        putHistory(historyMutations().map { MusicPlayHistoryEntity(it.id, it.trackId, it.playedAt) })
    }
}

@Dao
interface ActivityDao {
    @Query("SELECT * FROM activity_sessions ORDER BY startedAt DESC, id")
    fun observeAll(): Flow<List<ActivitySessionEntity>>

    @Query("SELECT * FROM activity_sessions WHERE itemId=:itemId AND deletedAt IS NULL ORDER BY startedAt DESC, id")
    fun observeItem(itemId: String): Flow<List<ActivitySessionEntity>>

    @Query("SELECT * FROM activity_sessions WHERE dirty=1 ORDER BY updatedAt, id")
    suspend fun pending(): List<ActivitySessionEntity>

    @Query("SELECT * FROM activity_sessions WHERE id=:id LIMIT 1")
    suspend fun session(id: String): ActivitySessionEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun put(value: ActivitySessionEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putAll(values: List<ActivitySessionEntity>)

    @Query("DELETE FROM activity_sessions WHERE dirty=0")
    suspend fun clearSynced()

    @Transaction
    suspend fun reconcile(remote: List<ActivitySessionEntity>) {
        val local = pending()
        clearSynced()
        putAll(remote)
        putAll(local)
    }
}

@Dao
interface VideoStateDao {
    @Query("SELECT * FROM video_watch_state ORDER BY updatedAt DESC, itemId")
    fun observe(): Flow<List<VideoWatchStateEntity>>

    @Query("SELECT * FROM video_watch_state WHERE itemId=:itemId LIMIT 1")
    suspend fun state(itemId: String): VideoWatchStateEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun put(value: VideoWatchStateEntity)

    @Query("SELECT EXISTS(SELECT 1 FROM media_items WHERE id=:itemId)")
    suspend fun itemExists(itemId: String): Boolean

    @Transaction
    suspend fun putIfItemExists(value: VideoWatchStateEntity): Boolean {
        if (!itemExists(value.itemId)) return false
        put(value)
        return true
    }

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun putAll(values: List<VideoWatchStateEntity>)

    @Query("DELETE FROM video_watch_state WHERE dirty=0")
    suspend fun clearSynced()

    @Query("SELECT * FROM video_watch_state WHERE dirty=1 ORDER BY updatedAt, itemId")
    suspend fun pending(): List<VideoWatchStateEntity>

    @Transaction
    suspend fun reconcile(remote: List<VideoWatchStateEntity>, pending: List<VideoWatchStateEntity>) {
        clearSynced()
        remote.forEach { putIfItemExists(it) }
        pending.forEach { putIfItemExists(it) }
    }
}

@Dao
interface ReaderProgressDao {
    @Insert(onConflict = OnConflictStrategy.REPLACE)
    fun put(value: ReaderProgressEntity)

    @Query("SELECT * FROM reader_progress WHERE itemId=:itemId AND fileSha256=:fileSha256 LIMIT 1")
    fun progress(itemId: String, fileSha256: String): ReaderProgressEntity?

    @Query("SELECT * FROM reader_progress WHERE itemId=:itemId ORDER BY updatedAt DESC, fileSha256 COLLATE BINARY ASC LIMIT 1")
    fun latest(itemId: String): ReaderProgressEntity?

    @Query("SELECT sha256 FROM media_files WHERE itemId=:itemId AND role='primary' ORDER BY ordinal LIMIT 1")
    fun currentPrimarySha(itemId: String): String?
}

@Database(
    entities = [LibraryEntity::class, MediaItemEntity::class, MediaFileEntity::class, ArtworkEntity::class, GameEntity::class, ComicEntity::class, BookEntity::class, MusicEntity::class, AnimeEntity::class, VideoWatchStateEntity::class, NotebookEntity::class, NotebookPageDraftEntity::class, ReaderProgressEntity::class, MusicFavoriteEntity::class, MusicFavoriteMutationEntity::class, MusicPlaylistEntity::class, MusicPlaylistTrackEntity::class, MusicPlayHistoryEntity::class, MusicHistoryMutationEntity::class, MusicPlaylistMutationEntity::class, ActivitySessionEntity::class],
    version = 13,
    exportSchema = true,
)
abstract class CloudShelfDatabase : RoomDatabase() {
    abstract fun catalogDao(): CatalogDao
    abstract fun notebookPageDao(): NotebookPageDao
    abstract fun readerProgressDao(): ReaderProgressDao
    abstract fun musicStateDao(): MusicStateDao
    abstract fun videoStateDao(): VideoStateDao
    abstract fun activityDao(): ActivityDao

    companion object {
        @Volatile private var instance: CloudShelfDatabase? = null
        val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("CREATE TABLE IF NOT EXISTS `comic_details` (`itemId` TEXT NOT NULL, `series` TEXT, `number` REAL, `volume` INTEGER, `publisher` TEXT, `year` INTEGER, `pageCount` INTEGER, `readingDirection` TEXT, `genres` TEXT NOT NULL, PRIMARY KEY(`itemId`), FOREIGN KEY(`itemId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE TABLE IF NOT EXISTS `book_details` (`itemId` TEXT NOT NULL, `author` TEXT, `series` TEXT, `number` REAL, `publisher` TEXT, `published` TEXT, `language` TEXT, `isbn` TEXT, `genres` TEXT NOT NULL, PRIMARY KEY(`itemId`), FOREIGN KEY(`itemId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
            }
        }
        val MIGRATION_2_3 = object : Migration(2, 3) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("CREATE TABLE IF NOT EXISTS `reader_progress` (`itemId` TEXT NOT NULL, `fileSha256` TEXT NOT NULL, `manifestVersion` INTEGER NOT NULL, `pageIndex` INTEGER NOT NULL, `withinPageFraction` REAL NOT NULL, `mode` TEXT NOT NULL, `directionOverride` TEXT, `updatedAt` INTEGER NOT NULL, PRIMARY KEY(`itemId`, `fileSha256`))")
            }
        }
        val MIGRATION_3_4 = object : Migration(3, 4) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `game_details` ADD COLUMN `language` TEXT")
                db.execSQL("ALTER TABLE `comic_details` ADD COLUMN `language` TEXT")
            }
        }
        val MIGRATION_4_5 = object : Migration(4, 5) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("CREATE TABLE IF NOT EXISTS `notebook_details` (`itemId` TEXT NOT NULL, `description` TEXT, `coverColor` TEXT NOT NULL, `coverStyle` TEXT NOT NULL, `bindingStyle` TEXT NOT NULL, `pageWidthMm` REAL NOT NULL, `pageHeightMm` REAL NOT NULL, `paperStyle` TEXT NOT NULL, `lineSpacingMm` REAL NOT NULL, `pageCount` INTEGER NOT NULL, `revision` INTEGER NOT NULL, `updatedAt` TEXT NOT NULL, PRIMARY KEY(`itemId`), FOREIGN KEY(`itemId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE TABLE IF NOT EXISTS `notebook_page_drafts` (`notebookId` TEXT NOT NULL, `pageIndex` INTEGER NOT NULL, `pageJson` TEXT NOT NULL, `serverRevision` INTEGER NOT NULL, `serverEtag` TEXT NOT NULL, `dirty` INTEGER NOT NULL, `updatedAt` INTEGER NOT NULL, PRIMARY KEY(`notebookId`, `pageIndex`))")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_notebook_page_drafts_notebookId` ON `notebook_page_drafts` (`notebookId`)")
            }
        }
        val MIGRATION_5_6 = object : Migration(5, 6) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("CREATE TABLE IF NOT EXISTS `music_details` (`itemId` TEXT NOT NULL, `artist` TEXT NOT NULL, `artistSort` TEXT, `artistId` TEXT NOT NULL, `album` TEXT NOT NULL, `albumSort` TEXT, `albumId` TEXT NOT NULL, `albumArtist` TEXT, `trackNumber` INTEGER, `trackTotal` INTEGER, `discNumber` INTEGER, `discTotal` INTEGER, `year` INTEGER, `date` TEXT, `genres` TEXT NOT NULL, `durationSeconds` REAL, `codec` TEXT, PRIMARY KEY(`itemId`), FOREIGN KEY(`itemId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_music_details_artistId` ON `music_details` (`artistId`)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_music_details_albumId` ON `music_details` (`albumId`)")
            }
        }
        val MIGRATION_6_7 = object : Migration(6, 7) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("CREATE TABLE IF NOT EXISTS `music_favorites` (`trackId` TEXT NOT NULL, PRIMARY KEY(`trackId`), FOREIGN KEY(`trackId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE TABLE IF NOT EXISTS `music_favorite_mutations` (`trackId` TEXT NOT NULL, `favorite` INTEGER NOT NULL, `createdAt` INTEGER NOT NULL, PRIMARY KEY(`trackId`), FOREIGN KEY(`trackId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE TABLE IF NOT EXISTS `music_playlists` (`id` TEXT NOT NULL, `name` TEXT NOT NULL, `createdAt` TEXT NOT NULL, `updatedAt` TEXT NOT NULL, PRIMARY KEY(`id`))")
                db.execSQL("CREATE TABLE IF NOT EXISTS `music_playlist_tracks` (`playlistId` TEXT NOT NULL, `trackId` TEXT NOT NULL, `position` INTEGER NOT NULL, PRIMARY KEY(`playlistId`, `trackId`), FOREIGN KEY(`playlistId`) REFERENCES `music_playlists`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE, FOREIGN KEY(`trackId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_music_playlist_tracks_playlistId` ON `music_playlist_tracks` (`playlistId`)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_music_playlist_tracks_trackId` ON `music_playlist_tracks` (`trackId`)")
                db.execSQL("CREATE UNIQUE INDEX IF NOT EXISTS `index_music_playlist_tracks_playlistId_position` ON `music_playlist_tracks` (`playlistId`, `position`)")
                db.execSQL("CREATE TABLE IF NOT EXISTS `music_play_history` (`id` INTEGER NOT NULL, `trackId` TEXT NOT NULL, `playedAt` TEXT NOT NULL, PRIMARY KEY(`id`), FOREIGN KEY(`trackId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_music_play_history_trackId` ON `music_play_history` (`trackId`)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_music_play_history_playedAt` ON `music_play_history` (`playedAt`)")
                db.execSQL("CREATE TABLE IF NOT EXISTS `music_history_mutations` (`id` INTEGER NOT NULL, `trackId` TEXT NOT NULL, `playedAt` TEXT NOT NULL, PRIMARY KEY(`id`), FOREIGN KEY(`trackId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_music_history_mutations_trackId` ON `music_history_mutations` (`trackId`)")
            }
        }
        val MIGRATION_7_8 = object : Migration(7, 8) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("CREATE TABLE IF NOT EXISTS `anime_details` (`itemId` TEXT NOT NULL, `kind` TEXT NOT NULL, `series` TEXT NOT NULL, `seriesId` TEXT NOT NULL, `season` INTEGER NOT NULL, `seasonId` TEXT NOT NULL, `episode` INTEGER NOT NULL, `episodeEnd` INTEGER, `episodeTitle` TEXT, `year` INTEGER, `durationSeconds` REAL, `container` TEXT, `videoCodec` TEXT, `audioLanguages` TEXT NOT NULL, `subtitleLanguages` TEXT NOT NULL, PRIMARY KEY(`itemId`), FOREIGN KEY(`itemId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_anime_details_seriesId` ON `anime_details` (`seriesId`)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_anime_details_seasonId` ON `anime_details` (`seasonId`)")
                db.execSQL("CREATE TABLE IF NOT EXISTS `video_watch_state` (`itemId` TEXT NOT NULL, `fileSha256` TEXT NOT NULL, `positionSeconds` REAL NOT NULL, `durationSeconds` REAL NOT NULL, `completed` INTEGER NOT NULL, `revision` INTEGER NOT NULL, `updatedAt` TEXT NOT NULL, `dirty` INTEGER NOT NULL, PRIMARY KEY(`itemId`), FOREIGN KEY(`itemId`) REFERENCES `media_items`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_video_watch_state_updatedAt` ON `video_watch_state` (`updatedAt`)")
            }
        }
        val MIGRATION_8_9 = object : Migration(8, 9) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `media_items` ADD COLUMN `packageJson` TEXT")
            }
        }
        val MIGRATION_9_10 = object : Migration(9, 10) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("CREATE TABLE IF NOT EXISTS `activity_sessions` (`id` TEXT NOT NULL, `itemId` TEXT NOT NULL, `itemTitle` TEXT NOT NULL, `itemCoverUrl` TEXT, `kind` TEXT NOT NULL, `startedAt` INTEGER NOT NULL, `endedAt` INTEGER NOT NULL, `timezoneOffsetMinutes` INTEGER NOT NULL, `activeSeconds` INTEGER NOT NULL, `source` TEXT NOT NULL, `deviceId` TEXT NOT NULL, `note` TEXT NOT NULL, `createdAt` INTEGER NOT NULL, `updatedAt` INTEGER NOT NULL, `deletedAt` INTEGER, `revision` INTEGER NOT NULL, `dirty` INTEGER NOT NULL, PRIMARY KEY(`id`))")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_activity_sessions_itemId` ON `activity_sessions` (`itemId`)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_activity_sessions_startedAt` ON `activity_sessions` (`startedAt`)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_activity_sessions_updatedAt` ON `activity_sessions` (`updatedAt`)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_activity_sessions_dirty` ON `activity_sessions` (`dirty`)")
            }
        }
        val MIGRATION_10_11 = object : Migration(10, 11) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `book_details` ADD COLUMN `pageCount` INTEGER")
            }
        }
        val MIGRATION_11_12 = object : Migration(11, 12) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("CREATE TABLE IF NOT EXISTS `music_playlist_mutations` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `kind` TEXT NOT NULL, `playlistId` TEXT NOT NULL, `name` TEXT, `trackIdsJson` TEXT, `createdAt` INTEGER NOT NULL)")
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_music_playlist_mutations_playlistId` ON `music_playlist_mutations` (`playlistId`)")
                db.execSQL("ALTER TABLE `music_details` ADD COLUMN `trackGainDb` REAL")
                db.execSQL("ALTER TABLE `music_details` ADD COLUMN `trackPeakDbtp` REAL")
                db.execSQL("ALTER TABLE `music_details` ADD COLUMN `albumGainDb` REAL")
                db.execSQL("ALTER TABLE `music_details` ADD COLUMN `albumPeakDbtp` REAL")
                db.execSQL("ALTER TABLE `music_details` ADD COLUMN `lyricsKind` TEXT")
            }
        }
        val MIGRATION_12_13 = object : Migration(12, 13) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `media_items` ADD COLUMN `addedAt` INTEGER")
            }
        }
        fun get(context: Context): CloudShelfDatabase = instance ?: synchronized(this) {
            instance ?: Room.databaseBuilder(context.applicationContext, CloudShelfDatabase::class.java, "cloudshelf-room.db")
                .addMigrations(MIGRATION_1_2, MIGRATION_2_3, MIGRATION_3_4, MIGRATION_4_5, MIGRATION_5_6, MIGRATION_6_7, MIGRATION_7_8, MIGRATION_8_9, MIGRATION_9_10, MIGRATION_10_11, MIGRATION_11_12, MIGRATION_12_13)
                .build()
                .also { instance = it }
        }
    }
}
