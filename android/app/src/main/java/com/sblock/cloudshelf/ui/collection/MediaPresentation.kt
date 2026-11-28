package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.outlined.AutoStories
import androidx.compose.material.icons.outlined.Edit
import java.util.Locale

enum class TopLevelDestination(val route: String, val label: String) {
    /** Every collection as a shelf, with recent items first. Once two screens: Home and Collections. */
    COLLECTIONS("collections", "Collections"),
    ACTIVITY("activity", "Activity"),
}

enum class LibraryLayout { COVERS, SPINES, DETAILS }

internal fun defaultLibraryLayout(kind: MediaKind): LibraryLayout =
    if (kind == MediaKind.MUSIC) LibraryLayout.SPINES else LibraryLayout.COVERS

/** Every physical edition can provide a real or generated spine once the shelf has content. */
internal fun supportsSpineLayout(items: List<MediaItem>): Boolean = items.isNotEmpty()

/** A shelf includes every physical edition. LazyRow keeps large collections efficient. */
internal fun shelfSpineItems(items: List<MediaItem>): List<MediaItem> = items

/** Cover carousels retain the full collection rather than silently truncating the shelf. */
internal fun shelfCoverItems(items: List<MediaItem>): List<MediaItem> = items

data class LibraryIndexEntry(
    val library: Library,
    val itemCount: Int,
    val offlineCount: Int,
    val sampleCoverUrls: List<String>,
    val sampleItems: List<MediaItem> = emptyList(),
)

fun itemsByLibrary(items: List<MediaItem>): Map<String, List<MediaItem>> = albumFirstItems(items).groupBy { it.libraryId }

/** Music is a shelf of physical albums. Album identity is scoped to its source library. */
fun albumFirstItems(items: List<MediaItem>, query: String = "", offlineOnly: Boolean = false): List<MediaItem> {
    val nonMusic = items.filter { it.kind != MediaKind.MUSIC && it.kind != MediaKind.ANIME && (!offlineOnly || it.isCached) && (query.isBlank() || searchableText(it).contains(query, true)) }
    val animeSeries = items.filter { it.kind == MediaKind.ANIME && it.details is MediaDetails.Anime }
        .groupBy { it.libraryId to (it.details as MediaDetails.Anime).seriesId }
        .values.mapNotNull { episodes ->
            val matching = episodes.filter { query.isBlank() || searchableText(it).contains(query, true) }
            if (matching.isEmpty() || (offlineOnly && !episodes.all { it.isCached })) return@mapNotNull null
            val ordered = episodes.sortedWith(compareBy({ (it.details as MediaDetails.Anime).season }, { (it.details as MediaDetails.Anime).episode }, { it.sortTitle }, { it.id }))
            val representative = ordered.firstOrNull { it.coverUrl != null } ?: ordered.first()
            val detail = representative.details as MediaDetails.Anime
            representative.copy(
                title = detail.series,
                sortTitle = detail.series,
                summary = "${episodes.map { (it.details as MediaDetails.Anime).season }.distinct().size} seasons · ${episodes.size} videos",
                files = ordered.flatMap { it.files },
            )
        }
    val albums = items.filter { it.kind == MediaKind.MUSIC && it.details is MediaDetails.Music }
        .groupBy { track ->
            val details = track.details as MediaDetails.Music
            track.libraryId to details.albumId
        }
        .values
        .mapNotNull { tracks ->
            val matching = tracks.filter { query.isBlank() || searchableText(it).contains(query, true) }
            if (matching.isEmpty() || (offlineOnly && !tracks.all { it.isCached })) return@mapNotNull null
            val ordered = tracks.sortedWith(compareBy({ (it.details as MediaDetails.Music).discNumber ?: 1 }, { (it.details as MediaDetails.Music).trackNumber ?: Int.MAX_VALUE }, { it.sortTitle }, { it.id }))
            val representative = ordered.firstOrNull { it.coverUrl != null } ?: ordered.first()
            val details = representative.details as MediaDetails.Music
            val albumArtwork = ordered.flatMap { it.artwork.entries }
                .groupBy({ it.key }, { it.value })
                .mapValues { (_, values) -> values.flatten().distinct().sorted() }
            val state = when {
                ordered.all { it.isCached } -> DownloadState.CACHED
                ordered.any { it.downloadState == DownloadState.ERROR } -> DownloadState.ERROR
                ordered.any { it.downloadState == DownloadState.VERIFYING } -> DownloadState.VERIFYING
                ordered.any { it.downloadState == DownloadState.DOWNLOADING } -> DownloadState.DOWNLOADING
                ordered.any { it.downloadState == DownloadState.QUEUED } -> DownloadState.QUEUED
                ordered.any { it.isCached } -> DownloadState.STALE
                else -> DownloadState.REMOTE
            }
            val totalBytes = ordered.sumOf { track -> track.files.sumOf { it.size } }.coerceAtLeast(1)
            val completed = ordered.sumOf { track -> (track.files.sumOf { it.size } * track.downloadProgress.coerceIn(0f, 1f)).toLong() }
            representative.copy(
                title = details.album,
                sortTitle = details.albumSort ?: details.album,
                summary = "${details.albumArtist ?: details.artist} · ${ordered.size} ${if (ordered.size == 1) "track" else "tracks"}",
                artwork = albumArtwork,
                files = ordered.flatMap { it.files },
                details = details.copy(artist = details.albumArtist ?: details.artist),
                downloadState = state,
                downloadProgress = completed.toFloat() / totalBytes,
                downloadError = ordered.firstNotNullOfOrNull { it.downloadError },
            )
        }
    return (nonMusic + animeSeries + albums).sortedWith(
        compareBy<MediaItem>(
            { alphabeticalTitleSortKey(it.sortTitle) },
            { it.sortTitle.lowercase(Locale.ROOT) },
            { it.id },
        ),
    )
}

