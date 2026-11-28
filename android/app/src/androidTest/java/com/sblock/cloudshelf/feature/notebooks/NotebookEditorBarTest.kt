package com.sblock.cloudshelf.feature.notebooks

import androidx.activity.ComponentActivity
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipe
import androidx.compose.ui.geometry.Offset
import androidx.test.espresso.Espresso
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.data.api.CloudShelfApi
import com.sblock.cloudshelf.data.local.NotebookPageDao
import com.sblock.cloudshelf.data.local.NotebookPageDraftEntity
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flowOf
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.ConcurrentHashMap

/**
 * The notebook editor under the one bar, against a local fake server: no library data needed. Covers the
 * bar showing on open, the first stroke putting it away, the foot band bringing it back, every tool in
 * the bar and its panels, and Back closing a panel, then the bar, then leaving.
 */
@RunWith(AndroidJUnit4::class)
class NotebookEditorBarTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    private lateinit var server: MockWebServer
    private val pages = ConcurrentHashMap<Int, String>()
    @Volatile private var pageCount = 2

    @Before fun start() {
        server = MockWebServer().apply {
            dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest): MockResponse {
                    val path = request.path.orEmpty()
                    return when (request.method) {
                        "GET" -> page(path.substringAfterLast('/').toInt())
                        "PUT" -> {
                            val index = path.substringAfterLast('/').toInt()
                            pages[index] = request.body.readUtf8()
                            page(index)
                        }
                        "POST" -> MockResponse().setResponseCode(201).setHeader("Content-Type", "application/json")
                            .setBody("""{"schema":"cloudshelf/v1","data":{"notebookId":"note","pageIndex":${pageCount++},"revision":1}}""")
                        else -> MockResponse().setResponseCode(404)
                    }
                }
            }
            start()
        }
    }

    @After fun stop() { server.shutdown() }

    private fun page(index: Int) = MockResponse().setResponseCode(200).setHeader("Content-Type", "application/json").setHeader("ETag", "e$index")
        .setBody("""{"schema":"cloudshelf/v1","data":{"notebookId":"note","pageIndex":$index,"revision":1,"updatedAt":"now","ink":${pages[index] ?: """{"strokes":[]}"""}}}""")

    @Test fun barToolsAndBackOrder() {
        val model = NotebookViewModel("note", NotebookRepository(CloudShelfApi(server.url("/").toString()), MemoryDao()))
        var shelf = 0
        compose.setContent {
            CloudShelfTheme {
                val state by model.state.collectAsState()
                NotebookEditorScreen("Test notebook", state, onShelf = { shelf++ }, viewModel = model)
            }
        }
        compose.runOnUiThread { model.configure(details(pageCount)) }
        compose.waitUntil(5_000) { !model.state.value.pageLoading }

        // The bar shows when the notebook opens, with the page's place and its quick actions above it.
        compose.onNodeWithContentDescription("Shelf").assertExists()
        compose.onNodeWithContentDescription("At page 1 of 2").assertExists()

        // The first stroke draws, and puts the bar away.
        compose.onNodeWithContentDescription("Writable page 1 of 2").performTouchInput {
            swipe(Offset(width * .3f, height * .3f), Offset(width * .6f, height * .35f), 120)
        }
        compose.waitUntil(5_000) { model.state.value.document.strokes.size == 1 }
        compose.onNodeWithContentDescription("Shelf").assertDoesNotExist()

        // The band under the page brings it back; it is not the page, so it never draws.
        compose.onNodeWithContentDescription("Page 1 of 2 ·", substring = true).performClick()
        compose.onNodeWithContentDescription("Shelf").assertExists()
        assertEquals(1, model.state.value.document.strokes.size)

        // Pen panel: tool, colour, width. A tap outside it closes it without drawing.
        compose.onNodeWithContentDescription("Pen").performClick()
        compose.onNodeWithContentDescription("Pen panel").assertExists()
        compose.onNodeWithText("Eraser").performClick()
        assertEquals(InkTool.ERASER, model.state.value.tool)
        compose.onNodeWithContentDescription("Pen color Blue").performClick()
        assertEquals("#1D4ED8", model.state.value.color)
        assertEquals(InkTool.PEN, model.state.value.tool)
        compose.onNodeWithText("Bold").performClick()
        assertEquals(3f, model.state.value.width)
        compose.onNodeWithContentDescription("Pen color Blue").assertIsSelected()
        Espresso.pressBack()
        compose.onNodeWithContentDescription("Pen panel").assertDoesNotExist()
        compose.onNodeWithContentDescription("Shelf").assertExists()

        // Undo in the strip.
        compose.onNodeWithText("Undo").performClick()
        compose.waitUntil(5_000) { model.state.value.document.strokes.isEmpty() && !model.state.value.pageLoading }

        // Page arrows in the strip.
        compose.onNodeWithContentDescription("Next page").performClick()
        compose.waitUntil(5_000) { model.state.value.pageIndex == 1 && !model.state.value.pageLoading }
        compose.onNodeWithContentDescription("Previous page").performClick()
        compose.waitUntil(5_000) { model.state.value.pageIndex == 0 && !model.state.value.pageLoading }

        // Pages: jump to a page, and add one.
        compose.onNodeWithContentDescription("Pages").performClick()
        compose.onNodeWithText("Page 2").performClick()
        compose.waitUntil(5_000) { model.state.value.pageIndex == 1 && !model.state.value.pageLoading }
        compose.onNodeWithContentDescription("Pages").performClick()
        compose.onNodeWithText("Add page").performClick()
        compose.waitUntil(5_000) { model.state.value.pageCount == 3 && model.state.value.pageIndex == 2 && !model.state.value.pageLoading }

        // More: clear this page, after a stroke on it, with its confirmation.
        compose.onNodeWithContentDescription("Writable page 3 of 3").performTouchInput {
            swipe(Offset(width * .3f, height * .5f), Offset(width * .6f, height * .5f), 120)
        }
        compose.waitUntil(5_000) { model.state.value.document.strokes.size == 1 && !model.state.value.pageLoading }
        compose.onNodeWithContentDescription("Page 3 of 3", substring = true).performClick()
        compose.onNodeWithContentDescription("More").performClick()
        compose.onNodeWithText("Clear this page").performClick()
        compose.onNodeWithText("Clear page").performClick()
        compose.waitUntil(5_000) { model.state.value.document.strokes.isEmpty() }

        // Shelf.
        compose.onNodeWithContentDescription("Shelf").performClick()
        assertEquals(1, shelf)

        // Back: a panel, then the bar, then the screen.
        // More shows only what can be done: an empty page with no sync problem has none.
        compose.onNodeWithContentDescription("More").assertDoesNotExist()
        compose.onNodeWithContentDescription("Pen").performClick()
        compose.onNodeWithContentDescription("Pen panel").assertExists()
        Espresso.pressBack()
        compose.onNodeWithContentDescription("Pen panel").assertDoesNotExist()
        compose.onNodeWithContentDescription("Shelf").assertExists()
        Espresso.pressBack()
        compose.onNodeWithContentDescription("Shelf").assertDoesNotExist()
        // Nothing is open, so the screen holds no Back handler: the next Back leaves (NotebookActivity finishes).
        compose.runOnIdle { assertFalse(compose.activity.onBackPressedDispatcher.hasEnabledCallbacks()) }
    }

    private fun details(pageCount: Int) = MediaDetails.Notebook(
        description = null, coverColor = "#123456", coverStyle = "plain", bindingStyle = "spiral",
        pageWidthMm = 148f, pageHeightMm = 210f, paperStyle = "ruled", lineSpacingMm = 7f,
        pageCount = pageCount, revision = 1, updatedAt = "now",
    )

    private class MemoryDao : NotebookPageDao {
        private val values = ConcurrentHashMap<Int, NotebookPageDraftEntity>()
        override suspend fun page(notebookId: String, pageIndex: Int): NotebookPageDraftEntity? = values[pageIndex]
        override fun observePage(notebookId: String, pageIndex: Int): Flow<NotebookPageDraftEntity?> = flowOf(values[pageIndex])
        override suspend fun put(value: NotebookPageDraftEntity) { values[value.pageIndex] = value }
        override suspend fun saveCompletedStroke(notebookId: String, pageIndex: Int, pageJson: String, now: Long) {
            val current = values[pageIndex]
            values[pageIndex] = NotebookPageDraftEntity(
                notebookId, pageIndex, pageJson, current?.serverRevision ?: 0, current?.serverEtag.orEmpty(), true,
                maxOf(now, (current?.updatedAt ?: 0L) + 1L),
            )
        }
    }
}
