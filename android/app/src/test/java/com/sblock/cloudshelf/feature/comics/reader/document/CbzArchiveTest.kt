package com.sblock.cloudshelf.feature.comics.reader.document

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.FileOutputStream
import java.util.Random
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class CbzArchiveTest {
    @Test fun `ordering is case-insensitive full path lexical with case-sensitive tie break`() {
        val expected = listOf("a/001.png", "A/Page.png", "A/page.png", "b/010.jpg")
        repeat(100) { seed ->
            val names = expected.shuffled(Random(seed.toLong()))
            val file = zip(names.associateWith { it.toByteArray() })
            CbzArchive(file).use { assertEquals(expected, it.entries.map(CbzEntry::name)) }
        }
    }

    @Test fun `empty and unsupported-only archives are rejected`() {
        assertCorrupt(zip(emptyMap()))
        assertCorrupt(zip(mapOf("notes.txt" to byteArrayOf(1))))
    }

    @Test fun `duplicate exact names are rejected`() {
        val file = zip(linkedMapOf("same.png" to byteArrayOf(1), "sAme.png" to byteArrayOf(2)))
        file.writeBytes(file.readBytes().replaceAscii("sAme.png", "same.png"))
        assertCorrupt(file)
    }

    @Test fun `truncated archive is rejected`() {
        val file = zip(mapOf("page.png" to ByteArray(20) { it.toByte() }))
        file.writeBytes(file.readBytes().copyOf(file.length().toInt() / 2))
        assertCorrupt(file)
    }

    @Test fun `traversal entry materializes only to generated cache name`() {
        val file = zip(mapOf("../../outside/page.png" to "safe".toByteArray()))
        val root = temporary("cache").also { it.delete(); it.mkdirs() }
        CbzArchive(file).use { archive ->
            val materialized = archive.materialize(0, MaterializedPageStore(root, SHA, 1024))
            assertEquals("safe", materialized.file.readText())
            assertEquals(File(root, SHA).canonicalFile, requireNotNull(materialized.file.parentFile).canonicalFile)
            materialized.close()
            assertFalse(File(requireNotNull(root.parentFile), "outside/page.png").exists())
        }
    }

    @Test fun `entry count size and compression ratio limits are enforced`() {
        assertCorrupt(zip(mapOf("1.png" to byteArrayOf(1), "2.png" to byteArrayOf(2))), CbzLimits(maxEntries = 1))
        assertCorrupt(zip(mapOf("large.png" to ByteArray(5))), CbzLimits(maxPageBytes = 4))
        assertCorrupt(zip(mapOf("one.png" to byteArrayOf(1), "two.png" to byteArrayOf(2))), CbzLimits(maxTotalEntryNameBytes = 10))
        assertCorrupt(zip(mapOf("compressed.png" to ByteArray(10_000))), CbzLimits(maxCompressionRatio = 2))
    }

    @Test fun `ten thousand page directory indexes without reading page bodies`() {
        val file = temporary("large-directory.cbz")
        ZipOutputStream(FileOutputStream(file)).use { output ->
            repeat(10_000) { index ->
                output.putNextEntry(ZipEntry("pages/%05d.png".format(index)))
                output.write(byteArrayOf(index.toByte()))
                output.closeEntry()
            }
        }
        CbzArchive(file).use { archive ->
            assertEquals(10_000, archive.entries.size)
            assertEquals("pages/00000.png", archive.entries.first().name)
            assertEquals("pages/09999.png", archive.entries.last().name)
        }
    }

    @Test fun `bad CRC is rejected during materialization`() {
        val file = zip(mapOf("page.png" to "page bytes".toByteArray()))
        val bytes = file.readBytes()
        patchCrc(bytes, 0x04034b50, 14)
        patchCrc(bytes, 0x02014b50, 16)
        file.writeBytes(bytes)
        val root = temporary("crc-cache").also { it.delete(); it.mkdirs() }
        CbzArchive(file).use { archive ->
            try {
                archive.materialize(0, MaterializedPageStore(root, SHA, 1024))
                throw AssertionError("Expected corrupt CRC")
            } catch (expected: ComicDocumentException.Corrupt) {
                assertTrue(expected.message!!.contains("could not be read") || expected.message!!.contains("CRC"))
            }
        }
    }

    private fun patchCrc(bytes: ByteArray, signature: Int, crcOffset: Int) {
        val signatureBytes = byteArrayOf(signature.toByte(), (signature ushr 8).toByte(), (signature ushr 16).toByte(), (signature ushr 24).toByte())
        val index = bytes.indices.first { start -> start + 4 <= bytes.size && bytes.copyOfRange(start, start + 4).contentEquals(signatureBytes) }
        repeat(4) { bytes[index + crcOffset + it] = 0 }
    }

    private fun ByteArray.replaceAscii(from: String, to: String): ByteArray = apply {
        val source = from.toByteArray()
        val target = to.toByteArray()
        require(source.size == target.size)
        for (index in 0..size - source.size) if (copyOfRange(index, index + source.size).contentEquals(source)) target.copyInto(this, index)
    }

    private fun assertCorrupt(file: File, limits: CbzLimits = CbzLimits()) {
        try {
            CbzArchive(file, limits).close()
            throw AssertionError("Expected corrupt archive")
        } catch (_: ComicDocumentException.Corrupt) { }
    }

    private fun zip(entries: Map<String, ByteArray>): File = temporary("fixture.cbz").also { file ->
        ZipOutputStream(FileOutputStream(file)).use { output ->
            for ((name, bytes) in entries) {
                output.putNextEntry(ZipEntry(name))
                output.write(bytes)
                output.closeEntry()
            }
        }
    }

    private fun temporary(name: String): File = kotlin.io.path.createTempDirectory("cbz-test").resolve(name).toFile()

    companion object { private const val SHA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" }
}
