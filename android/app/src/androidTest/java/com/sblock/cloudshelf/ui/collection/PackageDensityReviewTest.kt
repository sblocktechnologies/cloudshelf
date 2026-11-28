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
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import java.io.File

class PackageDensityReviewTest {
    @get:Rule val compose = createComposeRule()
    private fun capture(name: String) {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val stage = InstrumentationRegistry.getArguments().getString("stage", "candidate")
        val output = File(instrumentation.targetContext.getExternalFilesDir(null), "spine-review/extras-$stage").apply { mkdirs() }
        compose.onRoot().captureToImage().asAndroidBitmap().let { image ->
            File(output, "$name.png").outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
    }

    @Test fun compareTwoExplicitDensitiesWithTheSameRealCatalogArt() {
        val items = SpineVisualReviewTest().fixtures()
        var scale by mutableFloatStateOf(.8f)
        var dark by mutableStateOf(false)
        var library by mutableStateOf("games")
        compose.setContent {
            CloudShelfTheme(darkTheme = dark) {
                CompositionLocalProvider(LocalShelfDpPerMm provides scale) {
                    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
                        Text("Candidate: $scale dp/mm", color = MaterialTheme.colorScheme.onBackground)
                        TestShelf(library, "13 editions", items.filter { it.libraryId == library }, LibraryLayout.SPINES)
                    }
                }
            }
        }
        for (lib in listOf("games", "music")) for (night in listOf(false, true)) for (density in listOf(.8f, 1f)) {
            compose.runOnIdle { scale = density; dark = night; library = lib }
            Thread.sleep(250)
            capture("density-$lib-$density-dark$night")
        }
    }

    @Test fun unsupportedLiveFormatsAndReverseDetailFacesRemainReachable() {
        val source = SpineVisualReviewTest().fixtures().first()
        val formats = listOf(
            source.copy(id = "book", kind = MediaKind.BOOK, title = "A long book title with clear generated identification", artwork = emptyMap(), details = MediaDetails.Book("Author", null)),
            source.copy(id = "movie", kind = MediaKind.MOVIE, title = "Generated movie edition", artwork = emptyMap(), details = MediaDetails.Movie(2026, null)),
            source.copy(id = "unknown", kind = MediaKind.UNKNOWN, title = "未確認のコレクション資料 Collection edition", artwork = emptyMap(), details = MediaDetails.Unknown),
        )
        var item by mutableStateOf(formats.first())
        var yaw by mutableFloatStateOf(0f)
        compose.setContent {
            CloudShelfTheme {
                Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).padding(24.dp)) {
                    Text(item.title, color = MaterialTheme.colorScheme.onBackground)
                    ProjectedPackageArtwork(item, -8f, yaw, Modifier.width(240.dp).height(240.dp / coverRatio(item)))
                }
            }
        }
        for (edition in formats) for (rotation in listOf(0f, 90f, 180f, -90f)) {
            compose.runOnIdle { item = edition; yaw = rotation }
            capture("format-${edition.id}-$rotation")
        }
    }

    @Test fun collapsedAndRevealedContainersHaveTheSameHeightForEveryLiveObject() {
        val items = SpineVisualReviewTest().fixtures()
        var item by mutableStateOf(items.first())
        compose.setContent {
            CloudShelfTheme {
                Row(Modifier.padding(top = 20.dp)) {
                    val h = spineObjectHeight(item, ShelfLayout.referenceHeight)
                    val w = spineObjectWidth(item, 0.dp, h)
                    InteractiveSpineCard(item, false, w, h, {})
                    InteractiveSpineCard(item, true, w, h, {})
                }
            }
        }
        for (edition in items) {
            compose.runOnIdle { item = edition }
            val description = cardDescription(edition)
            val closed = compose.onNodeWithContentDescription("$description, activate to reveal cover").fetchSemanticsNode().boundsInRoot
            val open = compose.onNodeWithContentDescription("$description, cover revealed, ${shelfSelectedActionDescription(edition)}").fetchSemanticsNode().boundsInRoot
            assertEquals(closed.height, open.height, 1f)
            assertEquals(closed.bottom, open.bottom, 1f)
        }
    }
}
