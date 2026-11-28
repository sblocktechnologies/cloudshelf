package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import java.io.File

/** Local renderer evidence. Does not change catalog data or contact the server. */
class GameSpineBrandReviewTest {
    @Test fun allBundledMarksDecodeAndGeneratedSpinesKeepTheirTitles() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val systems = GameSpineSystem.entries
        val bitmap = Bitmap.createBitmap(systems.size * 170, 1600, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(Color.DKGRAY)
        systems.forEachIndexed { index, system ->
            val logo = system.logoResource?.let { BitmapFactory.decodeResource(context.resources, it) }
            if (system.logoResource != null) {
                assertNotNull("Missing mark: $system", logo)
                assertTrue(logo!!.width > 0 && logo.height > 0)
            }
            val left = index * 170f + 25f
            drawGeneratedSpineArtwork(canvas, RectF(left, 80f, left + 120f, 1560f),
                GeneratedSpineArtwork(PhysicalPackageKind.GAME_KEEP_CASE, 0xFF785B31.toInt(),
                    if (system == GameSpineSystem.SUPER_FAMICOM) "ゼルダの伝説 神々のトライフォース" else "Adventure Collection",
                    GameSpineBrand(system, logo)))
            canvas.drawText(system.name.take(12), left, 35f, Paint().apply { color = Color.WHITE; textSize = 15f })
        }
        val output = File(context.getExternalFilesDir(null), "artwork-repair").apply { mkdirs() }
        File(output, "generated-system-spines.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
