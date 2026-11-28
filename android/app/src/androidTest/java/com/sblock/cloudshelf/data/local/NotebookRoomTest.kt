package com.sblock.cloudshelf.data.local

import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.data.CatalogRepository
import com.sblock.cloudshelf.data.api.CloudShelfApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class NotebookRoomTest {
    @Test fun refreshReconciliationRemovesEmptyCatalogItemsAndMissingLibraries() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val database = Room.inMemoryDatabaseBuilder(context, CloudShelfDatabase::class.java).build()
        try {
            val dao = database.catalogDao()
            dao.replaceLibrary(
                LibraryEntity("old", "Old", "book"),
                listOf(MediaItemEntity("gone", "old", "book", "Gone", "Gone", null, null, null, null)),
                emptyList(), emptyList(), emptyList(), emptyList(), emptyList(),
            )
            dao.replaceLibrary(LibraryEntity("old", "Old", "book"), emptyList(), emptyList(), emptyList(), emptyList(), emptyList(), emptyList())
            dao.replaceLibrary(LibraryEntity("kept", "Kept", "notebook"), emptyList(), emptyList(), emptyList(), emptyList(), emptyList(), emptyList())
            assertTrue(dao.item("gone") == null)
            dao.reconcileLibraries(listOf("kept"))
            assertEquals(listOf("kept"), dao.observeLibraries().first().map { it.id })
        } finally {
            database.close()
        }
    }

    @Test fun notebookRelationMapsAndDraftPagesRemainIsolated() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val database = Room.inMemoryDatabaseBuilder(context, CloudShelfDatabase::class.java).build()
        try {
            database.catalogDao().replaceLibrary(
                LibraryEntity("notes", "Notes", "notebook"),
                listOf(MediaItemEntity("note", "notes", "notebook", "Field Notes", "Field Notes", null, "Ideas", null, null)),
                emptyList(), emptyList(), emptyList(), emptyList(), emptyList(),
                listOf(NotebookEntity("note", "Ideas", "#31546f", "linen", "spiral", 148f, 210f, "grid", 7f, 2, 1, "now")),
            )
            val repository = CatalogRepository(CloudShelfApi("https://example.invalid"), database.catalogDao())
            val details = repository.item("note").first()!!.details as MediaDetails.Notebook
            assertEquals("spiral", details.bindingStyle)
            assertEquals(148f, details.pageWidthMm)

            val pages = database.notebookPageDao()
            pages.saveCompletedStroke("note", 0, "{\"strokes\":[{\"id\":\"one\"}]}", 100)
            pages.saveCompletedStroke("note", 1, "{\"strokes\":[]}", 101)
            assertTrue(pages.page("note", 0)!!.dirty)
            assertFalse(pages.page("note", 1)!!.pageJson.contains("one"))
        } finally {
            database.close()
        }
    }
}
