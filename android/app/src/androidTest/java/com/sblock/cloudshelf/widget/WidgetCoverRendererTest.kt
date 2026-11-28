package com.sblock.cloudshelf.widget

import android.graphics.Bitmap
import android.graphics.Color
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WidgetCoverRendererTest {
    @Test fun titleCardIsMediaSpecificAndNeverTransparent() {
        val first = WidgetCoverRenderer.titleCard("Harry Potter and the Methods of Rationality")
        val second = WidgetCoverRenderer.titleCard("The Lord of the Rings")

        assertEquals(160, first.width)
        assertEquals(220, first.height)
        assertEquals(255, Color.alpha(first.getPixel(0, 0)))
        assertFalse(first.sameAs(second))
    }

    @Test
    fun render_preservesTransparentCanvasAndCreatesTiltedPackage() {
        val source = Bitmap.createBitmap(100, 150, Bitmap.Config.ARGB_8888).apply {
            eraseColor(Color.rgb(214, 52, 64))
        }

        val leftTilt = WidgetCoverRenderer.render(source, 0)
        val rightTilt = WidgetCoverRenderer.render(source, 1)

        assertEquals(WidgetCoverRenderer.WIDTH, leftTilt.width)
        assertEquals(WidgetCoverRenderer.HEIGHT, leftTilt.height)
        assertEquals(0, Color.alpha(leftTilt.getPixel(0, 0)))
        assertTrue(Color.alpha(leftTilt.getPixel(leftTilt.width / 2, leftTilt.height / 2)) > 0)
        assertFalse(leftTilt.sameAs(rightTilt))
    }
}
