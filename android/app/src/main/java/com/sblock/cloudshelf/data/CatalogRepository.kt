package com.sblock.cloudshelf.data

import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.core.model.PackageMaterial
import com.sblock.cloudshelf.core.model.PackagePanel
import com.sblock.cloudshelf.core.model.PackageProvenance
import com.sblock.cloudshelf.core.model.PackageRecord
import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.local.CatalogDao
import com.sblock.cloudshelf.data.local.ItemAggregate
import com.sblock.cloudshelf.data.local.MediaFileEntity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext
import org.json.JSONObject

class CatalogRepository(
    private val api: CloudShelfApi,
    private val dao: CatalogDao,
    private val comicCache: (itemId: String, sha256: String) -> String? = { _, _ -> null },
    private val cleanupComicCache: suspend (currentFiles: List<MediaFileEntity>) -> Unit = {},
    private val saveVideoInventory: (String, String) -> Unit = { _, _ -> },
) {
    val libraries: Flow<List<Library>> = dao.observeLibraries().map { values ->
        values.map { Library(it.id, it.name, MediaKind.from(it.type)) }
    }

    val allItems: Flow<List<MediaItem>> = dao.observeAllItems().map { it.map(::toModel) }

    fun items(libraryId: String): Flow<List<MediaItem>> = dao.observeLibrary(libraryId).map { values -> values.map(::toModel) }
    fun item(itemId: String): Flow<MediaItem?> = dao.observeItem(itemId).map { it?.let(::toModel) }

    suspend fun refresh(): Int = withContext(Dispatchers.IO) {
        val libraries = api.libraries()
        var count = 0
        for (library in libraries) {
            val catalog = api.catalog(library)
            dao.replaceLibrary(catalog.library, catalog.items, catalog.files, catalog.artwork, catalog.games, catalog.comics, catalog.books, catalog.notebooks, catalog.music, catalog.anime)
            catalog.videoInventories.forEach { (id, json) -> saveVideoInventory(id, json) }
            count += catalog.items.size
        }
        // Reconcile removals only after every remote catalog completed, so a
        // partial refresh cannot delete usable offline data.
        dao.reconcileLibraries(libraries.map { it.id })
        cleanupComicCache(dao.allFiles())
        count
    }

    private fun toModel(value: ItemAggregate): MediaItem {
        val item = value.item
        val kind = MediaKind.from(item.type)
        val files = value.files.sortedBy { it.ordinal }.map {
            val localUri = it.localUri ?: if (kind == MediaKind.COMIC && it.role == "primary") comicCache(item.id, it.sha256) else null
            MediaFile(it.id, it.role, it.ordinal, it.relativePath, it.name, it.mediaType, it.size, it.sha256, it.contentUrl, localUri)
        }
        val art = value.artwork.groupBy { it.role }.mapValues { (_, values) -> values.sortedBy { it.ordinal }.map { it.url } }
        val details: MediaDetails = when (kind) {
            MediaKind.GAME -> value.game?.let { MediaDetails.Game(it.platformId, it.platformName, it.launchType, it.contentFileId, it.suggestedCore, it.language) } ?: MediaDetails.Unknown
            MediaKind.COMIC -> value.comic?.let { MediaDetails.Comic(it.series, it.number, it.volume, it.publisher, it.year, it.pageCount, it.readingDirection, splitGenres(it.genres), it.language) } ?: MediaDetails.Comic(item.series, item.number)
            MediaKind.MOVIE -> MediaDetails.Movie(null, null)
            MediaKind.ANIME -> value.anime?.let {
                MediaDetails.Anime(it.kind, it.series, it.seriesId, it.season, it.seasonId, it.episode, it.episodeEnd, it.episodeTitle, it.year, it.durationSeconds, it.container, it.videoCodec, splitGenres(it.audioLanguages), splitGenres(it.subtitleLanguages))
            } ?: MediaDetails.Unknown
            MediaKind.BOOK -> value.book?.let { MediaDetails.Book(it.author, it.series, it.number, it.publisher, it.published, it.language, it.isbn, splitGenres(it.genres), it.pageCount) } ?: MediaDetails.Book(null, item.series)
            MediaKind.MUSIC -> value.music?.let {
                MediaDetails.Music(
                    it.artist, it.artistSort, it.artistId, it.album, it.albumSort, it.albumId,
                    it.albumArtist, it.trackNumber, it.trackTotal, it.discNumber, it.discTotal,
                    it.year, it.date, splitGenres(it.genres), it.durationSeconds, it.codec,
                    it.trackGainDb, it.trackPeakDbtp, it.albumGainDb, it.albumPeakDbtp, it.lyricsKind,
                )
            } ?: MediaDetails.Unknown
            MediaKind.NOTEBOOK -> value.notebook?.let {
                MediaDetails.Notebook(it.description, it.coverColor, it.coverStyle, it.bindingStyle, it.pageWidthMm, it.pageHeightMm, it.paperStyle, it.lineSpacingMm, it.pageCount, it.revision, it.updatedAt)
            } ?: MediaDetails.Unknown
            MediaKind.UNKNOWN -> MediaDetails.Unknown
        }
        val state = runCatching { DownloadState.valueOf(item.downloadState) }.getOrDefault(DownloadState.REMOTE)
        return MediaItem(item.id, item.libraryId, kind, item.title, item.sortTitle, item.summary, item.description, art, files, details, state, item.downloadProgress, item.downloadError, parsePackageRecord(item.packageJson), item.addedAt)
    }

    private fun splitGenres(value: String): List<String> = value.split('\u001f').filter { it.isNotBlank() }
}

/**
 * Reads a catalog `package` object. Provenance names this app does not know, such as the
 * `ESTIMATED_FORMAT` written by import tools, count as estimates instead of discarding the
 * record, so the declared dimensions still shape the shelf object.
 */
internal fun parsePackageRecord(raw: String?): PackageRecord? = raw?.let { json -> runCatching {
    val value = JSONObject(json)
    fun panel(name: String): PackagePanel {
        val panel = value.optJSONObject(name) ?: return PackagePanel()
        return PackagePanel(panel.optDouble("left", 0.0).toFloat(), panel.optDouble("top", 0.0).toFloat(),
            panel.optDouble("right", 1.0).toFloat(), panel.optDouble("bottom", 1.0).toFloat())
    }
    fun enumName(name: String) = name.trim().replace('-', '_').uppercase()
    val provenanceName = enumName(value.optString("provenance", "VERIFIED_FORMAT"))
    PackageRecord(
        editionIdentity = value.getString("editionIdentity"), format = enumName(value.getString("format")),
        widthMm = value.getDouble("widthMm").toFloat(), heightMm = value.getDouble("heightMm").toFloat(),
        depthMm = value.getDouble("depthMm").toFloat(),
        material = PackageMaterial.valueOf(enumName(value.optString("material", "PLASTIC"))),
        provenance = PackageProvenance.entries.firstOrNull { it.name == provenanceName } ?: PackageProvenance.ESTIMATED,
        source = value.optString("source", "Catalog package sidecar"), region = value.optString("region").ifBlank { null },
        front = panel("front"), spine = panel("spine"), back = panel("back"), version = value.optInt("version", 1),
    )
}.getOrNull() }
