package com.sblock.cloudshelf.feature.sync

import java.io.ByteArrayInputStream
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class SaveSafetyTest {
    private class Tree : SaveTree {
        val data = linkedMapOf("mGBA/Game.state.auto" to "auto".toByteArray(), "mGBA/Game.state" to "manual".toByteArray(), "mGBA/Game.state1" to "one".toByteArray(), "mGBA/Game.state99" to "ninety-nine".toByteArray(), "mGBA/Game.srm" to "battery".toByteArray(), "mGBA/Game.rtc" to "clock".toByteArray(), "mGBA/Game.state.auto.png" to "thumbnail".toByteArray())
        var failReplace = false
        var extraTargets = emptyList<SaveMapping>()
        override fun allowedMappings() = (list() + extraTargets).distinct()
        var reads = 0
        var onRead: (() -> Unit)? = null
        override fun list() = discoverSaveMappings(data.keys.toList(), "mGBA", "Game")
        override fun read(path: String): ByteArrayInputStream? { reads++; onRead?.invoke(); return data[path]?.let(::ByteArrayInputStream) }
        override fun replace(path: String, bytes: ByteArray) { data[path] = if (failReplace) "partial".toByteArray() else bytes; if (failReplace) error("Provider interrupted") }
        override fun replaceWithCreationEvidence(path: String, bytes: ByteArray, expected: String?, created: (org.json.JSONObject) -> Unit) {
            check(data[path]?.let(::sha256) == expected)
            if (expected == null) {
                data[path] = byteArrayOf()
                created(org.json.JSONObject().put("path", path).put("name", path.substringAfter('/')).put("fixture", true))
            }
            replace(path, bytes)
        }
        override fun removeCreated(path: String, evidence: org.json.JSONObject, expected: String) {
            check(evidence.getBoolean("fixture") && data[path]?.let(::sha256) == expected)
            data.remove(path)
        }
        override fun remove(path: String) { error("Creation evidence required") }
    }
    private fun temp() = Files.createTempDirectory("cloudshelf-save-test").toFile().apply { deleteOnExit() }
    private fun closed(engine: SaveSafety, tree: Tree) { val token = engine.recordLaunchBaseline(tree); engine.confirmClosed(token, true) }
    private fun fails(block: () -> Unit) { try { block(); fail("Expected a safety failure") } catch (_: IllegalStateException) {} }

    @Test fun allSlotsAndRolesRemainDistinct() {
        val tree = Tree(); val engine = SaveSafety(DurableFiles(temp())); closed(engine, tree)
        val capture = engine.capture(tree)
        assertEquals(7, capture.files.size)
        assertEquals(setOf("auto", "manual", "number-1", "number-99", "battery-srm", "rtc"), capture.files.map { it.mapping.slot }.toSet())
        assertEquals(capture.files.first { it.mapping.slot == "auto" && it.mapping.role == SaveRole.STATE }.hash, capture.files.first { it.mapping.role == SaveRole.THUMBNAIL }.stateHash)
        tree.data.remove("mGBA/Game.state.auto.png")
        assertFalse(engine.capture(tree).files.any { it.mapping.role == SaveRole.THUMBNAIL })
    }
    @Test fun returnDoesNotProveCloseAndStalePreviewIsNotUsed() {
        val tree = Tree(); val dir = temp(); val engine = SaveSafety(DurableFiles(dir)); val token = engine.recordLaunchBaseline(tree)
        fails { SaveSafety(DurableFiles(dir)).capture(tree) }
        tree.data["mGBA/Game.state.auto"] = "new state".toByteArray()
        engine.confirmClosed(token, true)
        assertFalse(engine.capture(tree).files.any { it.mapping.role == SaveRole.THUMBNAIL })
    }
    @Test fun backgroundCaptureRetainsStableFilesWithoutClaimingNormalClosure() {
        val tree = Tree(); val dir = temp(); val engine = SaveSafety(DurableFiles(dir))
        val token = engine.recordLaunchBaseline(tree)
        fails { engine.capture(tree) }
        val capture = engine.captureBackgrounded(tree)
        engine.sealBackgroundCapture(token, capture.hashes())
        assertFalse(engine.needsCloseConfirmation())
        assertEquals("stable-background-capture", DurableFiles(dir).verifiedJson("session.json")!!.getString("closure"))
        assertEquals(capture.hashes(), engine.stableCapture()!!.hashes)
        assertEquals(7, capture.files.size)
        assertEquals("auto", String(dir.resolve(capture.files.first { it.mapping.slot == "auto" && it.mapping.role == SaveRole.STATE }.hash).readBytes()))
    }
    @Test fun changingFilesDoNotPublishCapture() {
        val tree = Tree(); val dir = temp(); val engine = SaveSafety(DurableFiles(dir)); closed(engine, tree)
        tree.onRead = { if (tree.reads % 3 == 0) tree.data["mGBA/Game.state.auto"] = tree.reads.toString().toByteArray() }
        fails { engine.capture(tree) }
        assertTrue(dir.listFiles().orEmpty().none { it.name.startsWith("capture-") })
    }
    @Test fun stagedRestoreRoundTripProtectsBatteryAndRecoversPartialWriteAfterRestart() {
        val tree = Tree(); val dir = temp(); val engine = SaveSafety(DurableFiles(dir)); closed(engine, tree)
        val original = engine.capture(tree).files.filter { it.mapping.role == SaveRole.STATE }
        tree.data["mGBA/Game.state.auto"] = "newer local".toByteArray()
        tree.data["mGBA/Game.srm"] = "newer battery".toByteArray()
        val expected = engine.hashes(tree)
        tree.failReplace = true
        fails { engine.restore(tree, original, expected, true) }
        assertTrue(engine.launchBlocked())
        val restarted = SaveSafety(DurableFiles(dir)); fails { restarted.recordLaunchBaseline(tree) }
        tree.failReplace = false
        restarted.recover(tree, restarted.hashes(tree))
        assertFalse(restarted.launchBlocked())
        assertEquals(expected, restarted.hashes(tree))
        restarted.restore(tree, original, expected, true)
        assertEquals("auto", String(tree.data.getValue("mGBA/Game.state.auto")))
        assertEquals("newer battery", String(tree.data.getValue("mGBA/Game.srm")))
        assertTrue(dir.listFiles().orEmpty().any { it.name.startsWith("backup-") && it.readBytes().contentEquals("newer battery".toByteArray()) })
    }
    @Test fun newExplicitTargetCanRecoverWithoutDeletingOtherSlotsAndJournalCorruptionBlocksLaunch() {
        val tree = Tree(); val files = DurableFiles(temp()); val engine = SaveSafety(files); closed(engine, tree)
        val original = engine.capture(tree).files.first { it.mapping.role == SaveRole.STATE }
        val target = SaveMapping("mGBA/Game.state5", "number-5", SaveRole.STATE)
        tree.extraTargets = listOf(target)
        val selected = original.copy(mapping = target)
        val before = engine.hashes(tree)
        tree.failReplace = true
        fails { engine.restore(tree, listOf(selected), before, true) }
        tree.failReplace = false
        engine.recover(tree, engine.hashes(tree))
        assertEquals(before, engine.hashes(tree))
        assertEquals("partial", files.file(sha256("partial".toByteArray())).readText())
        engine.restore(tree, listOf(selected), before, true)
        val journal = files.file("restore.json")
        journal.writeText(journal.readText().replace("complete", "writing"))
        assertTrue(engine.launchBlocked())
        fails { engine.recordLaunchBaseline(tree) }
        assertEquals(before.size + 1, tree.data.size)
    }

    @Test fun lastMomentChangeAndCorruptionBlockRestore() {
        val tree = Tree(); val files = DurableFiles(temp()); val engine = SaveSafety(files); closed(engine, tree)
        val captured = engine.capture(tree).files.filter { it.mapping.role == SaveRole.STATE }
        val before = engine.hashes(tree)
        tree.data["mGBA/Game.state1"] = "external change".toByteArray()
        fails { engine.restore(tree, captured, before, true) }
        files.write(captured.first().hash, "corrupt".toByteArray())
        fails { engine.restore(tree, captured, engine.hashes(tree), true) }
        assertEquals("external change", String(tree.data.getValue("mGBA/Game.state1")))
    }
    @Test fun quotaFailureDoesNotPruneSourceOrPublish() {
        val dir = temp(); val tree = Tree(); val engine = SaveSafety(DurableFiles(dir, 8192), maxCaptureBytes = 1)
        closed(engine, tree); val before = engine.hashes(tree); fails { engine.capture(tree) }
        assertEquals(before, engine.hashes(tree)); assertTrue(dir.listFiles().orEmpty().none { it.name.startsWith("capture-") })
    }
    @Test fun unsafeNamesAndContentCoreChangesAreRejected() {
        listOf("../save", "/save", "CON.srm", "a\\b", "a:b", "a//b", "x. ", "a?b").forEach { assertFalse(it, safeSaveMapping(it)) }
        val cue = ContentPart("primary", 0, "game.cue", 3, sha256("cue".toByteArray()))
        val bin = ContentPart("disc-data", 1, "game.bin", 3, sha256("bin".toByteArray()))
        assertNotEquals(contentIdentity(listOf(cue, bin)), contentIdentity(listOf(cue, bin.copy(hash = sha256("new".toByteArray())))))
        assertEquals(contentIdentity(listOf(cue, bin)), contentIdentity(listOf(bin, cue)))
        assertEquals("1f16b0c524b2f0a82fee19b995da6679405499adaf711fd68bb2ee7f51716fe7", contentIdentity(listOf(cue, bin)))
        assertEquals("73b37954e0fa5b62e20af4e23f5bb5f12d27b06ebfb6846447e0b44a410e3189", contentIdentity(listOf(
            ContentPart("disc-data", 0, "😀.bin", 3, sha256("cue".toByteArray())),
            ContentPart("disc-data", 0, "\uE000.bin", 3, sha256("bin".toByteArray())))))
        val core = SaveCompatibility("gba", "disc1", "com.retroarch", "1.22.2", "mgba", "0.10", "buildhash", "arm64")
        assertTrue(core.verifiedFor(core)); assertFalse(core.verifiedFor(core.copy(coreVersion = "0.11")))
        assertFalse(core.copy(coreVersion = "unknown").verifiedFor(core.copy(coreVersion = "unknown")))
        // coreBuild is the version label (older records repeat the core hash there); coreVersion pins the binary.
        assertTrue(core.verifiedFor(core.copy(coreBuild = "libretro-versions:0.10")))
    }
}
