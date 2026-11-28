package com.sblock.cloudshelf.ui.detail

import android.graphics.Bitmap
import android.graphics.Picture
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.dp
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.collection.PhysicalPackageKind
import com.sblock.cloudshelf.ui.collection.SpineVisualReviewTest
import com.sblock.cloudshelf.ui.collection.isJewelCase
import com.sblock.cloudshelf.ui.collection.isKeepCase
import com.sblock.cloudshelf.ui.collection.physicalPackageSpec
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.File

/**
 * Keep cases and jewel cases drawn as solids: every platform and kind in the review fixture that
 * uses them, at the turns a person sees most. Captures are for review, never approved goldens;
 * the assertions only check that each object is drawn, stays inside its stage and is cheap to draw.
 */
class PackageCaseReviewTest {
    @get:Rule val compose = createComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val output get() = File(instrumentation.targetContext.getExternalFilesDir(null), "case-review").apply { mkdirs() }

    /** Every fixture item that is a keep case or a jewel case, plus the kinds the fixture lacks. */
    private fun cases(): List<MediaItem> {
        val fixtures = SpineVisualReviewTest().fixtures()
        val template = fixtures.first { it.kind == MediaKind.GAME }
        val extra = listOf(
            template.copy(id = "gamecube", title = "Generated GameCube case", artwork = emptyMap(), files = emptyList(),
                details = MediaDetails.Game("gc", "GameCube", "dolphin", "file", null)),
            template.copy(id = "ps2-generated", title = "Generated PlayStation 2 case", artwork = emptyMap(), files = emptyList(),
                details = MediaDetails.Game("ps2", "PlayStation 2", "play", "file", null)),
            template.copy(id = "psx-generated", title = "Generated PlayStation case", artwork = emptyMap(), files = emptyList(),
                details = MediaDetails.Game("psx", "PlayStation", "retroarch", "file", null)),
            template.copy(id = "nds-generated", title = "Generated DS case", artwork = emptyMap(), files = emptyList(),
                details = MediaDetails.Game("nds", "Nintendo DS", "retroarch", "file", null)),
            template.copy(id = "movie", kind = MediaKind.MOVIE, title = "Generated movie case", artwork = emptyMap(), files = emptyList(),
                details = MediaDetails.Movie(2026, null)),
        )
        return (fixtures + extra).filter { val kind = physicalPackageSpec(it).kind; kind.isKeepCase() || kind.isJewelCase() }
    }

