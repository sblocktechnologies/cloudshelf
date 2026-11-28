package com.sblock.cloudshelf.core.model

/** Presentation metadata only. Never used to select a payload, emulator, or launch path. */
enum class PackageProvenance { VERIFIED_EDITION, VERIFIED_FORMAT, ESTIMATED }
enum class CollectionPresentation { RETAIL, CUSTOM_DIGITAL, UNVERIFIED, NOTEBOOK }
enum class PackageMaterial { PAPER, CARTON, PLASTIC, CLEAR_PLASTIC, COLLECTION }

/** Normalized physical-face panel bounds. Rendering policy can fit or crop artwork within it. */
data class PackagePanel(val left: Float = 0f, val top: Float = 0f, val right: Float = 1f, val bottom: Float = 1f) {
    init {
        require(left.isFinite() && top.isFinite() && right.isFinite() && bottom.isFinite())
        require(left >= 0f && top >= 0f && right <= 1f && bottom <= 1f && right > left && bottom > top)
    }
    val width get() = right - left
    val height get() = bottom - top
}

/** Version 1 preserves source bytes and maps artwork into the declared package geometry. */
data class PackageRecord(
    val editionIdentity: String,
    val format: String,
    val widthMm: Float,
    val heightMm: Float,
    val depthMm: Float,
    val material: PackageMaterial,
    val provenance: PackageProvenance,
    val source: String,
    val region: String? = null,
    val presentation: CollectionPresentation = CollectionPresentation.UNVERIFIED,
    val front: PackagePanel = PackagePanel(),
    val spine: PackagePanel = PackagePanel(),
    val back: PackagePanel = PackagePanel(),
    val version: Int = 1,
) {
    init {
        require(version == 1 && editionIdentity.isNotBlank() && source.isNotBlank())
        require(listOf(widthMm, heightMm, depthMm).all { it.isFinite() && it > 0f })
    }
}

fun MediaItem.editionIdentity(): String = "$libraryId:" + when (val media = details) {
    is MediaDetails.Music -> media.albumId
    is MediaDetails.Anime -> media.seriesId
    else -> id
}
