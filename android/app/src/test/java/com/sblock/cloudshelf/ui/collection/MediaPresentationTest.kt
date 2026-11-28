package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaFile
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaPresentationTest {
    private val comics = Library("comics", "Comics", MediaKind.COMIC)

    @Test fun libraryIndexUsesRealCountsAndDistinctCovers() {
        val first = comic("one", "Alpha", "Series A", "cover-a", cached = true)
        val second = comic("two", "Beta", "Series B", "cover-a")
        val entry = libraryIndexEntries(listOf(comics), listOf(first, second)).single()

        assertEquals(2, entry.itemCount)
        assertEquals(1, entry.offlineCount)
        assertEquals(listOf("cover-a"), entry.sampleCoverUrls)
    }

    @Test fun filteringSearchesSeriesAndHonorsKind() {
        val comic = comic("one", "Alpha", "Hidden Series", null)
        val game = MediaItem("game", "games", MediaKind.GAME, "Hidden Game", "Hidden Game", null, null, emptyMap(), emptyList(), MediaDetails.Game("psx", "PlayStation", "retroarch", "file", null))

        assertEquals(listOf(comic), filterItems(listOf(comic, game), "Hidden Series", MediaKind.COMIC))
        assertTrue(filterItems(listOf(comic, game), kind = MediaKind.BOOK).isEmpty())
    }

    @Test fun shelfTitlesHideReleaseAndDumpQualifiersWithoutChangingCatalogTitles() {
        val item = game("nds").copy(title = "Pocket Monsters - Black 2 (Japan) (Rev 1) (NDSi Enhanced) [b]")
        assertEquals("Pocket Monsters - Black 2", shelfTitle(item))
        assertEquals("Pocket Monsters - Black 2 (Japan) (Rev 1) (NDSi Enhanced) [b]", item.title)
        assertEquals("Moonlit Ring Bay: Reframed", shelfTitle(game("gbc").copy(title = "Moonlit Ring Bay: Reframed")))
    }

    @Test fun alphabeticalShelfSortingIgnoresLeadingTheWithoutChangingTitles() {
        val items = listOf(
            comic("zoo", "Zoo", "Series", null),
            comic("there", "There and Back Again", "Series", null),
            comic("hobbit", "The Hobbit", "Series", null),
            comic("apple", "Apple", "Series", null),
        )

        val sorted = albumFirstItems(items)

        assertEquals(listOf("Apple", "The Hobbit", "There and Back Again", "Zoo"), sorted.map { it.title })
        assertEquals("hobbit", alphabeticalTitleSortKey("  THE Hobbit"))
    }

    @Test fun relatedItemsPreferSameSeriesWithoutDuplicating() {
        val selected = comic("one", "One", "Series A", null)
        val sameSeries = comic("two", "Two", "Series A", null)
        val sameLibrary = comic("three", "Three", "Series B", null)

        assertEquals(listOf(sameSeries, sameLibrary), relatedItems(selected, listOf(selected, sameLibrary, sameSeries)))
    }

    @Test fun notebookLabelsSubtitleAndSearchUseConfiguredMetadata() {
        val notebook = MediaItem(
            "note", "notes", MediaKind.NOTEBOOK, "Field Notes", "Field Notes", null, "Ideas", emptyMap(), emptyList(),
            MediaDetails.Notebook("Ideas", "#31546f", "linen", "spiral", 148f, 210f, "grid", 7f, 2, 1, "now"),
        )
        assertEquals("Notebooks", kindName(MediaKind.NOTEBOOK))
        assertEquals("Notebook", kindLabel(notebook))
        assertEquals("2 pages · Grid · Spiral", subtitle(notebook))
        assertEquals(listOf(notebook), filterItems(listOf(notebook), "linen", MediaKind.NOTEBOOK))
    }

    @Test fun gamePackageRatiosFollowPlatform() {
        assertEquals(1.59f, coverRatio(game("gba")), 0.001f)
        assertEquals(1.09f, coverRatio(game("nds")), 0.001f)
        assertEquals(.79f, coverRatio(game("gbc", "ja")), 0.001f)
        assertEquals(.79f, coverRatio(game("gbc", "en")), 0.001f) // Language is not region evidence.
        assertEquals(1.13f, coverRatio(game("psx")), 0.001f)
        assertEquals(.711f, coverRatio(game("ps2")), 0.001f)
        assertEquals(1.38f, coverRatio(game("snes")), 0.001f)
        assertEquals(105f / 190f, coverRatio(game("sfc")), 0.001f)
    }

    @Test fun kanzenbanUsesEditionEvidenceNotDisplayText() {
        val original = comic("294bd5524371e4c45e340283", "Renamed", "Renamed", "cover", spine = "spine")
        val item = original.copy(files = original.files.map { it.copy(sha256 = "686676e50cc0174d348120b7f8c94509c44894a1918e849775891596a8914684") })
        assertEquals(.69f, coverRatio(item), .001f)
        assertEquals(10.37f, spineObjectWidth(item, 24.dp, 122.dp).value, .01f)
        assertEquals(.66f, coverRatio(comic("jp", "ドラゴンボール 完全版 1", "ドラゴンボール 完全版", "cover")), .001f)
        assertEquals(.66f, coverRatio(original), .001f) // Replaced payload does not inherit evidence.
    }

    @Test fun shelfSpinesIncludeEveryEdition() {
        val items = (1..30).map { comic("$it", "Volume $it", "Series", null) }

        val rendered = shelfSpineItems(items)

        assertEquals(items, rendered)
        assertEquals("30", rendered.last().id)
    }

    @Test fun shelfCoversIncludeEveryEditionBeyondFormerHomeCap() {
        val items = (1..30).map { comic("$it", "Volume $it", "Series", null) }

        val rendered = shelfCoverItems(items)

        assertEquals(items, rendered)
        assertEquals("30", rendered.last().id)
    }

    @Test fun musicLibrariesOpenAsSpinesByDefault() {
        assertEquals(LibraryLayout.SPINES, defaultLibraryLayout(MediaKind.MUSIC))
        assertEquals(LibraryLayout.COVERS, defaultLibraryLayout(MediaKind.COMIC))
    }

    @Test fun detailThumbnailsFitPhysicalRatiosInsideAStableStage() {
        val gba = detailThumbnailSize(game("gba"))
        val ps2 = detailThumbnailSize(game("ps2"))

        assertEquals(58f, gba.width.value, .001f)
        assertEquals(36.478f, gba.height.value, .001f)
        assertEquals(41.238f, ps2.width.value, .001f)
        assertEquals(58f, ps2.height.value, .001f)
    }

    @Test fun failedSuppliedSpineFallsBackToCoverMaterialAndUrlChangesResetTheInput() {
        assertNull(fallbackSpineMaterialArtworkUrl("spine-a", spineFailed = false, coverUrl = "cover"))
        assertEquals("cover", fallbackSpineMaterialArtworkUrl("spine-a", spineFailed = true, coverUrl = "cover"))
        assertEquals("cover", fallbackSpineMaterialArtworkUrl(null, spineFailed = false, coverUrl = "cover"))
        assertNull(fallbackSpineMaterialArtworkUrl("spine-b", spineFailed = false, coverUrl = "cover"))
    }

    @Test fun generatedSpinesUsePackageMaterialUnlessArtworkProvidesAColor() {
        assertEquals(0xFF102B56.toInt(), generatedSpineMaterialColor(PhysicalPackageKind.PS2_KEEP_CASE, null))
        assertEquals(0xFF238A55.toInt(), generatedSpineMaterialColor(PhysicalPackageKind.GBA_CARTON, 0xFF238A55.toInt()))
        assertTrue(spineMaterialIsLight(0xFFBAC5CA.toInt()))
        assertTrue(!spineMaterialIsLight(0xFF102B56.toInt()))
    }

    @Test fun fallbackSpineColorComesFromProminentCoverArtwork() {
        val white = 0xFFFFFFFF.toInt()
        val deepRed = 0xFF9A2418.toInt()
        val result = representativeArtworkColor(IntArray(80) { if (it < 52) deepRed else white })

        requireNotNull(result)
        assertTrue(result.red > result.green * 2f)
        assertTrue(result.red > result.blue * 2f)
    }

    @Test fun shelfSpinesUseTheSamePhysicalDepthAsTheProjectedPackage() {
        assertEquals(16.57f, spineObjectWidth(game("gba"), 24.dp, 72.05.dp).value, 0.01f)
        assertEquals(21.96f, spineObjectWidth(game("gbc"), 24.dp, 122.dp).value, 0.01f)
        assertEquals(9.03f, spineObjectWidth(game("ps2"), 24.dp, 122.dp).value, 0.01f)
        assertEquals(19.29f, spineObjectWidth(game("snes"), 24.dp, 75.64.dp).value, 0.01f)
    }

    @Test fun gamePlatformsResolveToRecognizablePhysicalConstructions() {
        assertEquals(PhysicalPackageKind.PS2_KEEP_CASE, physicalPackageSpec(game("ps2")).kind)
        assertEquals(PhysicalPackageKind.PS1_JEWEL_CASE, physicalPackageSpec(game("psx")).kind)
        assertEquals(PhysicalPackageKind.GBA_CARTON, physicalPackageSpec(game("gba")).kind)
        assertEquals(PhysicalPackageKind.NDS_KEEP_CASE, physicalPackageSpec(game("nds")).kind)
        assertEquals(PhysicalPackageKind.GB_CARTON, physicalPackageSpec(game("gb")).kind)
        assertEquals(PhysicalPackageKind.GBC_CARTON, physicalPackageSpec(game("gbc")).kind)
        assertEquals(PhysicalPackageKind.SNES_CARTON, physicalPackageSpec(game("snes")).kind)
        assertEquals(PhysicalPackageKind.SFC_CARTON, physicalPackageSpec(game("sfc")).kind)
    }

    @Test fun japaneseHeartGoldUsesThePokewalkerOuterCarton() {
        val heartGold = game("nds", "en").copy(id = "45f35e82758bbd520fa69fc6", title = "Renamed edition",
            files = listOf(MediaFile("file", "primary", 0, "", "", "", 1,
                "e912cb9bcd2a5f122deb1a660af15e4383d249d0a88ba8ed61f670832081d43a", "")))
        val spec = physicalPackageSpec(heartGold)
        assertEquals(PhysicalPackageKind.NDS_POKEWALKER_CARTON, spec.kind)
        assertTrue(spec.kind.isCarton())
        assertEquals(1.09f, spec.faceRatio, .001f)
        assertEquals(171f / 640f, spec.depthRatio, .001f)
        assertEquals(48.09f, spineObjectWidth(heartGold, 25.dp, 180.dp).value, .01f)
    }

    @Test fun otherDsEditionsKeepTheirThinCase() {
        assertEquals(PhysicalPackageKind.NDS_KEEP_CASE, physicalPackageSpec(game("nds", "ja").copy(title = "Tetris DS")).kind)
        assertEquals(PhysicalPackageKind.NDS_KEEP_CASE, physicalPackageSpec(game("nds", "en").copy(title = "ポケットモンスター ハートゴールド")).kind)
        assertEquals(PhysicalPackageKind.NDS_KEEP_CASE, physicalPackageSpec(game("nds", "ja").copy(title = "HeartGold custom build")).kind)
    }

    private fun game(platform: String, language: String? = null) = MediaItem(
        platform, "games", MediaKind.GAME, platform, platform, null, null, emptyMap(), emptyList(),
        MediaDetails.Game(platform, platform, "retroarch", "file", null, language),
    )

    private fun comic(id: String, title: String, series: String, cover: String?, cached: Boolean = false, spine: String? = null): MediaItem {
        val file = MediaFile("$id-file", "primary", 0, "$id.cbz", "$id.cbz", "application/zip", 12, "hash", "url", if (cached) "content://$id" else null)
        val artwork = buildMap {
            cover?.let { put("cover", listOf(it)) }
            spine?.let { put("spine", listOf(it)) }
        }
        return MediaItem(
            id, comics.id, MediaKind.COMIC, title, title, null, null,
            artwork, listOf(file), MediaDetails.Comic(series, null),
        )
    }
}
