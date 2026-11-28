package com.sblock.cloudshelf.feature.comics.reader.document

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.zip.CRC32
import kotlin.io.path.createTempDirectory

class MaterializedPageStoreTest {
    @Test fun `disk budget is shared across document revisions`() {
        val root = createTempDirectory("page-store").toFile()
        val firstStore = MaterializedPageStore(root, SHA_A, 5)
        val first = CbzEntry(0, "first.png", 4, 4, CRC32().apply { update(ByteArray(4)) }.value, "image/png")
        val firstTemp = firstStore.temporary(first).also { it.file.writeBytes(ByteArray(4)) }
        val firstLease = firstStore.publish(first, firstTemp)
        val firstFile = firstLease.file
        firstLease.close()
        firstFile.setLastModified(1)

        val secondStore = MaterializedPageStore(root, SHA_B, 5)
        val second = CbzEntry(0, "second.png", 4, 4, CRC32().apply { update(ByteArray(4) { 1 }) }.value, "image/png")
        val secondTemp = secondStore.temporary(second).also { it.file.writeBytes(ByteArray(4) { 1 }) }
        val secondLease = secondStore.publish(second, secondTemp)
        val secondFile = secondLease.file

        assertFalse(firstFile.exists())
        assertTrue(secondFile.exists())
        secondLease.close()
    }

    @Test fun `initialization counts abandoned partials against disk budget`() {
        val root = createTempDirectory("page-partials").toFile()
        val revision = root.resolve(SHA_A).also { it.mkdirs() }
        repeat(3) { revision.resolve("abandoned-$it.part").writeBytes(ByteArray(4)) }

        MaterializedPageStore(root, SHA_A, 5)

        assertTrue(root.walkTopDown().filter(File::isFile).sumOf { it.length() } <= 5)
    }

    @Test fun `same-length corruption is rejected before cache reuse`() {
        val root = createTempDirectory("page-corruption").toFile()
        val bytes = "good".toByteArray()
        val page = CbzEntry(0, "page.png", bytes.size.toLong(), bytes.size.toLong(), CRC32().apply { update(bytes) }.value, "image/png")
        val store = MaterializedPageStore(root, SHA_A, 100)
        val temporary = store.temporary(page).also { it.file.writeBytes(bytes) }
        val published = store.publish(page, temporary)
        val file = published.file
        published.close()
        file.writeBytes("evil".toByteArray())

        assertNull(store.acquire(page))
        assertFalse(file.exists())
    }

    @Test fun `same-page publication keeps the pinned validated target`() {
        val root = createTempDirectory("page-publication").toFile()
        val bytes = "page".toByteArray()
        val page = CbzEntry(0, "page.png", bytes.size.toLong(), bytes.size.toLong(), CRC32().apply { update(bytes) }.value, "image/png")
        val firstStore = MaterializedPageStore(root, SHA_A, 100)
        val first = firstStore.publish(page, firstStore.temporary(page).also { it.file.writeBytes(bytes) })
        val secondStore = MaterializedPageStore(root, SHA_A, 100)
        val duplicate = secondStore.temporary(page).also { it.file.writeBytes(bytes) }
        val second = secondStore.publish(page, duplicate)

        assertEquals("page", first.file.readText())
        assertEquals(first.file.canonicalFile, second.file.canonicalFile)
        assertFalse(duplicate.file.exists())
        first.close()
        second.close()
    }

    @Test fun `pinned file survives cross-document pruning until consumer closes`() {
        val root = createTempDirectory("page-pins").toFile()
        val firstStore = MaterializedPageStore(root, SHA_A, 5)
        val first = CbzEntry(0, "first.png", 4, 4, CRC32().apply { update(ByteArray(4)) }.value, "image/png")
        val firstLease = firstStore.publish(first, firstStore.temporary(first).also { it.file.writeBytes(ByteArray(4)) })
        firstLease.file.setLastModified(1)
        val secondStore = MaterializedPageStore(root, SHA_B, 5)
        val second = CbzEntry(0, "second.png", 4, 4, CRC32().apply { update(ByteArray(4) { 1 }) }.value, "image/png")
        val secondLease = secondStore.publish(second, secondStore.temporary(second).also { it.file.writeBytes(ByteArray(4) { 1 }) })

        assertTrue(firstLease.file.exists())
        firstLease.close()
        secondLease.close()
        secondStore.prune()
        assertFalse(root.resolve("$SHA_A/000000-${"%08x".format(first.crc32)}.page").exists())
    }

    companion object {
        private const val SHA_A = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        private const val SHA_B = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
}
