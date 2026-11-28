package com.sblock.cloudshelf.ui.collection

import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.core.model.*
import org.junit.Assert.*
import org.junit.Test

class PackageContractTest {
    private fun game(id: String = "item", platform: String = "ps2") = MediaItem(id, "games", MediaKind.GAME,
        "Title", "Title", null, null, emptyMap(), emptyList(), MediaDetails.Game(platform, platform, "retroarch", "file", null))

    @Test fun equalPackagesHaveEqualGeometryForAllIdsArtAndDownloadStates() {
        val expected = game()
        for (index in 0 until 256) for (state in DownloadState.entries) {
            val item = expected.copy(id = "id-$index", artwork = if (index % 2 == 0) emptyMap() else mapOf("spine" to listOf("scan")), downloadState = state)
            assertEquals(physicalPackageSpec(expected).record.heightMm, physicalPackageSpec(item).record.heightMm, 0f)
            assertEquals(spineObjectHeight(expected, ShelfLayout.referenceHeight), spineObjectHeight(item, ShelfLayout.referenceHeight))
            assertEquals(spineObjectWidth(expected, 0.dp, 152.dp), spineObjectWidth(item, 48.dp, 152.dp))
        }
    }

    @Test fun sharedDensityUsesMillimetersNotAspectRatioBands() {
        val ps2 = game()
        val ps1 = game(platform = "psx")
        assertEquals(190f, spineObjectHeight(ps2, ShelfLayout.referenceHeight).value, .001f)
        assertEquals(125f, spineObjectHeight(ps1, ShelfLayout.referenceHeight).value, .001f)
        assertEquals(14.06f, spineObjectWidth(ps2, 48.dp, 190.dp).value, .001f)
    }

    @Test fun suppliedRecordMustMatchStableEditionIdentity() {
        val item = game()
        val override = packageRecord(item, PhysicalPackageKind.GBA_CARTON, 110f, 1.4f, 24f,
            source = "Measured fixture", provenance = PackageProvenance.VERIFIED_EDITION, region = "JP")
        assertEquals(override, physicalPackageSpec(item.copy(packageRecord = override)).record)
        assertNotEquals(override, physicalPackageSpec(item.copy(id = "different", packageRecord = override)).record)
        assertEquals(override, physicalPackageSpec(item.copy(title = "Translated", packageRecord = override)).record)
    }

    @Test fun explicitMaterialChangesConstructionWithoutChangingGeometry() {
        val item = game()
        val record = physicalPackageSpec(item).record.copy(material = PackageMaterial.PAPER)
        val spec = physicalPackageSpec(item.copy(packageRecord = record))
        assertTrue(spec.kind.isPrint())
        assertEquals(record.widthMm / record.heightMm, spec.faceRatio, 0f)
        assertEquals(record.depthMm / record.heightMm, spec.depthRatio, 0f)
    }

    @Test fun unknownPackagesDeclareEstimatesAndSource() {
        val record = physicalPackageSpec(game(platform = "unknown")).record
        assertEquals(PackageProvenance.ESTIMATED, record.provenance)
        assertTrue(record.source.isNotBlank())
        assertNull(record.region)
    }

    @Test fun containTransformPreservesEveryPixelWithoutNonUniformScale() {
        for (source in listOf(.085f, 183f / 1359f, .69f, 1f, 1.81f, 16f / 9f)) {
            for (target in listOf(.085f, .115f, .69f, 1f, 1.81f)) {
                val panel = fittedArtworkPanel(source, target)
                assertEquals(source, target * panel.width / panel.height, .0001f)
                assertTrue(panel.left >= 0f && panel.right <= 1f && panel.top >= 0f && panel.bottom <= 1f)
                assertTrue(panel.width == 1f || panel.height == 1f)
            }
        }
        assertTrue(artworkGeometryConflict(183f / 1359f, .115f))
        assertFalse(artworkGeometryConflict(.085f, .085f))
    }

    @Test fun cropTransformFillsEveryFaceWithoutNonUniformScale() {
        for (source in listOf(.55f, .975f, 1f, 1.173f, 16f / 9f)) {
            for (target in listOf(.69f, 1f, 1.38f)) {
                val crop = croppedArtworkSource(source, target)
                assertEquals(target, source * crop.width / crop.height, .0001f)
                assertTrue(crop.left >= 0f && crop.right <= 1f && crop.top >= 0f && crop.bottom <= 1f)
                assertTrue(crop.width == 1f || crop.height == 1f)
            }
        }
        val gamerip = croppedArtworkSource(440f / 800f, 1f)
        assertEquals(0f, gamerip.left)
        assertEquals(1f, gamerip.right)
        assertTrue(gamerip.top > 0f && gamerip.bottom < 1f)
        val videoFrame = croppedArtworkSource(16f / 9f, 1f)
        assertEquals(0f, videoFrame.top)
        assertEquals(1f, videoFrame.bottom)
        assertTrue(videoFrame.left > 0f && videoFrame.right < 1f)
    }

    @Test fun generatedLabelContrastExceedsFourPointFiveToOne() {
        fun luminance(color: Int): Double {
            fun channel(shift: Int): Double {
                val n = (color ushr shift and 255) / 255.0
                return if (n <= .04045) n / 12.92 else Math.pow((n + .055) / 1.055, 2.4)
            }
            return .2126 * channel(16) + .7152 * channel(8) + .0722 * channel(0)
        }
        assertTrue((luminance(GeneratedLabelForeground) + .05) / (luminance(GeneratedLabelBackground) + .05) >= 4.5)
    }

    @Test fun physicalDifferencesAndPayloadContractsRemainSeparate() {
        val item = game()
        val changed = item.copy(packageRecord = collectionPackage(item, CollectionPresentation.CUSTOM_DIGITAL))
        assertEquals(item.files, changed.files)
        assertEquals(item.details, changed.details)
        assertNotEquals(physicalPackageSpec(item).kind, physicalPackageSpec(changed).kind)
    }

    @Test fun panelAndDimensionValidationRejectsInvalidValues() {
        for (value in listOf(0f, -1f, Float.NaN, Float.POSITIVE_INFINITY)) {
            assertThrows(IllegalArgumentException::class.java) { packageRecord(game(), PhysicalPackageKind.GENERIC, value, 1f, 10f) }
        }
        assertThrows(IllegalArgumentException::class.java) { PackagePanel(left = .9f, right = .1f) }
    }
}