    @Test fun everyCaseIsDrawnInsideItsStageAtEveryTurn() {
        val items = cases()
        val kinds = items.map { physicalPackageSpec(it).kind }.toSet()
        // The fixture holds all four shapes: DS and PS2 keep cases, a PlayStation jewel case and CDs.
        assertTrue(kinds.containsAll(setOf(
            PhysicalPackageKind.NDS_KEEP_CASE, PhysicalPackageKind.PS2_KEEP_CASE, PhysicalPackageKind.PS1_JEWEL_CASE,
            PhysicalPackageKind.CD_JEWEL_CASE, PhysicalPackageKind.MOVIE_KEEP_CASE, PhysicalPackageKind.GAME_KEEP_CASE,
        )))
        var item by mutableStateOf(items.first())
        var yaw by mutableStateOf(PackageRestYaw)
        var pitch by mutableStateOf(PackageRestPitch)
        var dark by mutableStateOf(false)
        compose.setContent {
            CloudShelfTheme(darkTheme = dark) {
                Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).padding(12.dp)) {
                    Text("${item.title} · yaw $yaw · pitch $pitch", color = MaterialTheme.colorScheme.onBackground, style = MaterialTheme.typography.labelSmall)
                    Box(Modifier.size(320.dp).testTag("stage")) {
                        ProjectedPackageArtwork(
                            item, { pitch }, { yaw }, Modifier.fillMaxSize(),
                            floorColor = MaterialTheme.colorScheme.onSurface.copy(alpha = .11f),
                        )
                    }
                }
            }
        }
        val turns = listOf(PackageRestYaw to PackageRestPitch, 0f to 0f, 62f to -10f, 100f to -6f, 180f to -4f, -58f to -12f, 30f to 16f)
        for (edition in items) {
            compose.runOnIdle { item = edition }
            Thread.sleep(220) // Local artwork decode only.
            for ((turn, tilt) in turns) {
                compose.runOnIdle { yaw = turn; pitch = tilt }
                compose.waitForIdle()
                val stage = compose.onNodeWithTag("stage").captureToImage().asAndroidBitmap()
                save(stage, "case-${edition.id}-${turn.toInt()}-${tilt.toInt()}")
                assertDrawnInside(stage, "${edition.id} at $turn/$tilt")
            }
        }
        compose.runOnIdle { dark = true; item = items.first { physicalPackageSpec(it).kind == PhysicalPackageKind.CD_JEWEL_CASE } }
        Thread.sleep(220)
        compose.runOnIdle { yaw = PackageRestYaw; pitch = PackageRestPitch }
        save(compose.onRoot().captureToImage().asAndroidBitmap(), "case-dark-cd")
    }

    /**
     * A frame's own work, measured as the time to record one frame of each case. At 120 Hz a
     * frame has 8.3 ms for everything; the solid must take a small part of it, even here.
     */
    @Test fun aCaseFrameRecordsQuickly() {
        val items = cases()
        val renderer = PackageSolidRenderer()
        val report = StringBuilder()
        for (item in items.distinctBy { physicalPackageSpec(it).kind }) {
            val content = PackageFaceContent(physicalPackageSpec(item), null, null, null, null, item.title, null, null, item.kind)
            val picture = Picture()
            fun frame(yaw: Float) {
                val canvas = picture.beginRecording(1000, 1000)
                renderer.draw(canvas, 1000f, 1000f, content, -6f, yaw, MaterialTheme0)
                picture.endRecording()
            }
            repeat(30) { frame(it * 7f) } // Warm up and record the faces once.
            val start = System.nanoTime()
            val frames = 240
            repeat(frames) { frame(PackageRestYaw + it * 1.5f) }
            val micros = (System.nanoTime() - start) / 1000 / frames
            report.append("${physicalPackageSpec(item).kind}: $micros us/frame\n")
            assertTrue("${physicalPackageSpec(item).kind} takes $micros us a frame", micros < 4_000)
        }
        File(output, "frame-times.txt").writeText(report.toString())
    }

    private fun save(bitmap: Bitmap, name: String) {
        File(output, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    /** Something other than the background is drawn, and nothing touches the stage's edges. */
    private fun assertDrawnInside(bitmap: Bitmap, label: String) {
        val background = bitmap.getPixel(2, 2)
        var drawn = 0
        val step = 4
        for (y in 0 until bitmap.height step step) for (x in 0 until bitmap.width step step) {
            if (!near(bitmap.getPixel(x, y), background)) drawn++
        }
        assertTrue("$label drew nothing", drawn > 200)
        for (x in 0 until bitmap.width step 2) {
            assertTrue("$label touches the top", near(bitmap.getPixel(x, 0), background))
        }
        for (y in 0 until bitmap.height step 2) {
            assertTrue("$label touches the left", near(bitmap.getPixel(0, y), background))
            assertTrue("$label touches the right", near(bitmap.getPixel(bitmap.width - 1, y), background))
        }
    }

    /** The floor's glow fades out to nothing, so allow it a few levels at the edge. */
    private fun near(a: Int, b: Int): Boolean =
        kotlin.math.abs(android.graphics.Color.red(a) - android.graphics.Color.red(b)) <= 8 &&
            kotlin.math.abs(android.graphics.Color.green(a) - android.graphics.Color.green(b)) <= 8 &&
            kotlin.math.abs(android.graphics.Color.blue(a) - android.graphics.Color.blue(b)) <= 8

    private companion object {
        val MaterialTheme0 = androidx.compose.ui.graphics.Color(0x1C000000).toArgb()
    }
}