/** Alphabetize leading "The" by the following word without changing the displayed title. */
fun alphabeticalTitleSortKey(value: String): String {
    val title = value.trim()
    val withoutArticle = if (title.startsWith("The ", ignoreCase = true)) {
        title.drop(4).trimStart().ifBlank { title }
    } else {
        title
    }
    return withoutArticle.lowercase(Locale.ROOT)
}

fun libraryIndexEntries(libraries: List<Library>, items: List<MediaItem>): List<LibraryIndexEntry> {
    val grouped = itemsByLibrary(items)
    return libraries.map { library ->
        val libraryItems = grouped[library.id].orEmpty()
        LibraryIndexEntry(
            library = library,
            itemCount = libraryItems.size,
            offlineCount = libraryItems.count { it.isCached },
            sampleCoverUrls = libraryItems.mapNotNull { it.coverUrl }.distinct().take(3),
            sampleItems = libraryItems.filter { it.coverUrl != null }.distinctBy { it.coverUrl }.take(3),
        )
    }
}

fun filterItems(items: List<MediaItem>, query: String = "", kind: MediaKind? = null): List<MediaItem> =
    items.filter { item ->
        (kind == null || item.kind == kind) && (query.isBlank() || searchableText(item).contains(query, ignoreCase = true))
    }

fun relatedItems(item: MediaItem, allItems: List<MediaItem>, limit: Int = 12): List<MediaItem> {
    val sameLibrary = allItems.filter { it.id != item.id && it.libraryId == item.libraryId }
    val sameSeries = when (val details = item.details) {
        is MediaDetails.Comic -> details.series?.let { series ->
            sameLibrary.filter { (it.details as? MediaDetails.Comic)?.series.equals(series, ignoreCase = true) }
        }
        is MediaDetails.Book -> details.series?.let { series ->
            sameLibrary.filter { (it.details as? MediaDetails.Book)?.series.equals(series, ignoreCase = true) }
        }
        is MediaDetails.Notebook -> sameLibrary.filter { (it.details as? MediaDetails.Notebook)?.paperStyle == details.paperStyle }
        is MediaDetails.Music -> sameLibrary.filter { (it.details as? MediaDetails.Music)?.albumId == details.albumId }
        is MediaDetails.Anime -> sameLibrary.filter { (it.details as? MediaDetails.Anime)?.seriesId == details.seriesId }
            .sortedWith(compareBy({ (it.details as MediaDetails.Anime).season }, { (it.details as MediaDetails.Anime).episode }))
        else -> null
    }.orEmpty()
    return (sameSeries + sameLibrary).distinctBy { it.id }.take(limit)
}

fun kindName(kind: MediaKind): String = when (kind) {
    MediaKind.GAME -> "Games"
    MediaKind.COMIC -> "Comics"
    MediaKind.BOOK -> "Books"
    MediaKind.MOVIE -> "Movies"
    MediaKind.ANIME -> "Anime"
    MediaKind.MUSIC -> "Music"
    MediaKind.NOTEBOOK -> "Notebooks"
    MediaKind.UNKNOWN -> "Other"
}

fun kindLabel(item: MediaItem): String = when (item.kind) {
    MediaKind.GAME -> (item.details as? MediaDetails.Game)?.platformName ?: "Game"
    MediaKind.COMIC -> "Comic"
    MediaKind.BOOK -> "Book"
    MediaKind.MOVIE -> "Movie"
    MediaKind.ANIME -> "Video series"
    MediaKind.MUSIC -> "Album"
    MediaKind.NOTEBOOK -> "Notebook"
    MediaKind.UNKNOWN -> "Media"
}

