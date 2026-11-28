package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.*

internal enum class PhysicalPackageKind {
    BOUND_BOOK, COMIC_BOOK, NOTEBOOK_BOUND, NOTEBOOK_SPIRAL, MOVIE_KEEP_CASE, BLURAY_BOX_SET,
    GAME_KEEP_CASE, NDS_KEEP_CASE, NDS_POKEWALKER_CARTON, PS2_KEEP_CASE,
    PS1_JEWEL_CASE, CD_JEWEL_CASE, GBA_CARTON, GB_CARTON, GBC_CARTON,
    SNES_CARTON, SFC_CARTON, COLLECTION_SLEEVE, GENERIC,
}

/** One closed solid and one panel contract in every view. No optical depth multiplier. */
internal data class PhysicalPackageSpec(
    private val formatKind: PhysicalPackageKind,
    val record: PackageRecord,
    val coverColor: String? = null,
    val coverStyle: String? = null,
    val bindingStyle: String? = null,
) {
    // Explicit material overrides construction cues, but never changes the declared dimensions.
    val kind get() = when (record.material) {
        PackageMaterial.PAPER -> if (formatKind.isPrint()) formatKind else PhysicalPackageKind.BOUND_BOOK
        PackageMaterial.CARTON -> if (formatKind.isCarton()) formatKind else PhysicalPackageKind.GBA_CARTON
        PackageMaterial.CLEAR_PLASTIC -> if (formatKind.isJewelCase()) formatKind else PhysicalPackageKind.CD_JEWEL_CASE
        PackageMaterial.COLLECTION -> PhysicalPackageKind.COLLECTION_SLEEVE
        PackageMaterial.PLASTIC -> if (formatKind.isKeepCase()) formatKind else PhysicalPackageKind.GENERIC
    }
    val faceRatio get() = record.widthMm / record.heightMm
    val depthRatio get() = record.depthMm / record.heightMm
    val frontArtworkInset get() = record.front.left
}

internal fun physicalPackageSpec(item: MediaItem): PhysicalPackageSpec {
    val supplied = item.packageRecord?.takeIf { it.editionIdentity == item.editionIdentity() }
    val record = listOfNotNull(supplied, catalogPackageRecord(item)).minByOrNull { it.provenance.ordinal }
        ?: estimatedPackageRecord(item)
    val kind = PhysicalPackageKind.entries.firstOrNull { it.name == record.format } ?: PhysicalPackageKind.GENERIC
    val notebook = item.details as? MediaDetails.Notebook
    return PhysicalPackageSpec(kind, record, notebook?.coverColor, notebook?.coverStyle, notebook?.bindingStyle)
}

internal fun packageRecord(
    item: MediaItem, kind: PhysicalPackageKind, height: Float, ratio: Float, depth: Float,
    source: String = "Legacy format proportions with nominal height; physical dimensions not measured",
    provenance: PackageProvenance = PackageProvenance.ESTIMATED,
    region: String? = null,
    presentation: CollectionPresentation = CollectionPresentation.RETAIL,
): PackageRecord {
    val material = when {
        kind.isPrint() -> PackageMaterial.PAPER
        kind.isCarton() -> PackageMaterial.CARTON
        kind.isJewelCase() -> PackageMaterial.CLEAR_PLASTIC
        kind == PhysicalPackageKind.COLLECTION_SLEEVE -> PackageMaterial.COLLECTION
        else -> PackageMaterial.PLASTIC
    }
    val front = when {
        kind == PhysicalPackageKind.COLLECTION_SLEEVE -> PackagePanel(.03f, .03f, .97f, .75f)
        kind.isJewelCase() -> PackagePanel(.145f, .02f, .99f, .98f)
        kind == PhysicalPackageKind.NOTEBOOK_SPIRAL -> PackagePanel(.07f, .012f, .988f, .988f)
        else -> PackagePanel()
    }
    return PackageRecord(item.editionIdentity(), kind.name, height * ratio, height, depth,
        material, provenance, source, region, presentation, front = front)
}

