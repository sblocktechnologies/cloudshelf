package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.dp
import androidx.test.platform.app.InstrumentationRegistry
import coil.Coil
import coil.request.SuccessResult
import com.sblock.cloudshelf.core.model.*
import com.sblock.cloudshelf.data.api.artworkRequest
import com.sblock.cloudshelf.ui.detail.ProjectedPackageArtwork
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import java.io.File

class ZeldaPackageReviewTest {
    @get:Rule val compose = createComposeRule()

    @Test fun portraitFrontAndBrandedSpineUseTheSamePackage() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val root = File(context.getExternalFilesDir(null), "artwork-repair")
        val cover = File(root, "zelda.png")
        assumeTrue("Supply the reviewed Japanese cover on the test emulator", cover.isFile)
        val item = MediaItem("dac7afc5904243aedd43c03c", "games", MediaKind.GAME,
            "ゼルダの伝説 神々のトライフォース", "Zelda", null, null,
            mapOf("cover" to listOf(cover.toURI().toString())),
            listOf(MediaFile("rom", "primary", 0, "", "", "", 1,
                "794e040b02c7591b59ad8843b51e7c619b88f87cddc6083a8e7a4027b96a2271", "")),
            MediaDetails.Game("sfc", "Super Famicom", "retroarch", "file", null, "ja"))
        runBlocking {
            assertTrue(Coil.imageLoader(context).execute(artworkRequest(context, requireNotNull(item.coverUrl), 1024)) is SuccessResult)
        }
        compose.setContent {
            CloudShelfTheme(darkTheme = true) {
                Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).padding(20.dp)) {
                    Text(item.title, color = MaterialTheme.colorScheme.onBackground)
                    Row(Modifier.height(235.dp), horizontalArrangement = Arrangement.spacedBy(25.dp)) {
                        val h = spineObjectHeight(item, 190.dp)
                        InteractiveSpineCard(item, false, spineObjectWidth(item, 0.dp, h), h, {})
                        InteractiveSpineCard(item, true, spineObjectWidth(item, 0.dp, h), h, {})
                    }
                    ProjectedPackageArtwork(item, -8f, 30f, Modifier.width(270.dp).height(290.dp))
                }
            }
        }
        compose.waitForIdle()
        Thread.sleep(1200)
        compose.waitForIdle()
        File(root, "zelda-package.png").outputStream().use {
            compose.onRoot().captureToImage().asAndroidBitmap().compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }
}
