package com.sblock.cloudshelf.feature.comics.reader.ui

import android.graphics.Bitmap
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.feature.comics.reader.NativeReaderUiState
import com.sblock.cloudshelf.feature.comics.reader.ReaderDocumentInfo
import com.sblock.cloudshelf.feature.comics.reader.ReaderLayoutResult
import com.sblock.cloudshelf.feature.comics.reader.ReaderMode
import com.sblock.cloudshelf.feature.comics.reader.ReaderRect
import com.sblock.cloudshelf.feature.comics.reader.ReaderSearchState
import com.sblock.cloudshelf.feature.comics.reader.ReaderState
import com.sblock.cloudshelf.feature.comics.reader.ReaderTextSelection
import com.sblock.cloudshelf.feature.comics.reader.ReaderZoomState
import com.sblock.cloudshelf.feature.comics.reader.ReadingDirection
import com.sblock.cloudshelf.feature.comics.reader.render.Lease
import com.sblock.cloudshelf.ui.theme.AppThemeSetting
import com.sblock.cloudshelf.ui.theme.AppThemeStore
import com.sblock.cloudshelf.feature.reader.PageRect
import com.sblock.cloudshelf.feature.reader.PdfDocumentSummary
import com.sblock.cloudshelf.feature.reader.PdfOutlineItem
import com.sblock.cloudshelf.feature.reader.PdfSearchHit
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** What a PDF adds to the page reader, and that a document only shows what it supports. */
@RunWith(AndroidJUnit4::class)
class PdfReaderChromeTest {
    @get:Rule val compose = createComposeRule()

    private val summary = PdfDocumentSummary(
        "a".repeat(64), 40,
        listOf(PdfOutlineItem("Opening", 0, 0), PdfOutlineItem("The Middle", 10, 0), PdfOutlineItem("A Detail", 12, 1)),
        hasText = true, hasTextEdition = true,
    )

    private fun page(pageIndex: Int = 11): Pair<NativeReaderUiState.Page, Lease<Bitmap>> {
        val bitmap = Bitmap.createBitmap(20, 30, Bitmap.Config.ARGB_8888)
        val lease = Lease(bitmap) { if (!bitmap.isRecycled) bitmap.recycle() }
        val reader = ReaderState("pdf", "a".repeat(64), 1, 40, pageIndex, 0.0, ReaderMode.PAGE, ReadingDirection.LTR, null)
        return NativeReaderUiState.Page(
            reader, "A PDF book", listOf(NativeReaderUiState.RenderedPage(pageIndex, lease)), ReaderZoomState(), true, 0,
            ReaderLayoutResult(listOf(ReaderRect(0, 0, 320, 600)), false, ReaderMode.PAGE),
        ) to lease
    }

    @Test fun aPdfBookGetsSectionSearchNotesContentsThemeAndReflow() {
        val (state, lease) = page()
        var reflowPage: Int? = -1
        var notes = 0
        var searches = 0
        var wentTo = -1
        val themeBefore = AppThemeStore.setting.value
        compose.setContent {
            NativeComicReaderScreen(
                state = state,
                onViewport = { _, _, _ -> }, onPrevious = {}, onNext = {}, onPhysicalLeft = {}, onPhysicalRight = {},
                onScrollPage = { _, _ -> }, onMode = {}, onDirection = {}, onZoom = {}, onDoubleTapZoom = {},
                onPan = { _, _ -> }, onToggleChrome = {}, onRetry = {}, onBack = {},
                info = ReaderDocumentInfo("pdf", isBook = true, isPdf = true),
                pdfDocument = summary,
                extras = ReaderExtras(
                    onGoToPage = { wentTo = it },
                    onOpenSearch = { searches++ },
                    onReflow = { reflowPage = it },
                    onNote = { notes++ },
                ),
            )
        }
        // The strip above the bar names the place; the bar has the same five places as every other screen.
        compose.onNodeWithText("The Middle", substring = true).assertIsDisplayed()
        compose.onNodeWithContentDescription("At page 12 of 40").assertIsDisplayed()
        compose.onNodeWithContentDescription("Shelf").assertHasClickAction()
        compose.onNodeWithContentDescription("Search").assertHasClickAction().performClick()
        assertEquals(1, searches)
        compose.onNodeWithContentDescription("More").assertHasClickAction().performClick()
        compose.onNodeWithText("Annotate this page").performClick()
        assertEquals(1, notes)

        compose.onNodeWithContentDescription("Contents").assertHasClickAction().performClick()
        compose.onNodeWithText("A Detail").assertIsDisplayed().performClick()
        assertEquals(12, wentTo)

        compose.onNodeWithContentDescription("Display").performClick()
        compose.onNodeWithText("Night").performScrollTo().assertHasClickAction().performClick()
        // The Theme group sets the theme of the whole app, not of this reader alone.
        assertEquals(AppThemeSetting.NIGHT, AppThemeStore.setting.value)
        compose.onNodeWithText("Night").assertIsSelected()
        AppThemeStore.write(androidx.test.platform.app.InstrumentationRegistry.getInstrumentation().targetContext, themeBefore)
        compose.onNodeWithText("Original pages").assertIsSelected()
        compose.onNodeWithText("Reflowed text").performClick()
        assertEquals(null, reflowPage)
        lease.close()
    }