fun subtitle(item: MediaItem): String? = when (val details = item.details) {
    is MediaDetails.Game -> details.platformName
    is MediaDetails.Comic -> listOfNotNull(details.series, details.number?.let { "Issue ${it.cleanNumber()}" }).distinct().joinToString(" · ")
    is MediaDetails.Book -> listOfNotNull(details.author, details.series).distinct().joinToString(" · ")
    is MediaDetails.Movie -> details.year?.toString()
    is MediaDetails.Anime -> listOf("Season ${details.season}", details.episode.takeIf { it > 0 }?.let { "Episode $it" }, details.year?.toString()).filterNotNull().joinToString(" · ")
    is MediaDetails.Music -> item.summary ?: listOf(details.albumArtist ?: details.artist, details.album).filter { it.isNotBlank() }.distinct().joinToString(" · ")
    is MediaDetails.Notebook -> "${details.pageCount} pages · ${details.paperStyle.replaceFirstChar { it.uppercase() }} · ${details.bindingStyle.replaceFirstChar { it.uppercase() }}"
    else -> item.summary
}

private val shelfReleaseSuffix = Regex(
    """\s*(?:\((?:Japan|USA|Europe|World|Korea|Australia|Canada|Brazil|Asia|J|U|E|Rev(?:ision)?\s*\d+|NDSi Enhanced)\)|\[(?:!|b\d*|h\d*|f\d*|t\d*|C)\])\s*$""",
    RegexOption.IGNORE_CASE,
)

/** Keep release and dump qualifiers searchable, but do not display them as part of a shelf title. */
fun shelfTitle(item: MediaItem): String {
    var title = item.title.trim()
    while (true) {
        val cleaned = shelfReleaseSuffix.replace(title, "").trimEnd()
        if (cleaned == title || cleaned.isBlank()) return title
        title = cleaned
    }
}

fun searchableText(item: MediaItem): String = buildList {
    add(item.title)
    item.summary?.let(::add)
    item.description?.let(::add)
    when (val details = item.details) {
        is MediaDetails.Comic -> addAll(listOfNotNull(details.series, details.publisher, details.year?.toString()) + details.genres)
        is MediaDetails.Book -> addAll(listOfNotNull(details.author, details.series, details.publisher, details.published, details.isbn, details.language) + details.genres)
        is MediaDetails.Game -> add(details.platformName)
        is MediaDetails.Movie -> details.year?.toString()?.let(::add)
        is MediaDetails.Anime -> addAll(listOf(details.series, details.episodeTitle.orEmpty(), details.providerSearch(), details.container.orEmpty(), details.videoCodec.orEmpty()) + details.audioLanguages + details.subtitleLanguages)
        is MediaDetails.Music -> addAll(listOf(details.artist, details.album, details.albumArtist.orEmpty(), details.date.orEmpty(), details.codec.orEmpty()) + details.genres)
        is MediaDetails.Notebook -> addAll(listOf(details.paperStyle, details.bindingStyle, details.coverStyle, "${details.pageWidthMm} ${details.pageHeightMm}", "notebook"))
        else -> Unit
    }
}.joinToString(" ")

fun cardDescription(item: MediaItem): String = buildList {
    add(item.title)
    subtitle(item)?.takeIf { it.isNotBlank() }?.let(::add)
    add(kindLabel(item))
    when {
        item.downloadState.name == "DOWNLOADING" -> add("Downloading ${(item.downloadProgress.coerceIn(0f, 1f) * 100).toInt()} percent")
        item.downloadState.name == "VERIFYING" -> add("Verifying download")
        item.downloadState.name == "ERROR" -> add("Download failed")
    }
}.distinct().joinToString(", ")

private fun MediaDetails.Anime.providerSearch(): String = "$series season $season episode $episode"

private fun Double.cleanNumber(): String = if (this % 1.0 == 0.0) toInt().toString() else toString()

/** The one word for starting an item, the same on the shelf and on its details screen. */
fun openVerb(kind: MediaKind): String = when (kind) {
    MediaKind.BOOK, MediaKind.COMIC, MediaKind.UNKNOWN -> "Read"
    MediaKind.MUSIC, MediaKind.ANIME, MediaKind.MOVIE, MediaKind.GAME -> "Play"
    MediaKind.NOTEBOOK -> "Open"
}

/** The icon that goes with [openVerb], the same on the shelf and on the details screen. */
fun openVerbIcon(kind: MediaKind): androidx.compose.ui.graphics.vector.ImageVector = when (kind) {
    MediaKind.BOOK, MediaKind.COMIC, MediaKind.UNKNOWN -> androidx.compose.material.icons.Icons.Outlined.AutoStories
    MediaKind.MUSIC, MediaKind.ANIME, MediaKind.MOVIE, MediaKind.GAME -> androidx.compose.material.icons.Icons.Filled.PlayArrow
    MediaKind.NOTEBOOK -> androidx.compose.material.icons.Icons.Outlined.Edit
}
