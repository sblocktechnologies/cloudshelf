package com.sblock.cloudshelf.ui.detail

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.ui.collection.PhysicalPackageKind
import com.sblock.cloudshelf.ui.collection.SpineVisualReviewTest
import com.sblock.cloudshelf.ui.collection.physicalPackageSpec
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * Spine art of the wrong shape is never cut: it is fitted whole and its outermost row or column fills
 * the rest of the face. Before this, a spine image narrower than its book lost its title off the ends.
 */
@RunWith(AndroidJUnit4::class)
class SpineFitTest {
    // A bound book or comic from the shelf fixtures: a printed spine with no platform band drawn over it.
    private val book = SpineVisualReviewTest().fixtures().first {
        physicalPackageSpec(it).kind in setOf(PhysicalPackageKind.BOUND_BOOK, PhysicalPackageKind.COMIC_BOOK)
    }
    private val spec = physicalPackageSpec(book)

    /** Green art with a marker colour along two opposite edges. */
    private fun art(width: Int, height: Int, marker: Int, alongTopAndBottom: Boolean) =
        Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).apply {
            eraseColor(Color.rgb(20, 140, 40))
            val band = if (alongTopAndBottom) maxOf(2, height / 25) else maxOf(2, width / 10)
            for (y in 0 until height) for (x in 0 until width) {
                val edge = if (alongTopAndBottom) y < band || y >= height - band else x < band || x >= width - band
                if (edge) setPixel(x, y, marker)
            }
        }

    /** The spine face drawn flat at the package's own shape. */
    private fun drawSpine(spine: Bitmap): Bitmap {
        val height = 1000
        val width = (height * spec.depthRatio).toInt().coerceAtLeast(20)
        val out = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val content = PackageFaceContent(spec, null, spine, null, null, book.title, null, null, book.kind)
        drawFace(Canvas(out), flatPackageFace(PackageFaceRole.SPINE, 0f, 0f, width.toFloat(), height.toFloat()), content)
        return out
    }

    private fun isMarker(pixel: Int, red: Boolean) =
        if (red) Color.red(pixel) > 150 && Color.green(pixel) < 100 else Color.blue(pixel) > 150 && Color.green(pixel) < 100

    @Test fun narrowArtKeepsItsEnds() {
        // Far narrower than the book's spine, with red along its top and bottom: the title's place.
        val face = drawSpine(art(width = 40, height = 1600, marker = Color.RED, alongTopAndBottom = true))
        val middle = face.width / 2
        assertTrue("The top of the art is on the face, not cut off", (0 until face.height / 10).any { isMarker(face.getPixel(middle, it), red = true) })
        assertTrue("The bottom of the art is on the face, not cut off", (face.height * 9 / 10 until face.height).any { isMarker(face.getPixel(middle, it), red = true) })
    }

    @Test fun wideArtKeepsItsSides() {
        // Far wider than the book's spine, with blue down its left and right sides.
        val wantedWidth = (1600 * spec.depthRatio).toInt()
        val face = drawSpine(art(width = wantedWidth * 3, height = 1600, marker = Color.BLUE, alongTopAndBottom = false))
        val middle = face.height / 2
        assertTrue("The left side of the art is on the face", (0 until face.width / 4).any { isMarker(face.getPixel(it, middle), red = false) })
        assertTrue("The right side of the art is on the face", (face.width * 3 / 4 until face.width).any { isMarker(face.getPixel(it, middle), red = false) })
        // The space above and below repeats the art's edge row, so the face has no gap in it.
        val top = face.getPixel(face.width / 2, 3)
        assertTrue("The band above is filled from the art's top row", Color.green(top) > 100 || isMarker(top, red = false))
    }
}