    @Test fun aComicOrADesignedPdfShowsOnlyWhatItSupports() {
        val (state, lease) = page()
        compose.setContent {
            NativeComicReaderScreen(
                state = state,
                onViewport = { _, _, _ -> }, onPrevious = {}, onNext = {}, onPhysicalLeft = {}, onPhysicalRight = {},
                onScrollPage = { _, _ -> }, onMode = {}, onDirection = {}, onZoom = {}, onDoubleTapZoom = {},
                onPan = { _, _ -> }, onToggleChrome = {}, onRetry = {}, onBack = {},
                info = ReaderDocumentInfo("pdf", isBook = true, isPdf = true),
                // Text to search, but a layout the server does not offer reflowed.
                pdfDocument = summary.copy(outline = emptyList(), hasTextEdition = false),
                extras = ReaderExtras(onReflow = {}),
            )
        }
        compose.onNodeWithText("A PDF book", substring = true).assertIsDisplayed()
        compose.onNodeWithContentDescription("Search").assertExists()
        // No notes and no outline: those places stay empty rather than showing something that does nothing.
        compose.onNodeWithContentDescription("More").assertDoesNotExist()
        compose.onNodeWithContentDescription("Contents").assertDoesNotExist()
        compose.onNodeWithContentDescription("Display").performClick()
        compose.onNodeWithText("Reflowed text").assertDoesNotExist()
        compose.onNodeWithText("Paper").assertExists()
        lease.close()
    }

    @Test fun searchListsResultsAndOpensTheChosenOne() {
        val (state, lease) = page()
        val hits = listOf(
            PdfSearchHit(3, "…the first place the word appears…", listOf(PageRect(.1f, .1f, .2f, .12f))),
            PdfSearchHit(20, "…and a later place…", listOf(PageRect(.1f, .5f, .2f, .52f))),
        )
        var search by mutableStateOf(ReaderSearchState(active = true, query = "word", hits = hits))
        var opened = -1
        var closed = 0
        compose.setContent {
            NativeComicReaderScreen(
                state = state,
                onViewport = { _, _, _ -> }, onPrevious = {}, onNext = {}, onPhysicalLeft = {}, onPhysicalRight = {},
                onScrollPage = { _, _ -> }, onMode = {}, onDirection = {}, onZoom = {}, onDoubleTapZoom = {},
                onPan = { _, _ -> }, onToggleChrome = {}, onRetry = {}, onBack = {},
                info = ReaderDocumentInfo("pdf", isBook = true, isPdf = true),
                pdfDocument = summary,
                search = search,
                extras = ReaderExtras(onSearchHit = { opened = it; search = search.copy(current = it) }, onCloseSearch = { closed++ }),
            )
        }
        compose.onNodeWithText("2 found").assertIsDisplayed()
        compose.onNodeWithText("…and a later place…").assertIsDisplayed().performClick()
        assertEquals(1, opened)
        compose.onNodeWithText("2 of 2").assertIsDisplayed()
        compose.onNodeWithContentDescription("Next match").assertHasClickAction()
        compose.onNodeWithContentDescription("Close search").performClick()
        assertEquals(1, closed)
        lease.close()
    }

    @Test fun aSelectedParagraphCanBeCopiedOrReflowedFromThere() {
        val (state, lease) = page()
        var dismissed = 0
        var textViewPage: Int? = null
        compose.setContent {
            NativeComicReaderScreen(
                state = state,
                onViewport = { _, _, _ -> }, onPrevious = {}, onNext = {}, onPhysicalLeft = {}, onPhysicalRight = {},
                onScrollPage = { _, _ -> }, onMode = {}, onDirection = {}, onZoom = {}, onDoubleTapZoom = {},
                onPan = { _, _ -> }, onToggleChrome = {}, onRetry = {}, onBack = {},
                info = ReaderDocumentInfo("pdf", isBook = true, isPdf = true),
                pdfDocument = summary,
                selection = ReaderTextSelection(11, "A whole paragraph of selected text.", listOf(PageRect(.1f, .1f, .9f, .2f))),
                extras = ReaderExtras(onClearSelection = { dismissed++ }, onReflow = { textViewPage = it }),
            )
        }
        compose.onNodeWithContentDescription("Selected text from page 12").assertIsDisplayed()
        compose.onNodeWithText("A whole paragraph of selected text.").assertIsDisplayed()
        compose.onNodeWithText("Copy all").assertHasClickAction()
        compose.onNodeWithText("Reflow from here").performClick()
        assertEquals(11, textViewPage)
        compose.onNodeWithContentDescription("Close selection").performClick()
        assertEquals(1, dismissed)
        lease.close()
    }
}
