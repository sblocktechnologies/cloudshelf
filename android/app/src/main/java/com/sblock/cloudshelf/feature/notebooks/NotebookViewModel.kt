package com.sblock.cloudshelf.feature.notebooks

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.sblock.cloudshelf.core.model.MediaDetails
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

data class NotebookEditorState(
    val details: MediaDetails.Notebook? = null,
    val pageIndex: Int = 0,
    val pageCount: Int = 1,
    val document: InkDocument = InkDocument(),
    val activePoints: List<InkPoint> = emptyList(),
    val activeTool: InkTool = InkTool.PEN,
    val tool: InkTool = InkTool.PEN,
    val color: String = "#18332A",
    val width: Float = 1.5f,
    val syncState: NotebookSyncState = NotebookSyncState.SAVING,
    val message: String? = null,
    val addingPage: Boolean = false,
    val pageLoading: Boolean = true,
)

class NotebookViewModel(
    private val notebookId: String,
    private val repository: NotebookRepository,
    private val lastViewedPage: (MediaDetails.Notebook) -> Int = { 0 },
    private val onViewedPage: (MediaDetails.Notebook, Int) -> Unit = { _, _ -> },
) : ViewModel() {
    private val mutableState = MutableStateFlow(NotebookEditorState())
    private var documentVersion = 0L
    val state: StateFlow<NotebookEditorState> = mutableState.asStateFlow()

    fun configure(details: MediaDetails.Notebook) {
        if (mutableState.value.details != null) return
        mutableState.value = mutableState.value.copy(details = details, pageCount = details.pageCount.coerceAtLeast(1))
        viewModelScope.launch {
            val index = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { lastViewedPage(details) }
            openPage(index.coerceIn(0, mutableState.value.pageCount - 1))
        }
    }

    fun setTool(tool: InkTool) { mutableState.value = mutableState.value.copy(tool = tool) }
    fun setColor(color: String) { mutableState.value = mutableState.value.copy(color = color, tool = InkTool.PEN) }
    fun setWidth(width: Float) { mutableState.value = mutableState.value.copy(width = width.coerceIn(.5f, 8f)) }

    fun beginStroke(point: InkPoint, eraser: Boolean = false) {
        val state = mutableState.value
        if (state.pageLoading || state.addingPage) return
        // Save completion can update sync status while this stroke remains active.
        // Finishing the stroke advances documentVersion before its own save starts.
        mutableState.value = state.copy(activePoints = listOf(point), activeTool = if (eraser) InkTool.ERASER else state.tool)
    }

    fun appendPoint(point: InkPoint) = appendPoints(listOf(point))

    fun appendPoints(points: List<InkPoint>) {
        val state = mutableState.value
        if (state.pageLoading || state.addingPage || state.activePoints.isEmpty() || points.isEmpty()) return
        mutableState.value = state.copy(activePoints = state.activePoints + points)
    }

    fun cancelStroke() {
        if (mutableState.value.pageLoading || mutableState.value.addingPage) return
        mutableState.value = mutableState.value.copy(activePoints = emptyList())
    }

    fun finishStroke() {
        val state = mutableState.value
        if (state.pageLoading || state.addingPage || state.activePoints.isEmpty()) return
        val stroke = InkStroke(tool = state.activeTool, color = state.color, width = state.width, points = state.activePoints)
        persist(state.document.copy(strokes = state.document.strokes + stroke))
    }

    fun undo() {
        val state = mutableState.value
        if (state.pageLoading || state.addingPage) return
        val strokes = state.document.strokes
        if (strokes.isNotEmpty()) persist(state.document.copy(strokes = strokes.dropLast(1)))
    }

    fun clearPage() {
        val state = mutableState.value
        if (!state.pageLoading && !state.addingPage) persist(InkDocument())
    }

    fun previousPage() {
        val state = mutableState.value
        if (!state.pageLoading && !state.addingPage && state.pageIndex > 0) openPage(state.pageIndex - 1)
    }

    fun nextPage() {
        val state = mutableState.value
        if (!state.pageLoading && !state.addingPage && state.pageIndex + 1 < state.pageCount) openPage(state.pageIndex + 1)
    }

    fun goToPage(index: Int) {
        val state = mutableState.value
        if (!state.pageLoading && !state.addingPage && state.activePoints.isEmpty() && index in 0 until state.pageCount && index != state.pageIndex) openPage(index)
    }

    fun addPage() {
        val state = mutableState.value
        // Do not begin navigation while an in-progress gesture still owns input.
        if (state.pageLoading || state.addingPage || state.activePoints.isNotEmpty()) return
        val version = ++documentVersion
        mutableState.value = state.copy(addingPage = true, message = null)
        viewModelScope.launch {
            val result = repository.addPage(notebookId)
            val current = mutableState.value
            // A newer document/navigation generation owns the editor now; a
            // delayed POST must not select its page or overwrite status.
            if (version != documentVersion || !current.addingPage) return@launch
            result.fold(
                onSuccess = { index ->
                    mutableState.value = current.copy(pageCount = maxOf(current.pageCount, index + 1), addingPage = false)
                    openPage(index)
                },
                onFailure = { error -> mutableState.value = current.copy(addingPage = false, syncState = NotebookSyncState.OFFLINE, message = error.message) },
            )
        }
    }

    fun retrySave() {
        if (mutableState.value.pageLoading || mutableState.value.addingPage) return
        val page = mutableState.value.pageIndex
        val version = documentVersion
        mutableState.value = mutableState.value.copy(syncState = NotebookSyncState.SAVING, message = null)
        viewModelScope.launch { apply(repository.retrySave(notebookId, page), page, version) }
    }

    fun retryConflict() {
        if (mutableState.value.pageLoading || mutableState.value.addingPage) return
        val page = mutableState.value.pageIndex
        val version = documentVersion
        mutableState.value = mutableState.value.copy(syncState = NotebookSyncState.SAVING, message = null)
        viewModelScope.launch { apply(repository.retryConflict(notebookId, page), page, version) }
    }

    fun reloadServerPage() {
        val state = mutableState.value
        if (!state.pageLoading && !state.addingPage) openPage(state.pageIndex, reloadDirty = true)
    }

    private fun openPage(index: Int, reloadDirty: Boolean = false) {
        val version = ++documentVersion
        mutableState.value = mutableState.value.copy(pageIndex = index, document = InkDocument(), activePoints = emptyList(), syncState = NotebookSyncState.SAVING, message = null, pageLoading = true)
        viewModelScope.launch(start = CoroutineStart.UNDISPATCHED) {
            val details = mutableState.value.details
            if (details != null) kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO + kotlinx.coroutines.NonCancellable) {
                // Last-page sync failure must not stop or replace notebook ink.
                runCatching { onViewedPage(details, index) }
            }
            apply(repository.openPage(notebookId, index, reloadDirty), index, version)
        }
    }

    private fun persist(document: InkDocument) {
        val state = mutableState.value
        if (state.pageLoading || state.addingPage) return
        val page = state.pageIndex
        val version = ++documentVersion
        mutableState.value = state.copy(document = document, activePoints = emptyList(), syncState = NotebookSyncState.SAVING, message = null)
        // Start immediately so repository persistence enters its non-cancellable,
        // ordered boundary before an Activity close can clear this ViewModel.
        viewModelScope.launch(start = CoroutineStart.UNDISPATCHED) {
            apply(repository.saveCompletedDocument(notebookId, page, document), page, version)
        }
    }

    private fun apply(page: NotebookPageState, expectedPage: Int, expectedVersion: Long? = null) {
        if (mutableState.value.pageIndex != expectedPage || expectedVersion != null && expectedVersion != documentVersion) return
        mutableState.value = mutableState.value.copy(document = page.document, syncState = page.syncState, message = page.message, pageLoading = false)
    }
}
