package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.*

/** Migration of adjudicated catalog evidence, not display-title matching.
 * Identity and payload must both match for game overrides. Unknown editions use estimates.
 * Dimensions from scan proportions remain ESTIMATED, even when edition artwork is verified.
 * See docs/catalog-artwork-audit.md and docs/spine-consistency.md.
 */
internal fun catalogPackageRecord(item: MediaItem): PackageRecord? {
    val identity = item.editionIdentity()
    val evidence = "Catalog artwork audit 2026-09-05; edition matched, nominal dimensions estimated"
    val fingerprint = item.files.map { it.sha256 }.toSet()
    fun matches(id: String, hash: String) = identity == "games:$id" && hash in fingerprint
    if (matches("45f35e82758bbd520fa69fc6", "e912cb9bcd2a5f122deb1a660af15e4383d249d0a88ba8ed61f670832081d43a")) {
        return packageRecord(item, PhysicalPackageKind.NDS_POKEWALKER_CARTON, 124f, 1.09f, 124f * 171f / 640f,
            "$evidence; printable spine panel 171 x 640 after removing scanned case gutter", region = "JP")
    }
    if (matches("015dd2af4c12a5135a646351", "fdcc3c8c43813cf8731fc037d2a6d191bac75439c34b24ba1c27526e6acdc8a2")) {
        return packageRecord(item, PhysicalPackageKind.GBC_CARTON, 125f, 1f, 23.75f, evidence, region = "US")
    }
    // This Japanese release uses a narrow jewel case. Match its exact complete spine scan.
    if (matches("50b94948ba7e84f7211317dc", "80baf334496b7f3b32eeb89bdaa94aaa49fc60d9d437ea579d890fe7c49d0d96")) {
        return packageRecord(item, PhysicalPackageKind.PS1_JEWEL_CASE, 125f, 1.13f, 125f * 68f / 1376f,
            "$evidence; exact spine panel 68 x 1376", region = "JP")
    }
    // The scan is a complete spine panel. Its ratio is evidence for the estimate, not a measurement.
    if (matches("b65c84f68ad084e081b6e10c", "4e443f9b03363900dda6fa308229a3b14631b0fedd14f1c2e4cc1d5b3224db68")) {
        return packageRecord(item, PhysicalPackageKind.NDS_KEEP_CASE, 124f, 1.09f, 124f * 183f / 1359f,
            "$evidence; spine panel 183 x 1359", region = "US")
    }
    if (matches("dac7afc5904243aedd43c03c", "794e040b02c7591b59ad8843b51e7c619b88f87cddc6083a8e7a4027b96a2271")) {
        return packageRecord(item, PhysicalPackageKind.SFC_CARTON, 190f, 283f / 512f, 28f,
            "Japanese SHVC-ZL front, 283 x 512; portrait carton; nominal dimensions estimated", region = "JP")
    }
    // Japanese DS wrap scan: exact edition, cropped to its printable 64 x 508 panel.
    if (matches("4159a514924a87fb1e1a868c", "55a26a3d4b5669ab50e36804b2975fcf598427df7e07341542f075b505daab0b")) {
        return packageRecord(item, PhysicalPackageKind.NDS_KEEP_CASE, 124f, 1.09f, 124f * 64f / 508f,
            "$evidence; printable spine panel 64 x 508 after removing scanned case gutter", region = "JP")
    }
    val comics = mapOf(
        "294bd5524371e4c45e340283" to "686676e50cc0174d348120b7f8c94509c44894a1918e849775891596a8914684",
        "1947a5d320b3991b3f27fc2d" to "1ad6495b59ba0b51e462e9153bd7b16ca1d817d398ecb441b8ba2831835b09f1",
        "4f11cd43cbfe2737c2954195" to "dbaa1faf6737423ae68b4c9b8f3e0af8262aa4468676ac9bd65c01d875d8f826",
        "66111df1e51ec954f7532ed2" to "fe7f244df83158a3b86bacb1fdd0d68cd558fe00da2628db1cef9dbbb7da3451",
        "3377eaa5092472de0ed53bae" to "c4ee199d8b241625c7152cfe0a53dd3b268779b9c0771a3059a8bf72557bacef",
    )
    if (item.libraryId == "comics" && comics[item.id]?.let { it in fingerprint } == true) {
        return packageRecord(item, PhysicalPackageKind.COMIC_BOOK, 210f, .69f, 17.85f,
            "$evidence; full front 3450 x 5000 and spine 425 x 5000; thickness not measured", region = "JP")
    }
    if (item.details is MediaDetails.Music) {
        if (identity == "music:8e46c05f0cc7bb944cd48657") return packageRecord(item,
            PhysicalPackageKind.CD_JEWEL_CASE, 125f, 1.136f, 10.4f,
            source = "Standard CD case; catalog artwork matched to MusicBrainz release 156a7344-89e1-49fb-b3d3-9525c1ee5a5f",
            provenance = PackageProvenance.VERIFIED_FORMAT, region = "US")
    }
    return null
}
