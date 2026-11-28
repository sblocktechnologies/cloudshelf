package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.core.model.*
import com.sblock.cloudshelf.ui.detail.ProjectedPackageArtwork
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import java.io.File

/** Emulator-only capture harness. Captures are candidates, never automatically approved goldens. */
class SpineVisualReviewTest {
    @get:Rule val compose = createComposeRule()
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val args = InstrumentationRegistry.getArguments()
    private val context = instrumentation.context
    private val output get() = File(instrumentation.targetContext.getExternalFilesDir(null), "spine-review/${args.getString("stage", "candidate")}").apply { mkdirs() }

    /** Skips the calling test when the review catalog is absent: the public export strips it with the private artwork. */
    internal fun fixtures(): List<MediaItem> {
        assumeTrue("spine-review/catalog.json is not in this checkout", "catalog.json" in context.assets.list("spine-review").orEmpty())
        val root = JSONObject(context.assets.open("spine-review/catalog.json").bufferedReader().readText())
        assertEquals(114, root.getInt("sourceCount"))
        val items = root.getJSONArray("items")
        assertEquals(33, items.length())
        return (0 until items.length()).map { index ->
            val x = items.getJSONObject(index)
            val type = x.getString("type")
            val m = x.getJSONObject("media").getJSONObject(type)
            val details = when (type) {
                "game" -> MediaDetails.Game(m.getString("platformId"), m.getString("platformName"), "retroarch", "file", null, m.optString("language"))
                "comic" -> MediaDetails.Comic(m.optString("series"), null, pageCount = m.optInt("pageCount"))
                "music" -> MediaDetails.Music(m.getString("artist"), null, m.getString("artistId"), m.getString("album"), null, m.getString("albumId"), m.optString("albumArtist"), null, null, null, null, null, null, emptyList(), null, null)
                "anime" -> MediaDetails.Anime("series", m.getString("series"), m.getString("seriesId"), 1, "season", 1, null, null, null, null, null, null, emptyList(), emptyList())
                "notebook" -> MediaDetails.Notebook(null, m.getString("coverColor"), m.getString("coverStyle"), m.getString("bindingStyle"), m.getDouble("pageWidthMm").toFloat(), m.getDouble("pageHeightMm").toFloat(), m.getString("paperStyle"), 7f, m.getInt("pageCount"), 1, "")
                else -> MediaDetails.Unknown
            }
            val panels = x.getJSONObject("panels")
            val art = panels.keys().asSequence().mapNotNull { role ->
                val file = panels.getJSONObject(role).optString("fixture")
                if (file.isBlank()) null else {
                    val local = File(instrumentation.targetContext.cacheDir, file)
                    context.assets.open("spine-review/$file").use { input -> local.outputStream().use { input.copyTo(it) } }
                    role to listOf(local.toURI().toString())
                }
            }.toMap()
            val files = x.getJSONArray("files")
            MediaItem(x.getString("id"), x.getString("libraryId"), MediaKind.from(type), x.getString("title"), x.getString("title"), null, null, art,
                (0 until files.length()).map { MediaFile("file-$it", "primary", it, "", "", "", 1, files.getJSONObject(it).getString("sha256"), "") }, details)
        }
    }

