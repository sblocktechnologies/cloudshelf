package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.*
import org.junit.Assert.*
import org.junit.Test

class GameArtworkRepairTest {
    private val zelda = MediaItem("dac7afc5904243aedd43c03c", "games", MediaKind.GAME,
        "ゼルダの伝説 神々のトライフォース", "Zelda", null, null, emptyMap(),
        listOf(MediaFile("rom", "primary", 0, "", "", "", 1,
            "794e040b02c7591b59ad8843b51e7c619b88f87cddc6083a8e7a4027b96a2271", "")),
        MediaDetails.Game("sfc", "Super Famicom", "retroarch", "file", null, "ja"))

    @Test fun japaneseZeldaUsesPortraitCartonInEveryArtworkState() {
        for (art in listOf(emptyMap(), mapOf("cover" to listOf("new-cover")), mapOf("spine" to listOf("official")))) {
            val spec = physicalPackageSpec(zelda.copy(title = "Renamed", artwork = art))
            assertEquals(283f / 512f, spec.faceRatio, .0001f)
            assertEquals(190f, spec.record.heightMm, .001f)
            assertEquals("JP", spec.record.region)
            assertEquals(PackageProvenance.ESTIMATED, spec.record.provenance)
        }
    }

    @Test fun editionEvidenceDoesNotApplyToAnotherEditionOrPayload() {
        for (item in listOf(zelda.copy(id = "other"), zelda.copy(files = emptyList()), zelda.copy(libraryId = "other"))) {
            val record = physicalPackageSpec(item).record
            assertNull(record.region)
            assertTrue(record.source.startsWith("Legacy format proportions"))
        }
    }

    @Test fun japaneseBlack2UsesItsExactSpinePanelRatio() {
        val item = MediaItem("4159a514924a87fb1e1a868c", "games", MediaKind.GAME, "Renamed", "Black 2", null, null,
            emptyMap(), listOf(MediaFile("rom", "primary", 0, "", "", "", 1,
                "55a26a3d4b5669ab50e36804b2975fcf598427df7e07341542f075b505daab0b", "")),
            MediaDetails.Game("nds", "Nintendo DS", "retroarch", "file", null, "ja"))
        val spec = physicalPackageSpec(item)
        assertEquals(64f / 508f, spec.depthRatio, .0001f)
        assertEquals("JP", spec.record.region)
        assertEquals(PackageProvenance.ESTIMATED, spec.record.provenance)
    }

    @Test fun platformBrandIsIndependentOfTitleAndBoxShape() {
        assertEquals(GameSpineSystem.SUPER_FAMICOM, gameSpineSystem("sfc"))
        assertEquals(GameSpineSystem.SUPER_NINTENDO, gameSpineSystem("snes"))
        assertEquals(GameSpineSystem.GAMECUBE, gameSpineSystem("gc"))
        assertEquals(GameSpineSystem.PLAYSTATION, gameSpineSystem("psx"))
        assertEquals(GameSpineSystem.GAME_BOY_COLOR, gameSpineSystem("gbc"))
        assertNull(gameSpineSystem("unknown"))
        assertNull(gameSpineSystem(null))
    }
}
