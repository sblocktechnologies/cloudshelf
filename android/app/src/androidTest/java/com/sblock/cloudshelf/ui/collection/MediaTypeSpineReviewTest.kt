package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.RectF
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.core.model.MediaKind
import org.junit.Assert.assertArrayEquals
import org.junit.Test
import java.io.File

class MediaTypeSpineReviewTest {
    private data class Entry(val title: String, val secondary: String?, val kind: MediaKind,
        val packageKind: PhysicalPackageKind, val color: Int, val width: Float)

    @Test fun generatedMediaSpinesUseFormatMetadataWithoutCoverPixels() {
        val entries = listOf(
            Entry("The Marshall Mathers LP", "Eminem", MediaKind.MUSIC, PhysicalPackageKind.CD_JEWEL_CASE, 0xFFB7B3A6.toInt(), 92f),
            Entry("Heard It in a Past Life", "Maggie Rogers", MediaKind.MUSIC, PhysicalPackageKind.CD_JEWEL_CASE, 0xFF176A83.toInt(), 92f),
            Entry("Neon Genesis Evangelion", "1995 · Season 1", MediaKind.ANIME, PhysicalPackageKind.MOVIE_KEEP_CASE, 0xFF4A1830.toInt(), 112f),
            Entry("If Anyone Builds It, Everyone Dies", "Eliezer Yudkowsky", MediaKind.BOOK, PhysicalPackageKind.BOUND_BOOK, 0xFF832425.toInt(), 128f),
            Entry("Harry Potter and the Methods of Rationality", "Eliezer Yudkowsky", MediaKind.BOOK, PhysicalPackageKind.BOUND_BOOK, 0xFF25496B.toInt(), 118f),
            Entry("My Notebook", null, MediaKind.NOTEBOOK, PhysicalPackageKind.NOTEBOOK_BOUND, 0xFF202021.toInt(), 95f),
        )
        val bitmap = Bitmap.createBitmap(900, 1500, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap); canvas.drawColor(0xFF071525.toInt())
        var left = 50f
        entries.forEach { entry ->
            drawGeneratedSpineArtwork(canvas, RectF(left, 65f, left + entry.width, 1430f),
                GeneratedSpineArtwork(entry.packageKind, entry.color, entry.title,
                    secondaryText = entry.secondary, mediaKind = entry.kind))
            left += entry.width + 30f
        }
        val output = File(InstrumentationRegistry.getInstrumentation().targetContext.getExternalFilesDir(null), "artwork-repair").apply { mkdirs() }
        File(output, "media-type-spines.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }

        val red = Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.RED) }
        val blue = Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLUE) }
        fun render(cover: Bitmap): IntArray {
            val target = Bitmap.createBitmap(120, 900, Bitmap.Config.ARGB_8888)
            drawGeneratedSpineArtwork(Canvas(target), RectF(0f, 0f, 120f, 900f),
                GeneratedSpineArtwork(PhysicalPackageKind.GBA_CARTON, 0xFF315C50.toInt(), "Game title",
                    GameSpineBrand(GameSpineSystem.GAME_BOY_ADVANCE, null), cover, mediaKind = MediaKind.GAME))
            return IntArray(target.width * target.height).also { target.getPixels(it, 0, target.width, 0, 0, target.width, target.height) }
        }
        assertArrayEquals("Generated spine changed with cover pixels", render(red), render(blue))
    }
}