private fun estimatedPackageRecord(item: MediaItem): PackageRecord = when (val d = item.details) {
    is MediaDetails.Game -> when (d.platformId.lowercase()) {
        "ps2" -> packageRecord(item, PhysicalPackageKind.PS2_KEEP_CASE, 190f, .711f, 14.06f)
        "psx" -> packageRecord(item, PhysicalPackageKind.PS1_JEWEL_CASE, 125f, 1.13f, 9.75f)
        "gba" -> packageRecord(item, PhysicalPackageKind.GBA_CARTON, 100f, 1.59f, 23f)
        "nds" -> packageRecord(item, PhysicalPackageKind.NDS_KEEP_CASE, 124f, 1.09f, 14.26f)
        "gb" -> packageRecord(item, PhysicalPackageKind.GB_CARTON, 125f, .79f, 22.5f)
        "gbc" -> packageRecord(item, PhysicalPackageKind.GBC_CARTON, 125f, .79f, 22.5f)
        "snes" -> packageRecord(item, PhysicalPackageKind.SNES_CARTON, 125f, 1.38f, 31.875f)
        "sfc" -> packageRecord(item, PhysicalPackageKind.SFC_CARTON, 190f, 105f / 190f, 28f)
        else -> packageRecord(item, PhysicalPackageKind.GAME_KEEP_CASE, 190f, .72f, 15.2f)
    }
    is MediaDetails.Comic -> packageRecord(item, PhysicalPackageKind.COMIC_BOOK, 210f, .66f,
        210f * (.055f + ((d.pageCount ?: 180).coerceIn(80, 500) - 80) / 420f * .07f))
    is MediaDetails.Book -> packageRecord(item, PhysicalPackageKind.BOUND_BOOK, 210f, .67f, bookDepthMm(item, d))
    is MediaDetails.Music -> packageRecord(item, PhysicalPackageKind.CD_JEWEL_CASE, 125f, 1.136f, 10.4f,
        source = "Standard jewel-case estimate; catalog package metadata may override it",
        presentation = CollectionPresentation.RETAIL)
    is MediaDetails.Notebook -> packageRecord(item,
        if (d.bindingStyle == "spiral") PhysicalPackageKind.NOTEBOOK_SPIRAL else PhysicalPackageKind.NOTEBOOK_BOUND,
        d.pageHeightMm, d.pageWidthMm / d.pageHeightMm,
        d.pageHeightMm * (.045f + d.pageCount.coerceIn(1, 400) / 400f * .105f),
        source = "Configured page size and binding; estimated binding thickness",
        presentation = CollectionPresentation.NOTEBOOK)
    is MediaDetails.Movie -> packageRecord(item, PhysicalPackageKind.MOVIE_KEEP_CASE, 190f, .675f, 13.3f)
    is MediaDetails.Anime -> packageRecord(item, PhysicalPackageKind.MOVIE_KEEP_CASE, 190f, .675f, 17.1f)
    MediaDetails.Unknown -> collectionPackage(item, CollectionPresentation.UNVERIFIED)
}

internal fun collectionPackage(item: MediaItem, presentation: CollectionPresentation) = packageRecord(
    item, PhysicalPackageKind.COLLECTION_SLEEVE, 125f, 1f, 10.4f,
    source = "Generated collection sleeve; not a claim of a physical retail edition", presentation = presentation)

internal fun PhysicalPackageKind.isPrint() = this in setOf(PhysicalPackageKind.BOUND_BOOK, PhysicalPackageKind.COMIC_BOOK, PhysicalPackageKind.NOTEBOOK_BOUND, PhysicalPackageKind.NOTEBOOK_SPIRAL)
internal fun PhysicalPackageKind.isCarton() = this in setOf(PhysicalPackageKind.NDS_POKEWALKER_CARTON, PhysicalPackageKind.GBA_CARTON, PhysicalPackageKind.GB_CARTON, PhysicalPackageKind.GBC_CARTON, PhysicalPackageKind.SNES_CARTON, PhysicalPackageKind.SFC_CARTON, PhysicalPackageKind.BLURAY_BOX_SET)
internal fun PhysicalPackageKind.isJewelCase() = this == PhysicalPackageKind.PS1_JEWEL_CASE || this == PhysicalPackageKind.CD_JEWEL_CASE
internal fun PhysicalPackageKind.isKeepCase() = this in setOf(PhysicalPackageKind.MOVIE_KEEP_CASE, PhysicalPackageKind.GAME_KEEP_CASE, PhysicalPackageKind.NDS_KEEP_CASE, PhysicalPackageKind.PS2_KEEP_CASE)

/**
 * Supplied spine art keeps the nominal 19.95 mm solid it was framed for. Without it, a
 * paperback grows by about 0.058 mm per page around a 3 mm cover allowance, so a
 * 300-page book keeps roughly the nominal spine and a 1,000-page book is about 3 times wider.
 */
internal fun bookDepthMm(item: MediaItem, book: MediaDetails.Book): Float {
    val pages = book.pageCount?.takeIf { it > 0 && item.spineUrl == null } ?: return 19.95f
    return 3f + pages.coerceIn(48, 1000) * .058f
}
