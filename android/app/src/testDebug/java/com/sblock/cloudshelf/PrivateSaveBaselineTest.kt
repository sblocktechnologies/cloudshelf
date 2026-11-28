package com.sblock.cloudshelf

import com.sblock.cloudshelf.feature.sync.*
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream
import java.nio.file.Files
import java.util.UUID

class PrivateSaveBaselineTest {
    private class Source : SaveTree {
        var value = "original".toByteArray()
        var race = false
        override fun list() = listOf(SaveMapping("states/FFV.state.auto", "auto", SaveRole.STATE))
        override fun read(path: String) = ByteArrayInputStream(value.copyOf()).also { if (race) value = "changed".toByteArray() }
        override fun replace(path: String, bytes: ByteArray) { error("Source replacement is forbidden") }
        override fun remove(path: String) { error("Source removal is forbidden") }
    }
    @Test fun privateCopyRetainsBytesAndAnIdempotentManifestWithoutSourceWrites() {
        val root = Files.createTempDirectory("private-baseline-test").toFile()
        try {
            val source = Source(); val files = DurableFiles(root); val copy = PrivateSaveBaseline(files)
            val request = UUID.randomUUID().toString()
            val first = copy.copy(request, mapOf("plain-ffv" to source))
            assertTrue(first.getBoolean("sourceReadOnly")); assertFalse(first.getBoolean("coreCompatibilityVerified"))
            val hash = first.getJSONArray("files").getJSONObject(0).getString("sha256")
            assertEquals("original", files.file(hash).readText())
            source.value = "later".toByteArray()
            assertEquals(first.toString(), copy.copy(request, mapOf("plain-ffv" to source)).toString())
            copy.copy(UUID.randomUUID().toString(), mapOf("plain-ffv" to source))
            assertEquals("original", files.file(hash).readText())
            assertEquals(2, root.listFiles()!!.count { it.name.startsWith("baseline-") })
        } finally { root.deleteRecursively() }
    }
    @Test fun cancellationDoesNotPublishABaseline() {
        val root = Files.createTempDirectory("private-baseline-cancel").toFile()
        try {
            var checks = 0
            assertThrows(java.util.concurrent.CancellationException::class.java) {
                PrivateSaveBaseline(DurableFiles(root)).copy(UUID.randomUUID().toString(), mapOf("plain-ffv" to Source())) {
                    if (++checks == 3) throw java.util.concurrent.CancellationException()
                }
            }
            assertFalse(root.listFiles()!!.any { it.name.startsWith("baseline-") })
        } finally { root.deleteRecursively() }
    }
    @Test fun changingSourceDoesNotPublishABaseline() {
        val root = Files.createTempDirectory("private-baseline-race").toFile()
        try {
            val source = Source().apply { race = true }
            assertThrows(IllegalStateException::class.java) { PrivateSaveBaseline(DurableFiles(root)).copy(UUID.randomUUID().toString(), mapOf("plain-ffv" to source)) }
            assertFalse(root.listFiles()!!.any { it.name.startsWith("baseline-") })
        } finally { root.deleteRecursively() }
    }
}