    private fun capture(name: String) {
        compose.waitForIdle()
        val bitmap = compose.onRoot().captureToImage().asAndroidBitmap()
        File(output, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    @Test fun inventoryAndShelfMatrix() {
        val items = fixtures()
        var selected by mutableStateOf(items.first())
        var group by mutableStateOf<List<MediaItem>?>(null)
        var dark by mutableStateOf(false)
        var large by mutableStateOf(false)
        var libraryView by mutableStateOf(false)
        compose.setContent {
            CloudShelfTheme(darkTheme = dark) {
                val density = LocalDensity.current
                CompositionLocalProvider(LocalDensity provides Density(density.density, if (large) 1.5f else 1f)) {
                    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
                        Text("Review | ${selected.id}", color = MaterialTheme.colorScheme.onBackground)
                        if (group != null && libraryView) LibraryScreen(Library(group!!.first().libraryId, "Review", group!!.first().kind), group!!, {}, {})
                        else if (group != null) TestShelf("Review", "${group!!.size} objects", group!!, LibraryLayout.SPINES)
                        else {
                            Text(selected.title, color = MaterialTheme.colorScheme.onBackground)
                            Row(Modifier.height(230.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                                val h = spineObjectHeight(selected, 180.dp)
                                InteractiveSpineCard(selected, false, spineObjectWidth(selected, 25.dp, h), h, {})
                                InteractiveSpineCard(selected, true, spineObjectWidth(selected, 25.dp, h), h, {})
                            }
                            ProjectedPackageArtwork(selected, -8f, 32f, Modifier.width(240.dp).height(240.dp / coverRatio(selected)))
                        }
                    }
                }
            }
        }
        for (item in items) {
            compose.runOnIdle { selected = item }
            Thread.sleep(180) // Local Coil decode only. No network-dependent capture.
            capture("object-${item.id}")
        }
        for (night in listOf(false, true)) for (font in listOf(false, true)) {
            for ((library, entries) in items.groupBy { it.libraryId }) {
                compose.runOnIdle { group = entries; dark = night; large = font }
                Thread.sleep(180)
                capture("shelf-$library-dark$night-large$font")
                compose.runOnIdle { libraryView = true }
                // Activate semantics directly. Touch ripples use a separate platform clock.
                // Gesture behavior is covered by InteractiveSpineShelfTest, not masked in pixels.
                compose.onNodeWithText("Spines").performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.OnClick) { it() }
                compose.mainClock.advanceTimeBy(400)
                Thread.sleep(180)
                capture("library-$library-dark$night-large$font")
                compose.runOnIdle { libraryView = false }
            }
        }
        for (state in listOf("missing", "error", "offline", "queued", "downloading")) {
            compose.runOnIdle {
                group = items.filter { it.kind == MediaKind.GAME }.map { item -> when (state) {
                    "missing" -> item.copy(artwork = emptyMap())
                    "error" -> item.copy(artwork = mapOf("cover" to listOf("file:///not-found"), "spine" to listOf("file:///not-found")), downloadState = DownloadState.ERROR)
                    "queued" -> item.copy(artwork = emptyMap(), downloadState = DownloadState.QUEUED)
                    "downloading" -> item.copy(downloadState = DownloadState.DOWNLOADING, downloadProgress = .42f)
                    else -> item.copy(files = item.files.map { it.copy(localUri = "file:///cached") }, downloadState = DownloadState.CACHED)
                } }
            }
            capture("state-$state")
        }
        for (count in listOf(64, 256)) {
            val fixture = (0 until count).map { items.first().copy(id = "fixture-$it", title = "Edition $it", artwork = emptyMap()) }
            compose.runOnIdle { group = fixture }
            compose.onNodeWithTag("spine-shelf").performScrollToIndex(count - 1)
            capture("fixture-$count-last")
            compose.onNodeWithTag("spine-shelf").performScrollToIndex(0)
            capture("fixture-$count-first")
        }
    }

    @Test fun delayedArtworkKeepsTheSameGeometry() {
        val server = okhttp3.mockwebserver.MockWebServer()
        val release = java.util.concurrent.CountDownLatch(1)
        val item = fixtures().first { it.spineUrl != null }
        val bytes = File(java.net.URI(item.spineUrl!!)).readBytes()
        server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
            override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): okhttp3.mockwebserver.MockResponse {
                release.await(10, java.util.concurrent.TimeUnit.SECONDS)
                return okhttp3.mockwebserver.MockResponse().setHeader("Content-Type", "image/png").setBody(okio.Buffer().write(bytes))
            }
        }
        server.start()
        try {
            val delayed = item.copy(artwork = mapOf("spine" to listOf(server.url("/spine").toString())))
            compose.setContent {
                CloudShelfTheme {
                    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).padding(30.dp)) {
                        val h = spineObjectHeight(delayed, 180.dp)
                        InteractiveSpineCard(delayed, false, spineObjectWidth(delayed, 0.dp, h), h, {})
                    }
                }
            }
            compose.waitUntil(5_000) { server.requestCount > 0 }
            val before = compose.onNodeWithContentDescription(cardDescription(delayed) + ", activate to reveal cover").fetchSemanticsNode().boundsInRoot
            capture("art-loading")
            release.countDown()
            Thread.sleep(500)
            capture("art-loaded")
            val after = compose.onNodeWithContentDescription(cardDescription(delayed) + ", activate to reveal cover").fetchSemanticsNode().boundsInRoot
            assertEquals(before, after)
        } finally { release.countDown(); server.shutdown() }
    }

    @Test fun fixedClockFlipLiftEvidence() {
        val item = fixtures().first { it.id == "3564854d07b01ab672a977f7" }
        var revealed by mutableStateOf(false)
        compose.mainClock.autoAdvance = false
        compose.setContent {
            CloudShelfTheme(darkTheme = true) {
                Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).padding(30.dp)) {
                    val h = spineObjectHeight(item, 180.dp)
                    InteractiveSpineCard(item, revealed, spineObjectWidth(item, 25.dp, h), h, {})
                }
            }
        }
        compose.mainClock.advanceTimeBy(32)
        capture("motion-000")
        compose.runOnIdle { revealed = true }
        var previous = 0L
        for (time in listOf(16L, 48L, 96L, 160L, 320L, 640L)) {
            compose.mainClock.advanceTimeBy(time - previous)
            capture("motion-${time.toString().padStart(3, '0')}")
            val pixels = compose.onRoot().captureToImage().asAndroidBitmap()
            // The object starts at 30dp. Printed pixels must not escape its leading gutter.
            for (x in 0 until 20) for (y in 0 until 180) {
                val color = pixels.getPixel(x, y)
                assertTrue("Leading-edge clipping at $time ms ($x,$y)",
                    maxOf(android.graphics.Color.red(color), android.graphics.Color.green(color), android.graphics.Color.blue(color)) < 170)
            }
            previous = time
        }
    }
}
