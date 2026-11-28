package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import androidx.compose.ui.graphics.toArgb
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertNotNull
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File

/** Review evidence for the current retail inventory. Exact scans remain exact pixels. */
class RealGameSpineReviewTest {
    private data class Entry(
        val id: String, val title: String, val kind: PhysicalPackageKind,
        val system: GameSpineSystem?, val region: String?, val exact: String? = null,
    )

    @Test fun currentMissingSpinesUseEditionArtAndPhysicalSystemConventions() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val input = File(context.getExternalFilesDir(null), "real-spine-input")
        val output = File(context.getExternalFilesDir(null), "artwork-repair").apply { mkdirs() }
        val entries = listOf(
            Entry("f6bb11264785df25d78a2882", "Final Fantasy V Advance", PhysicalPackageKind.GBA_CARTON, GameSpineSystem.GAME_BOY_ADVANCE, "JP"),
            Entry("bdd94f5a29cb1befad737fe3", "Pokémon Crystal: Moonlit Ring Bay", PhysicalPackageKind.GBC_CARTON, GameSpineSystem.GAME_BOY_COLOR, null),
            Entry("4f6cf68940097269f33d560b", "Pokémon Crystal: Moonlit Ring Bay Reframed", PhysicalPackageKind.GBC_CARTON, GameSpineSystem.GAME_BOY_COLOR, null),
            Entry("c4c8c8cce16c63dc05aa8cda", "Pokémon SoulGold · Fan project", PhysicalPackageKind.GBA_CARTON, GameSpineSystem.GAME_BOY_ADVANCE, "US"),
            Entry("9d353dc41f53345ef96293b7", "かまいたちの夜2 監獄島のわらべ唄", PhysicalPackageKind.PS2_KEEP_CASE, GameSpineSystem.PLAYSTATION_2, "JP"),
            Entry("dac7afc5904243aedd43c03c", "ゼルダの伝説 神々のトライフォース", PhysicalPackageKind.SFC_CARTON, GameSpineSystem.SUPER_FAMICOM, "JP", "zelda-spine.jpg"),
            Entry("3ff3c8d80eece72baf02b117", "テトリス武闘外伝", PhysicalPackageKind.SFC_CARTON, GameSpineSystem.SUPER_FAMICOM, "JP"),
            Entry("e0d7a20cd9cdd9a73abbeadb", "ファイナルファンタジーVI", PhysicalPackageKind.SFC_CARTON, GameSpineSystem.SUPER_FAMICOM, "JP"),
            Entry("afe1e242005159d133f91204", "ポケットモンスター エメラルド", PhysicalPackageKind.GBA_CARTON, GameSpineSystem.GAME_BOY_ADVANCE, "JP"),
            Entry("3564854d07b01ab672a977f7", "ポケットモンスター エメラルド", PhysicalPackageKind.GBA_CARTON, GameSpineSystem.GAME_BOY_ADVANCE, "JP"),
            Entry("4159a514924a87fb1e1a868c", "ポケットモンスター ブラック2", PhysicalPackageKind.NDS_KEEP_CASE, GameSpineSystem.NINTENDO_DS, "JP", "black2-spine.jpg"),
            Entry("02d73f99fcf4647dc26219ba", "真・女神転生 デビルチルドレン 赤の書", PhysicalPackageKind.GBC_CARTON, GameSpineSystem.GAME_BOY_COLOR, "JP"),
        )
        assumeTrue(input.isDirectory)
        val bitmap = Bitmap.createBitmap(1800, 1500, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap); canvas.drawColor(0xFF071525.toInt())
        val label = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; textSize = 22f }
        entries.forEachIndexed { index, entry ->
            val left = 35f + index * 145f
            val bounds = RectF(left, 90f, left + 105f, 1400f)
            val exact = entry.exact?.let { BitmapFactory.decodeFile(File(input, it).path) }
            if (exact != null) {
                canvas.drawBitmap(exact, null, bounds, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
            } else {
                val coverFile = input.listFiles()!!.firstOrNull { it.name.startsWith(entry.id + "-cover.") }
                val cover = coverFile?.let { BitmapFactory.decodeFile(it.path) }
                assertNotNull("Missing cover for ${entry.id}", cover)
                val systemLogo = entry.system?.logoResource?.let { BitmapFactory.decodeResource(context.resources, it) }
                val material = representativeArtworkColor(cover!!)?.toArgb() ?: 0xFF38434A.toInt()
                drawGeneratedSpineArtwork(canvas, bounds, GeneratedSpineArtwork(entry.kind, material, entry.title,
                    entry.system?.let { GameSpineBrand(it, systemLogo, entry.region) }, cover))
            }
            canvas.save(); canvas.rotate(90f, left + 52f, 35f); canvas.drawText(if (entry.exact != null) "EXACT SCAN" else entry.kind.name, left, 35f, label); canvas.restore()
        }
        File(output, "real-game-spines.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
