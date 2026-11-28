package com.sblock.cloudshelf.feature.comics.reader.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Shader
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** A dark theme keeps photos the right way round: the page's picture areas are found, its text is not. */
@RunWith(AndroidJUnit4::class)
class PictureAreasTest {
    private fun page(withPhoto: Boolean): Bitmap {
        val bitmap = Bitmap.createBitmap(1200, 1700, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(Color.WHITE)
        val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK; textSize = 34f }
        // Lines of text, top to bottom, all the way across.
        for (line in 0 until 40) canvas.drawText("The quick brown fox jumps over the lazy dog, again and again.", 80f, 100f + line * 40f, ink)
        if (withPhoto) {
            val photo = Paint().apply { shader = LinearGradient(300f, 600f, 900f, 1100f, Color.rgb(200, 120, 60), Color.rgb(40, 90, 160), Shader.TileMode.CLAMP) }
            canvas.drawRect(300f, 600f, 900f, 1100f, photo)
        }
        return bitmap
    }

    @Test fun aPageOfTextHasNoPictures() {
        assertEquals(emptyList<android.graphics.RectF>(), pictureAreas(page(withPhoto = false)))
    }

    @Test fun aPhotoIsFoundAndCovered() {
        val areas = pictureAreas(page(withPhoto = true))
        assertEquals("One picture: $areas", 1, areas.size)
        val area = areas.single()
        // The photo spans x 0.25..0.75 and y 0.35..0.65 of the page; the area covers it with a small margin.
        assertTrue("Covers the photo: $area", area.left <= .25f && area.right >= .75f && area.top <= .36f && area.bottom >= .64f)
        assertTrue("Does not take the page: $area", area.width() < .7f && area.height() < .45f)
    }
}
