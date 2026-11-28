package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import androidx.test.platform.app.InstrumentationRegistry
import coil.Coil
import com.sblock.cloudshelf.data.api.artworkRequest
import coil.request.SuccessResult
import kotlinx.coroutines.runBlocking
import com.sblock.cloudshelf.ui.detail.ProjectedPackageArtwork
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.junit.Rule
import org.junit.Test
import java.io.File

/** Review-only local inputs. Must run on an explicitly selected emulator, never a phone. */
class OriginalArtworkReviewTest {
    @get:Rule val compose = createComposeRule()
    private val inst = InstrumentationRegistry.getInstrumentation()

    @Test fun fourCoverComparisons() {
        val stage = InstrumentationRegistry.getArguments().getString("stage", "existing")!!
        require(stage in setOf("existing", "proposed", "existing-repeat", "proposed-repeat"))
        val sourceStage = stage.removeSuffix("-repeat")
        val root = File(inst.targetContext.getExternalFilesDir(null), "artwork-originals")
        val output = File(root, stage).apply { mkdirs() }
        val ids = linkedMapOf(
            "3564854d07b01ab672a977f7" to "emerald",
            "bdd94f5a29cb1befad737fe3" to "moonlit",
            "4f6cf68940097269f33d560b" to "reframed",
            "e0d7a20cd9cdd9a73abbeadb" to "ffvi",
        )
        val fixtures = SpineVisualReviewTest().fixtures()
        val items = ids.map { (id, slug) ->
            val file = File(root, "input/$sourceStage/$slug.${if (sourceStage == "existing") "jpg" else "png"}")
            // A review capture, not a regression test: it runs only where the review art was copied in.
            org.junit.Assume.assumeTrue("Missing local review art: $file", file.isFile && file.length() > 0)
            fixtures.first { it.id == id }.copy(artwork = mapOf("cover" to listOf(file.toURI().toString())))
        }
        // Fail on decode errors, and warm the exact renderer keys before timed captures.
        // This is local input validation, not a replacement renderer.
        runBlocking {
            for (item in items) for (dimension in listOf(768, 1024)) {
                val url = item.artwork.getValue("cover").single()
                val result = Coil.imageLoader(inst.targetContext).execute(artworkRequest(inst.targetContext, url, dimension))
                check(result is SuccessResult) { "Local cover decode failed: $url ($result)" }
            }
        }
        var selected by mutableStateOf(items.first())
        compose.setContent {
            CloudShelfTheme(darkTheme = true) {
                Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).padding(24.dp)) {
                    Text("${ids.getValue(selected.id).uppercase()} | $sourceStage", color = MaterialTheme.colorScheme.onBackground)
                    Spacer(Modifier.height(24.dp))
                    Row(Modifier.height(180.dp), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                        val h = spineObjectHeight(selected, 180.dp)
                        InteractiveSpineCard(selected, false, spineObjectWidth(selected, 25.dp, h), h, {})
                        InteractiveSpineCard(selected, true, spineObjectWidth(selected, 25.dp, h), h, {})
                    }
                    ProjectedPackageArtwork(selected, -8f, 24f, Modifier.width(340.dp).height(340.dp))
                    Text(selected.title, color = MaterialTheme.colorScheme.onBackground)
                }
            }
        }
        for (item in items) {
            compose.runOnIdle { selected = item }
            compose.waitForIdle()
            // Allow the local cover-material sample to complete after recomposition.
            Thread.sleep(1200)
            compose.waitForIdle()
            File(output, "${ids.getValue(item.id)}.png").outputStream().use {
                compose.onRoot().captureToImage().asAndroidBitmap().compress(Bitmap.CompressFormat.PNG, 100, it)
            }
        }
    }
}
