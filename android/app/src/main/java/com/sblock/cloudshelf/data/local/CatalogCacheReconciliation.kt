package com.sblock.cloudshelf.data.local

internal data class ReconciledCatalogCache(
    val items: List<MediaItemEntity>,
    val files: List<MediaFileEntity>,
)

/** Catalog cache state is reusable only when every file in an item is the same revision. */
internal fun reconcileCatalogCache(
    freshItems: List<MediaItemEntity>,
    freshFiles: List<MediaFileEntity>,
    oldItems: Map<String, MediaItemEntity>,
    oldFiles: List<MediaFileEntity>,
): ReconciledCatalogCache {
    val oldFilesByItem = oldFiles.groupBy { it.itemId }
    val freshFilesByItem = freshFiles.groupBy { it.itemId }
    val identitiesMatch = freshItems.associate { item ->
        item.id to sameFileIdentitySet(oldFilesByItem[item.id].orEmpty(), freshFilesByItem[item.id].orEmpty())
    }

    val items = freshItems.map { fresh ->
        val old = oldItems[fresh.id]
        when {
            old == null -> fresh
            identitiesMatch.getValue(fresh.id) -> fresh.copy(
                downloadState = old.downloadState,
                downloadProgress = old.downloadProgress,
                downloadError = old.downloadError,
            )
            old.downloadState == "CACHED" || oldFilesByItem[fresh.id].orEmpty().any { !it.localUri.isNullOrBlank() } -> fresh.copy(
                downloadState = "STALE",
                downloadProgress = 0f,
                downloadError = null,
            )
            else -> fresh
        }
    }

    val oldFilesById = oldFiles.associateBy { it.id }
    val files = freshFiles.map { fresh ->
        if (identitiesMatch[fresh.itemId] == true) {
            fresh.copy(localUri = oldFilesById.getValue(fresh.id).localUri)
        } else {
            fresh.copy(localUri = null)
        }
    }
    return ReconciledCatalogCache(items, files)
}

internal fun sameFileIdentitySet(oldFiles: List<MediaFileEntity>, freshFiles: List<MediaFileEntity>): Boolean {
    if (oldFiles.size != freshFiles.size) return false
    val oldById = oldFiles.associateBy { it.id }
    if (oldById.size != oldFiles.size) return false
    return freshFiles.all { fresh ->
        oldById[fresh.id]?.let { old -> old.size == fresh.size && old.sha256.equals(fresh.sha256, ignoreCase = true) } == true
    }
}
