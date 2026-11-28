package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.detail.PackageFaceRole
import com.sblock.cloudshelf.ui.detail.drawSpiralNotebookPanel
import com.sblock.cloudshelf.ui.detail.spiralRingCenters
import org.junit.Assert.*
import org.junit.Test

class SpiralNotebookRenderingTest {
    private fun notebook() = SpineVisualReviewTest().fixtures().first { it.kind == MediaKind.NOTEBOOK }

    @Test fun coverFinishDoesNotChangeAcceptedGeometryOrContents() {
        val before = notebook()
        val details = before.details as MediaDetails.Notebook
        val after = before.copy(details = details.copy(coverColor = "#202021", coverStyle = "plain"))
        assertEquals(physicalPackageSpec(before).record, physicalPackageSpec(after).record)
        assertEquals(before.files, after.files)
        assertEquals(details.copy(coverColor = "#202021", coverStyle = "plain"), after.details)
        assertEquals(23, spiralRingCenters(210f).size)
        assertEquals(7f, spiralRingCenters(210f).first())
        assertEquals(203f, spiralRingCenters(210f).last())
        for (height in listOf(50f, 148f, 210f, 297f, 500f)) {
            val centers = spiralRingCenters(height)
            assertTrue(centers.zipWithNext().all { (a, b) -> b > a })
            assertTrue(centers.all { it > 3f && it < height - 3f })
        }
    }

    @Test fun bindingHasGoldWireAndOpenGapsRatherThanAPrintedSpine() {
        val spec = physicalPackageSpec(notebook())
        val image = render(spec, PackageFaceRole.SPINE)
        val cy = spiralRingCenters(spec.record.heightMm).first()
        val row = ((cy + 1.95f) * 8).toInt()
        assertTrue((0 until image.width).any { x -> gold(image.getPixel(x, row)) })
        // The edge outside each loop remains transparent, not a rectangular bound-book slab.
        assertEquals(0, Color.alpha(image.getPixel(0, ((cy + 4f) * 8).toInt())))
    }

    @Test fun frontAndBackKeepTheBindingOnOppositeEdges() {
        val item = notebook()
        val spec = physicalPackageSpec(item.copy(details = (item.details as MediaDetails.Notebook).copy(coverColor = "#202021", coverStyle = "plain")))
        val front = render(spec, PackageFaceRole.FRONT)
        val back = render(spec, PackageFaceRole.BACK)
        fun goldCount(image: Bitmap, left: Int, right: Int): Int {
            var count = 0
            for (y in 0 until image.height) for (x in left until right) if (gold(image.getPixel(x, y))) count++
            return count
        }
        assertTrue(goldCount(front, 0, 12 * 8) > 500)
        assertEquals(0, goldCount(front, front.width - 12 * 8, front.width))
        assertTrue(goldCount(back, back.width - 12 * 8, back.width) > 500)
        assertEquals(0, goldCount(back, 0, 12 * 8))
        assertTrue(Color.red(front.getPixel(80 * 8, 120 * 8)) < 60)
    }

    private fun render(spec: PhysicalPackageSpec, role: PackageFaceRole): Bitmap {
        val width = if (role == PackageFaceRole.SPINE) spec.record.depthMm else spec.record.widthMm
        val image = Bitmap.createBitmap((width * 8).toInt(), (spec.record.heightMm * 8).toInt(), Bitmap.Config.ARGB_8888)
        val canvas = Canvas(image)
        canvas.scale(8f, 8f)
        drawSpiralNotebookPanel(canvas, spec, role, null, "My Notebook")
        return image
    }

    private fun gold(c: Int) = Color.alpha(c) > 150 && Color.red(c) > 130 && Color.red(c) > Color.blue(c) * 1.25f && Color.green(c) > Color.blue(c) * 1.1f
}
