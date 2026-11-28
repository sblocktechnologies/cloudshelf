package com.sblock.cloudshelf.ui.collection

import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.core.model.PackagePanel
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.io.File

class PackageInventoryTest {
    @Test fun all33ObjectsResolveAndPublishReviewableGeometry() {
        val items = SpineVisualReviewTest().fixtures()
        val fixture = JSONObject(InstrumentationRegistry.getInstrumentation().context.assets.open("spine-review/catalog.json").bufferedReader().readText()).getJSONArray("items")
        val rows = JSONArray()
        fun panel(p: PackagePanel) = JSONArray(listOf(p.left, p.top, p.right, p.bottom))
        for (item in items) {
            val spec = physicalPackageSpec(item)
            val record = spec.record
            val h = spineObjectHeight(item, ShelfLayout.referenceHeight)
            val width = spineObjectWidth(item, ShelfLayout.gap, h)
            assertEquals(record.heightMm * ShelfLayout.dpPerMm, h.value, .001f)
            assertEquals(record.depthMm * ShelfLayout.dpPerMm, width.value, .001f)
            assertEquals(spec, physicalPackageSpec(item.copy(title = "Translated title", artwork = emptyMap())))
            val row = JSONObject().put("id", item.id).put("title", item.title)
                .put("editionIdentity", record.editionIdentity).put("format", spec.kind.name)
                .put("dimensionsMm", JSONArray(listOf(record.widthMm, record.heightMm, record.depthMm)))
                .put("spineDp", JSONArray(listOf(width.value, h.value)))
                .put("provenance", record.provenance.name).put("source", record.source)
                .put("region", record.region).put("presentation", record.presentation.name)
                .put("material", record.material.name).put("frontPanel", panel(record.front))
                .put("spinePanel", panel(record.spine)).put("backPanel", panel(record.back))
            val source = (0 until fixture.length()).map { fixture.getJSONObject(it) }.first { it.getString("id") == item.id }
            val placements = JSONObject()
            val panels = source.getJSONObject("panels")
            for (role in panels.keys()) {
                val asset = panels.getJSONObject(role)
                val dimensions = asset.optJSONArray("sourceSize") ?: continue
                val bounds = when (role) { "spine" -> record.spine; "back" -> record.back; else -> record.front }
                val sourceRatio = dimensions.getDouble(0).toFloat() / dimensions.getDouble(1).toFloat()
                val targetRatio = (if (role == "spine") spec.depthRatio else spec.faceRatio) * bounds.width / bounds.height
                placements.put(role, JSONObject().put("sourceRatio", sourceRatio).put("panelRatio", targetRatio)
                    .put("containBounds", panel(fittedArtworkPanel(sourceRatio, targetRatio)))
                    .put("geometryConflict", artworkGeometryConflict(sourceRatio, targetRatio))
                    .put("sourceSha256", asset.getString("sourceSha256")))
            }
            row.put("artPlacement", placements)
            rows.put(row)
        }
        assertEquals(33, rows.length())
        val output = File(InstrumentationRegistry.getInstrumentation().targetContext.getExternalFilesDir(null), "spine-review/inventory.json")
        output.parentFile!!.mkdirs()
        output.writeText(JSONObject().put("sourceCount", 114).put("dpPerMm", ShelfLayout.dpPerMm).put("items", rows).toString(2))
    }
}
