package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.*
import org.junit.Assert.*
import org.junit.Test

class ArtworkPackageIndependenceTest {
    private val approved = listOf(
        "3564854d07b01ab672a977f7" to "0bb8a3f51f130dfdf62cd6f78550fd4bfc66a80672545225e23b984a0712a648",
        "bdd94f5a29cb1befad737fe3" to "40f9bf5f8f463e577b49c61eee4d9fbb9f5da729376913a2056116a93231b4d1",
        "4f6cf68940097269f33d560b" to "fde2b99d2409105a5ca414f1346ce89d2217b4f1c13fc8a0229a7e87c582bb49",
        "e0d7a20cd9cdd9a73abbeadb" to "7187333502021addc80ce27d5b0b4316dcac9318871e1c3ed5ed474b10177b65",
    )
    private fun game(id: String, payload: String) = MediaItem(
        id, "games", MediaKind.GAME, "Title", "Title", null, null,
        mapOf("cover" to listOf("http://server/api/v1/items/$id/assets/cover/0")),
        listOf(MediaFile(id, "primary", 0, "game.sfc", "game.sfc", "application/octet-stream", 1, payload, "rom")),
        MediaDetails.Game("sfc", "sfc", "retroarch", id, null),
    )

    @Test fun versionedArtworkDoesNotChangeApprovedPackageGeometryOrPresentation() {
        for ((id, payload) in approved) {
            val item = game(id, payload)
            val spec = physicalPackageSpec(item)
            val previous = catalogPackageRecord(item) ?: packageRecord(item, PhysicalPackageKind.SFC_CARTON, 190f, 105f / 190f, 28f)
            assertEquals(previous, spec.record)
            assertEquals(CollectionPresentation.RETAIL, spec.record.presentation)
            val updated = item.copy(artwork = mapOf("cover" to listOf(item.coverUrl + "?artworkRevision=" + "a".repeat(32))))
            assertEquals(spec, physicalPackageSpec(updated))
            assertEquals(spec, physicalPackageSpec(updated.copy(title = "Translated")))
        }
    }

    @Test fun suppliedPackageMetadataStillTakesPrecedence() {
        val (id, payload) = approved.first()
        val item = game(id, payload)
        val record = physicalPackageSpec(item).record.copy(provenance = PackageProvenance.VERIFIED_EDITION, depthMm = 31f)
        assertEquals(record, physicalPackageSpec(item.copy(packageRecord = record)).record)
    }
}
