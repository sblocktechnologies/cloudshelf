package com.sblock.cloudshelf.core.model

enum class MediaKind(val wireName: String) {
    GAME("game"), COMIC("comic"), MOVIE("movie"), ANIME("anime"), BOOK("book"), MUSIC("music"), NOTEBOOK("notebook"), UNKNOWN("unknown");

    companion object {
        fun from(value: String) = entries.firstOrNull { it.wireName == value } ?: UNKNOWN
    }
}

enum class DownloadState { REMOTE, QUEUED, DOWNLOADING, VERIFYING, CACHED, STALE, ERROR }

data class Library(
    val id: String,
    val name: String,
    val kind: MediaKind,
)

data class MediaFile(
    val id: String,
    val role: String,
    val order: Int,
    val relativePath: String,
    val name: String,
    val mediaType: String,
    val size: Long,
    val sha256: String,
    val contentUrl: String,
    val localUri: String? = null,
)

sealed interface MediaDetails {
    data class Game(
        val platformId: String,
        val platformName: String,
        val launchType: String,
        val contentFileId: String,
        val suggestedCore: String?,
        val language: String? = null,
    ) : MediaDetails

    data class Comic(
        val series: String?, val number: Double?, val volume: Int? = null,
        val publisher: String? = null, val year: Int? = null, val pageCount: Int? = null,
        val readingDirection: String? = null, val genres: List<String> = emptyList(),
        val language: String? = null,
    ) : MediaDetails
    data class Movie(val year: Int?, val durationSeconds: Long?) : MediaDetails
    data class Anime(
        val kind: String,
        val series: String,
        val seriesId: String,
        val season: Int,
        val seasonId: String,
        val episode: Int,
        val episodeEnd: Int?,
        val episodeTitle: String?,
        val year: Int?,
        val durationSeconds: Double?,
        val container: String?,
        val videoCodec: String?,
        val audioLanguages: List<String>,
        val subtitleLanguages: List<String>,
    ) : MediaDetails
    data class Book(
        val author: String?, val series: String?, val number: Double? = null,
        val publisher: String? = null, val published: String? = null, val language: String? = null,
        val isbn: String? = null, val genres: List<String> = emptyList(),
        /** Exact for PDFs, a print-length estimate for EPUBs. */
        val pageCount: Int? = null,
    ) : MediaDetails
    data class Music(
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
        val genres: List<String>,
        val durationSeconds: Double?,
        val codec: String?,
        /** EBU R128 gains to a common loudness, from the server scan. Null when unmeasured. */
        val trackGainDb: Double? = null,
        val trackPeakDbtp: Double? = null,
        val albumGainDb: Double? = null,
        val albumPeakDbtp: Double? = null,
        /** `synced`, `plain`, or null when the server has no lyrics for the track. */
        val lyricsKind: String? = null,
    ) : MediaDetails
    data class Notebook(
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
    ) : MediaDetails
    data object Unknown : MediaDetails
}

data class MediaItem(
    val id: String,
    val libraryId: String,
    val kind: MediaKind,
    val title: String,
    val sortTitle: String,
    val summary: String?,
    val description: String?,
    val artwork: Map<String, List<String>>,
    val files: List<MediaFile>,
    val details: MediaDetails,
    val downloadState: DownloadState = DownloadState.REMOTE,
    val downloadProgress: Float = 0f,
    val downloadError: String? = null,
    val packageRecord: PackageRecord? = null,
    /** Epoch milliseconds when the item entered the server catalog, if known. */
    val addedAt: Long? = null,
) {
    val coverUrl: String? get() = artwork["cover"]?.firstOrNull()
    val spineUrl: String? get() = artwork["spine"]?.firstOrNull()
    val backdropUrl: String? get() = artwork["background"]?.firstOrNull()
    val primaryFile: MediaFile? get() = files.firstOrNull { it.role == "primary" } ?: files.firstOrNull()
    val isCached: Boolean get() = files.isNotEmpty() && files.all { !it.localUri.isNullOrBlank() }
}
