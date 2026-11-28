package com.sblock.cloudshelf.feature.sync

import com.sblock.cloudshelf.core.model.MediaFile
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test
import java.io.ByteArrayInputStream

class VerifiedGamePackageTest {
    private val bytes = linkedMapOf("psx/disc/game.cue" to "FILE \"Track 01.bin\" BINARY\nFILE \"Track 02.bin\" BINARY\n".toByteArray(), "psx/disc/Track 01.bin" to byteArrayOf(1, 2), "psx/disc/Track 02.bin" to byteArrayOf(3, 4))
    private fun files(values: Map<String, ByteArray> = bytes) = values.entries.mapIndexed { index, (path, value) -> MediaFile("file-$index", if (index == 0) "primary" else "disc-data", index, path, path.substringAfterLast('/'), "application/octet-stream", value.size.toLong(), sha256(value), "", "content://fixture/$index") }
    @Test fun readsAndHashesEveryCuePayload() = runBlocking {
        val files = files(); val read = mutableListOf<String>()
        val identity = verifiedGamePackage(files) { file -> read += file.relativePath; ByteArrayInputStream(bytes.getValue(file.relativePath)) }
        assertEquals(files.map { it.relativePath }, read)
        assertEquals(contentIdentity(files.map { ContentPart(it.role, it.order, it.relativePath, it.size, it.sha256) }), identity)
        assertEquals(identity, declaredGamePackage(files))
    }
    @Test fun rejectsAMissingCueSiblingEvenWhenEverySuppliedFileHasAValidHash() = runBlocking {
        try { verifiedGamePackage(files().dropLast(1)) { ByteArrayInputStream(bytes.getValue(it.relativePath)) }; fail("Missing sibling accepted") }
        catch (_: IllegalArgumentException) { }
    }
    @Test fun rejectsChangedBytesAndEscapingCueReferences() = runBlocking {
        try { verifiedGamePackage(files()) { ByteArrayInputStream(if (it.relativePath.endsWith("02.bin")) byteArrayOf(7, 8) else bytes.getValue(it.relativePath)) }; fail("Changed payload accepted") }
        catch (_: IllegalStateException) { }
        val unsafe = mapOf("game.cue" to "FILE \"../outside.bin\" BINARY\n".toByteArray())
        try { verifiedGamePackage(files(unsafe)) { ByteArrayInputStream(unsafe.getValue(it.relativePath)) }; fail("Escaping reference accepted") }
        catch (_: IllegalArgumentException) { }
    }
}
