package com.sblock.cloudshelf.feature.comics.reader.document

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import kotlin.io.path.createTempDirectory

class ScreenSizedPageTest {
    @Test fun `stream edge follows the display and the server's 256 px steps`() {
        assertEquals(2560, RemoteCbzDocument.streamEdge(2184)) // Fold 8 inner screen
        assertEquals(2816, RemoteCbzDocument.streamEdge(3200)) // capped at the decode size
        assertEquals(512, RemoteCbzDocument.streamEdge(200))
        assertEquals(1024, RemoteCbzDocument.streamEdge(900))
    }

    @Test fun `derived pages are cached by page and edge and must be JPEG`() {
        val root = createTempDirectory("derived-store").toFile()
        val store = MaterializedPageStore(root, "a".repeat(64), 1L shl 20)
        assertNull(store.acquireDerived(3, 2560))

        val jpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 1, 2, 3)
        val temporary = store.temporaryDerived(3, 1024).also { it.file.writeBytes(jpeg) }
        store.publishDerived(3, 2560, temporary).close()
        val cached = store.acquireDerived(3, 2560)
        assertNotNull(cached)
        assertEquals(jpeg.toList(), cached!!.file.readBytes().toList())
        cached.close()
        assertNull(store.acquireDerived(3, 2048))

        val notJpeg = store.temporaryDerived(4, 1024).also { it.file.writeBytes(byteArrayOf(0x89.toByte(), 0x50)) }
        assertThrows(IllegalArgumentException::class.java) { store.publishDerived(4, 2560, notJpeg) }
    }
}
