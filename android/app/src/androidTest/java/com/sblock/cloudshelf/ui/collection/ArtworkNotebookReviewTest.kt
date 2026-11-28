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
import com.sblock.cloudshelf.core.model.*
import com.sblock.cloudshelf.ui.detail.ProjectedPackageArtwork
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.junit.Rule
import org.junit.Test
import java.io.File

/** Local assets only. Run on an explicitly selected emulator, never a phone. */
class ArtworkNotebookReviewTest {
    @get:Rule val compose = createComposeRule()
    private val inst = InstrumentationRegistry.getInstrumentation()
    private val stage = InstrumentationRegistry.getArguments().getString("stage", "before")!!
    private val output get() = File(inst.targetContext.getExternalFilesDir(null), "artwork-notebook/$stage").apply { mkdirs() }

    private fun capture(name: String) {
        compose.waitForIdle()
        File(output, "$name.png").outputStream().use {
            compose.onRoot().captureToImage().asAndroidBitmap().compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }

    @Test fun notebookFacesAndReveal() {
        val original = SpineVisualReviewTest().fixtures().first { it.kind == MediaKind.NOTEBOOK }
        val item = if (stage.startsWith("before")) original else original.copy(
            details = (original.details as MediaDetails.Notebook).copy(coverColor = "#202021", coverStyle = "plain"))
        var yaw by mutableStateOf(32f)
        var pitch by mutableStateOf(-12f)
        var dark by mutableStateOf(false)
        compose.setContent {
            CloudShelfTheme(darkTheme = dark) {
                Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).padding(24.dp)) {
                    Text("My Notebook | spiral construction", color = MaterialTheme.colorScheme.onBackground)
                    Row(Modifier.height(240.dp), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                        val h = spineObjectHeight(item, 180.dp)
                        InteractiveSpineCard(item, false, spineObjectWidth(item, 25.dp, h), h, {})
                        InteractiveSpineCard(item, true, spineObjectWidth(item, 25.dp, h), h, {})
                    }
                    ProjectedPackageArtwork(item, pitch, yaw, Modifier.width(310.dp).height(440.dp))
                }
            }
        }
        for (night in listOf(false, true)) for ((name, angle) in listOf("front" to 0f, "spine" to 55f, "edge" to -55f, "back" to 150f)) {
            compose.runOnIdle { dark = night; yaw = angle; pitch = -12f }
            capture("notebook-$name-dark$night")
        }
    }

    @Test fun missingGameFronts() {
        val ids = linkedMapOf("f6bb11264785df25d78a2882" to "ffv.jpg", "3564854d07b01ab672a977f7" to "emerald.jpg",
            "bdd94f5a29cb1befad737fe3" to "moonlit.jpg", "4f6cf68940097269f33d560b" to "reframed.jpg")
        val items = SpineVisualReviewTest().fixtures().filter { it.id in ids }.map { item ->
            if (stage.startsWith("before")) item else {
                val file = File(inst.targetContext.cacheDir, "review-${ids.getValue(item.id)}")
                inst.context.assets.open("artwork-notebook/${ids.getValue(item.id)}").use { input -> file.outputStream().use { input.copyTo(it) } }
                item.copy(artwork = mapOf("cover" to listOf(file.toURI().toString())))
            }
        }
        var selected by mutableStateOf(items.first())
        compose.setContent {
            CloudShelfTheme(darkTheme = true) {
                Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).padding(24.dp)) {
                    Text(selected.title, color = MaterialTheme.colorScheme.onBackground)
                    Row(Modifier.height(180.dp), horizontalArrangement = Arrangement.spacedBy(28.dp)) {
                        val h = spineObjectHeight(selected, 180.dp)
                        InteractiveSpineCard(selected, false, spineObjectWidth(selected, 25.dp, h), h, {})
                        InteractiveSpineCard(selected, true, spineObjectWidth(selected, 25.dp, h), h, {})
                    }
                    ProjectedPackageArtwork(selected, -8f, 24f, Modifier.width(340.dp).height(340.dp))
                }
            }
        }
        for (item in items) {
            compose.runOnIdle { selected = item }
            Thread.sleep(600)
            capture("game-${item.id}")
        }
    }
}
