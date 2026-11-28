package com.sblock.cloudshelf.ui.detail

import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.collection.PhysicalPackageKind
import com.sblock.cloudshelf.ui.collection.physicalPackageSpec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaDetailLayoutTest {
    @Test fun rotationTracksDirectlyThenResistsAtThePhysicalLimit() {
        assertEquals(12f, resistedRotation(0f, 12f, 58f, 72f), .001f)
        assertEquals(60.4f, resistedRotation(58f, 10f, 58f, 72f), .001f)
        assertEquals(72f, resistedRotation(71f, 10f, 58f, 72f), .001f)
    }

    @Test fun tankobonPageCountDefinesPhysicalThicknessEvenWithSpineArtwork() {
        val item = media(
            kind = MediaKind.COMIC,
            details = MediaDetails.Comic(series = "Dragonball Kanzenban", number = 1.0, pageCount = 234),
            artwork = mapOf("spine" to listOf("spine")),
        )

        assertEquals(.0807f, physicalDepthRatio(item), .001f)
    }

    @Test fun bookPageCountSetsThicknessOnlyWithoutSpineArtwork() {
        fun depth(pages: Int?, artwork: Map<String, List<String>> = emptyMap()) =
            physicalPackageSpec(media(MediaKind.BOOK, MediaDetails.Book(null, null, pageCount = pages), artwork)).record.depthMm

        assertEquals(19.95f, depth(null), .001f)
        assertEquals(20.4f, depth(300), .001f)
        assertEquals(61f, depth(1844), .001f)
        assertEquals(5.784f, depth(10), .001f)
        assertEquals(19.95f, depth(1844, mapOf("spine" to listOf("spine"))), .001f)
    }

    @Test fun gameBoxesUsePlatformSpecificDepth() {
        assertEquals(.23f, physicalDepthRatio(game("gba")), .001f)
        assertEquals(.115f, physicalDepthRatio(game("nds")), .001f)
        assertEquals(.18f, physicalDepthRatio(game("gbc")), .001f)
        assertEquals(.078f, physicalDepthRatio(game("psx")), .001f)
        assertEquals(.074f, physicalDepthRatio(game("ps2")), .001f)
        assertEquals(.255f, physicalDepthRatio(game("snes")), .001f)
        assertEquals(28f / 190f, physicalDepthRatio(game("sfc")), .001f)
    }

    @Test fun constructionMaterialStaysPlatformSpecificWhileFallbackSpineUsesCoverColor() {
        val coverRed = 0xFF9A2418.toInt()

        assertEquals(0xFF102B56.toInt(), packageConstructionColor(PhysicalPackageKind.PS2_KEEP_CASE))
        assertEquals(0xFF667174.toInt(), packageConstructionColor(PhysicalPackageKind.PS1_JEWEL_CASE))
        assertEquals(0xFFBAC5CA.toInt(), packageConstructionColor(PhysicalPackageKind.CD_JEWEL_CASE))
        assertEquals(0xFF343839.toInt(), packageConstructionColor(PhysicalPackageKind.GB_CARTON))
        assertEquals(0xFF4B4058.toInt(), packageConstructionColor(PhysicalPackageKind.GBC_CARTON))
        assertEquals(0xFF5A4635.toInt(), packageConstructionColor(PhysicalPackageKind.SNES_CARTON))
        assertEquals(0xFF675D50.toInt(), packageConstructionColor(PhysicalPackageKind.SFC_CARTON))
        assertEquals(coverRed, packageFallbackSpineColor(PhysicalPackageKind.PS2_KEEP_CASE, coverRed))
    }

    @Test fun booksAreBoardsPagesAndARoundedSpineWhileCasesAreBoxes() {
        val book = physicalPackageSpec(media(MediaKind.BOOK, MediaDetails.Book(null, null, null, null)))
        val comic = physicalPackageSpec(media(MediaKind.COMIC, MediaDetails.Comic("Series", 1.0, pageCount = 200)))
        val cd = physicalPackageSpec(media(
            MediaKind.MUSIC,
            MediaDetails.Music("Artist", null, "artist", "Album", null, "album", null, 1, 1, 1, 1, 2024, "2024", emptyList(), 60.0, "flac"),
        ))
        assertEquals(PhysicalPackageKind.CD_JEWEL_CASE, cd.kind)

        // A hardback: boards stand proud of the pages and the spine is rounded.
        val hardback = requireNotNull(bookShape(book))
        assertTrue(hardback.overhang > 0f)
        assertTrue(hardback.bulge >= .8f)
        // The boards and the pages between them fill the declared depth exactly.
        assertTrue(hardback.board * 2f < book.record.depthMm)
        // A paperback: a thin cover flush with the pages and a nearly flat spine.
        val paperback = requireNotNull(bookShape(comic))
        assertEquals(0f, paperback.overhang, 0f)
        assertTrue(paperback.board < hardback.board)
        assertTrue(paperback.bulge < hardback.bulge)
        // Cases and cartons are not books: they have shapes of their own, or stay boxes.
        assertNull(bookShape(cd))
        assertNull(bookShape(physicalPackageSpec(game("ps2"))))
        assertNull(bookShape(physicalPackageSpec(game("snes"))))
    }

    @Test fun aKeepCaseOutlineIsClosedRoundedAndFillsTheDeclaredDepth() {
        val outline = CaseOutline()
        val w = 135f
        val h = 190f
        val d = 14f
        outline.build(w, h, d, round = 2.2f, spineCorner = 2.3f, foreCorner = 4.6f)
        // Two corners of three points at the hinge, two of five at the opening.
        assertEquals(16, outline.count)
        val sides = (0 until outline.count).map { outline.side[it] }
        for (side in listOf(CaseOutline.SPINE, CaseOutline.TOP, CaseOutline.FORE, CaseOutline.BOTTOM)) {
            assertEquals("one straight side of each kind", 1, sides.count { it == side })
        }
        // Every point lies on the declared outline: within the box, touching each of its four sides.
        for (i in 0 until outline.count) {
            assertTrue(kotlin.math.abs(outline.x[i]) <= w / 2f + 1e-3f)
            assertTrue(kotlin.math.abs(outline.y[i]) <= h / 2f + 1e-3f)
        }
        assertEquals(-w / 2f, (0 until outline.count).minOf { outline.x[it] }, 1e-3f)
        assertEquals(w / 2f, (0 until outline.count).maxOf { outline.x[it] }, 1e-3f)
        // The rounds run from the front face to the back face, so the depth is exactly the declared one.
        assertEquals(d / 2f, outline.ringZ.first(), 1e-4f)
        assertEquals(-d / 2f, outline.ringZ.last(), 1e-4f)
        assertEquals(0f, outline.ringInset[CaseOutline.WALL], 1e-4f)
        // The spine drawing wraps the rounds, so its path is a little longer than the depth.
        assertTrue(outline.wrapLength > d && outline.wrapLength < d + 2.2f * 1.6f)
    }

    @Test fun boundNotebooksFollowTheirBindingAndSpiralOnesKeepTheirOwnDrawing() {
        fun notebook(binding: String) = physicalPackageSpec(media(
            MediaKind.NOTEBOOK,
            MediaDetails.Notebook(null, "#31546f", "linen", binding, 148f, 210f, "grid", 7f, 200, 1, "now"),
        ))
        assertTrue(requireNotNull(bookShape(notebook("casebound"))).overhang > 0f)
        assertEquals(0f, requireNotNull(bookShape(notebook("perfect"))).overhang, 0f)
        assertNull(bookShape(notebook("spiral")))
    }

    @Test fun summaryPrefersTheLongTextAndDoesNotRepeatTheShortOne() {
        fun text(summary: String?, description: String?) =
            detailSummary(media(MediaKind.BOOK, MediaDetails.Book(null, null)).copy(summary = summary, description = description))
        assertNull(text(null, " "))
        assertEquals("Short.", text("Short.", null))
        assertEquals("Short. Then the rest.", text("Short.", "Short. Then the rest."))
        assertEquals("A puzzle game.\nThe North American edition.", text("A puzzle game.", "The North American edition."))
    }

    @Test fun factsDropPublisherSubjectChainsAndNameLanguages() {
        assertEquals("Science fiction, Horror tales", displayGenres(listOf("Science fiction", "Horror tales", "Monsters--Fiction", "Science fiction")))
        assertNull(displayGenres(listOf("Scientists--Fiction", " ")))
        assertEquals("French", languageDisplayName("fr"))
        assertEquals("16.0 MB", formatBytes(16_777_216))
        assertEquals("670 KB", formatBytes(686_080))
    }

    @Test fun notebookPackageUsesConfiguredPageRatioBindingAndPageCountThickness() {
        val spiral = physicalPackageSpec(media(
            MediaKind.NOTEBOOK,
            MediaDetails.Notebook(null, "#31546f", "linen", "spiral", 148f, 210f, "grid", 7f, 200, 1, "now"),
        ))
        assertEquals(PhysicalPackageKind.NOTEBOOK_SPIRAL, spiral.kind)
        assertEquals(148f / 210f, spiral.faceRatio, .001f)
        assertEquals(.0975f, spiral.depthRatio, .001f)
        assertEquals("#31546f", spiral.coverColor)
    }

    @Test fun contentLanguageNamesUseTheContentLanguage() {
        assertEquals("日本語", languageDisplayName("ja"))
        assertEquals("English", languageDisplayName("en-US"))
    }

    @Test fun artworkRolesMapToTheExpectedPhysicalFaces() {
        val item = media(
            kind = MediaKind.GAME,
            details = MediaDetails.Game("ps2", "PlayStation 2", "play", "file", null),
            artwork = mapOf(
                "cover" to listOf("front"),
                "spine" to listOf("spine"),
                "back" to listOf("back"),
            ),
        )

        assertEquals(PackageArtworkUrls("front", "spine", "back"), packageArtworkUrls(item))
    }

    @Test fun anyTurnMapsToOneAngleBetweenMinusAndPlusAHalfTurn() {
        assertEquals(-170f, normalizedPackageRotation(190f), .001f)
        assertEquals(0f, normalizedPackageRotation(720f), .001f)
        assertEquals(170f, normalizedPackageRotation(-190f), .001f)
    }

    private fun game(platform: String) = media(
        kind = MediaKind.GAME,
        details = MediaDetails.Game(platform, platform, "retroarch", "file", null),
    )

    private fun media(
        kind: MediaKind,
        details: MediaDetails,
        artwork: Map<String, List<String>> = emptyMap(),
    ) = MediaItem(
        id = "item",
        libraryId = "library",
        kind = kind,
        title = "Item",
        sortTitle = "Item",
        summary = null,
        description = null,
        artwork = artwork,
        files = emptyList(),
        details = details,
    )
}
