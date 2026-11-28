package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.core.model.Library
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.detail.DetailAction
import com.sblock.cloudshelf.ui.detail.MediaDetailLayout
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import java.io.File

/**
 * Review captures of the screens the tap rule and the case shapes touch, taken from the real
 * screen. Run with `-e screensReview true -e screensLabel narrow` (or wide, after `wm size`).
 * Captures only; nothing here is an approved golden.
 */
class ShelfScreensReviewTest {
    @get:Rule val compose = createComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val args = InstrumentationRegistry.getArguments()

    private fun capture(name: String) {
        compose.waitForIdle()
        Thread.sleep(400)
        val label = args.getString("screensLabel", "narrow")
        val output = File(instrumentation.targetContext.getExternalFilesDir(null), "screens-review/$label").apply { mkdirs() }
        val shot = instrumentation.uiAutomation.takeScreenshot() ?: return
        File(output, "$name.png").outputStream().use { shot.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    @Test fun shelvesAndDetails() {
        assumeTrue(args.getString("screensReview") == "true")
        instrumentation.targetContext.getSharedPreferences(IMMERSIVE_SHELF_PREFERENCES, 0).edit().clear().commit()
        val items = SpineVisualReviewTest().fixtures()
        val libraries = items.map { it.libraryId }.distinct().map { id ->
            Library(id, id.replaceFirstChar { it.uppercase() }, items.first { it.libraryId == id }.kind)
        }
        var scene by mutableStateOf("shelf")
        var detail by mutableStateOf(items.first())
        compose.setContent {
            CloudShelfTheme {
                CompositionLocalProvider(LocalShelfItemActions provides ShelfItemActions()) {
                    // The app's screens sit on a surface that gives them the theme's text colour.
                    androidx.compose.material3.Surface(Modifier.fillMaxSize(), color = androidx.compose.material3.MaterialTheme.colorScheme.background) {
                        when (scene) {
                            "shelf" -> ImmersiveShelfScreen(libraries, items, false, onOpen = {}, onDetails = {})
                            "collections" -> CollectionsScreen(libraries, items, emptyList(), false, null, {}, {}, {})
                            "music" -> com.sblock.cloudshelf.feature.music.MusicHomeScreen(
                                "Music", items.filter { it.kind == MediaKind.MUSIC }, com.sblock.cloudshelf.data.MusicState(),
                                {}, {}, {}, {}, {}, { _, _ -> },
                            )
                            "library" -> LibraryScreen(libraries.first { it.id == "comics" }, items.filter { it.libraryId == "comics" }, {}, {})
                            "detail" -> MediaDetailLayout(
                                item = detail, onBack = {}, byline = subtitle(detail),
                                primary = DetailAction(openVerb(detail.kind), Icons.Outlined.PlayArrow) {},
                                facts = listOf("Kind" to kindLabel(detail)),
                                related = items.filter { it.libraryId == detail.libraryId && it.id != detail.id }.take(8),
                            )
                        }
                    }
                }
            }
        }
        capture("shelf")
        val firstGame = items.first { it.kind == MediaKind.GAME }
        compose.onNodeWithContentDescription(cardDescription(items[2]) + ", activate to reveal cover").performClick()
        capture("shelf-selected")

        compose.runOnIdle { scene = "collections" }
        compose.onNodeWithContentDescription(cardDescription(firstGame) + ", activate to reveal cover").performClick()
        capture("collections-spines-selected")
        compose.runOnIdle { scene = "music" }
        compose.onNodeWithTag("music-home").performScrollToNode(androidx.compose.ui.test.hasText("Albums"))
        compose.onAllNodes(androidx.compose.ui.test.hasContentDescription(", Album", substring = true))[0].performClick()
        capture("music-covers-selected")

        compose.runOnIdle { scene = "library" }
        val comic = items.first { it.kind == MediaKind.COMIC }
        compose.onNodeWithContentDescription(cardDescription(comic)).performClick()
        capture("library-covers-selected")

        compose.runOnIdle { scene = "detail" }
        val cases = listOf("9d353dc41f53345ef96293b7", "b65c84f68ad084e081b6e10c", "50b94948ba7e84f7211317dc", "525e5a1bfc345e32054db270", "d7bbe0128b87c66eb36460b5")
        for (id in cases) {
            compose.runOnIdle { detail = items.first { it.id == id } }
            capture("detail-${physicalPackageSpec(detail).kind.name.lowercase()}")
        }
        // A related item on a details page: selected, with the row at the foot.
        compose.runOnIdle { detail = items.first { it.id == cases.first() } }
        compose.onNodeWithTag("related-shelf").performScrollTo()
        val related = items.first { it.libraryId == detail.libraryId && it.id != detail.id }
        compose.onNodeWithContentDescription(cardDescription(related)).performClick()
        capture("detail-related-selected")
    }
}
