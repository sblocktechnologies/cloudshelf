package com.sblock.cloudshelf.data.download

import android.content.Context
import androidx.documentfile.provider.DocumentFile
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class AppGameFolderProviderTest {
    /** The calls GameStorage and the download worker make on a picked folder, on the built-in one. */
    @Test fun downloadPathWorksOnTheBuiltInFolder() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val root = requireNotNull(DocumentFile.fromTreeUri(context, AppGameFolderProvider.treeUri(context)))
        assertEquals("CloudShelf", root.name)
        root.findFile("Games")?.delete()
        val games = requireNotNull(root.createDirectory("Games"))
        val partial = requireNotNull(games.createFile("application/octet-stream", "fixture.gba.cloudshelf.part"))
        context.contentResolver.openOutputStream(partial.uri, "w")!!.use { it.write(byteArrayOf(1, 2)) }
        context.contentResolver.openOutputStream(partial.uri, "wa")!!.use { it.write(byteArrayOf(3)) }
        assertTrue(partial.renameTo("fixture.gba"))
        val final = requireNotNull(root.findFile("Games")?.findFile("fixture.gba"))
        assertArrayEquals(byteArrayOf(1, 2, 3), context.contentResolver.openInputStream(final.uri)!!.use { it.readBytes() })
        assertTrue(final.delete())
        assertNull(games.findFile("fixture.gba"))
        assertTrue(games.delete())
    }
}
