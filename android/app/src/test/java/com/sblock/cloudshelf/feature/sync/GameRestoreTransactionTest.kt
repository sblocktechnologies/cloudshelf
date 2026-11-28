package com.sblock.cloudshelf.feature.sync

import java.io.ByteArrayInputStream
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class GameRestoreTransactionTest {
    private class Tree : SaveTree {
        val data = linkedMapOf("states/game.state.auto" to "before".toByteArray(), "saves/game.srm" to "battery".toByteArray())
        var writes = 0; var fail = false
        override fun list() = data.keys.map { SaveMapping(it, if (it.endsWith(".srm")) "battery-srm" else "auto", if (it.endsWith(".srm")) SaveRole.BATTERY else SaveRole.STATE) }
        override fun read(path: String) = data[path]?.let(::ByteArrayInputStream)
        override fun replace(path: String, bytes: ByteArray) { writes++; data[path] = if (fail) "partial".toByteArray() else bytes; if (fail) error("interrupted provider") }
        override fun remove(path: String) { data.remove(path) }
    }
    private class Fixture : AutoCloseable {
        val root = Files.createTempDirectory("restore-transaction").toFile()
        val global = DurableFiles(root.resolve("global")); val store = DurableFiles(root.resolve("game"))
        val key = sha256("binding".toByteArray()); val tree = Tree(); val engine = SaveSafety(store)
        val identity = RestoreIdentity(sha256("complete-package".toByteArray()), SaveCompatibility("gba", "disc", "package", "apk-hash", "core", "binary-hash", sha256("core-binary".toByteArray()), "arm64-v8a"))
        val after = "after".toByteArray()
        val selected = listOf(CapturedFile(tree.list().first(), sha256(after), after.size.toLong()))
        init { engine.confirmClosed(engine.recordLaunchBaseline(tree), true); store.write(sha256(after), after) }
        fun transaction() = GameRestoreTransaction(global, store, key)
        fun prepare() = transaction().prepare(tree, selected, identity, identity)
        override fun close() { root.deleteRecursively() }
    }
    @Test fun unknownCoreAndChangedLocalBytesCannotAuthorizeAWrite() {
        Fixture().use { f ->
            assertThrows(IllegalArgumentException::class.java) { f.transaction().prepare(f.tree, f.selected, f.identity.copy(compatibility = f.identity.compatibility.copy(coreVersion = "unknown")), f.identity) }
            val review = f.prepare(); f.tree.data["states/game.state.auto"] = "newer".toByteArray()
            assertThrows(IllegalStateException::class.java) { f.transaction().apply(review, f.tree, f.identity) }
            assertEquals(0, f.tree.writes); assertNull(GameRestoreTransaction.pending(f.global))
        }
    }
    @Test fun completedRestoreIsIdempotentAndUndoKeepsNewerBatteryBytes() {
        Fixture().use { f ->
            val review = f.prepare()
            f.transaction().apply(review, f.tree, f.identity)
            f.transaction().apply(review, f.tree, f.identity)
            assertEquals(1, f.tree.writes)
            assertEquals("after", String(f.tree.data.getValue("states/game.state.auto")))
            f.tree.data["saves/game.srm"] = "newer-battery".toByteArray()
            f.transaction().recover(f.tree, f.engine.hashes(f.tree), true)
            assertEquals("before", String(f.tree.data.getValue("states/game.state.auto")))
            assertEquals("newer-battery", String(f.tree.data.getValue("saves/game.srm")))
            assertTrue(f.store.file(sha256("newer-battery".toByteArray())).exists())
            assertTrue(f.store.file(sha256(f.after)).exists())
            assertNull(f.transaction().protectedIdentity()); assertNull(GameRestoreTransaction.pending(f.global))
        }
    }
    @Test fun interruptedWriteKeepsGlobalGateAndRestartRecoveryIsRepeatable() {
        Fixture().use { f ->
            val review = f.prepare(); f.tree.fail = true
            assertThrows(IllegalStateException::class.java) { f.transaction().apply(review, f.tree, f.identity) }
            assertNotNull(GameRestoreTransaction.pending(f.global))
            assertThrows(IllegalStateException::class.java) { GameRestoreTransaction.requireClear(f.global) }
            f.tree.fail = false
            // Inner recovery committed, outer acknowledgment did not.
            SaveSafety(f.store).recover(f.tree, f.engine.hashes(f.tree))
            f.transaction().recover(f.tree, f.engine.hashes(f.tree), true)
            assertEquals("before", String(f.tree.data.getValue("states/game.state.auto")))
            assertTrue(f.store.file(sha256("partial".toByteArray())).exists())
            assertNull(GameRestoreTransaction.pending(f.global))
        }
    }
    @Test fun completedInnerWriteWithLostOuterAcknowledgmentCanBeRecovered() {
        Fixture().use { f ->
            val review = f.prepare(); f.transaction().apply(review, f.tree, f.identity)
            f.global.writeVerifiedJson("restore-gate.json", org.json.JSONObject().put("key", f.key).put("review", review).put("phase", "prepared"))
            f.transaction().recover(f.tree, f.engine.hashes(f.tree), true)
            assertEquals("before", String(f.tree.data.getValue("states/game.state.auto")))
            assertNull(GameRestoreTransaction.pending(f.global))
        }
    }
    @Test fun completedUndoThatIsInterruptedBlocksLaunchAndRetainsPartialBytes() {
        Fixture().use { f ->
            val review = f.prepare(); f.transaction().apply(review, f.tree, f.identity)
            f.tree.fail = true
            assertThrows(IllegalStateException::class.java) { f.transaction().recover(f.tree, f.engine.hashes(f.tree), true) }
            assertNotNull(GameRestoreTransaction.pending(f.global)); assertTrue(f.engine.launchBlocked())
            f.tree.fail = false
            f.transaction().recover(f.tree, f.engine.hashes(f.tree), true)
            assertEquals("before", String(f.tree.data.getValue("states/game.state.auto")))
            assertTrue(f.store.file(sha256("partial".toByteArray())).exists())
        }
    }
    @Test fun successiveRestoresCanBeUndoneInOrderWithoutDroppingEarlierProtection() {
        Fixture().use { f ->
            val first = f.prepare(); f.transaction().apply(first, f.tree, f.identity)
            val later = "later".toByteArray(); f.store.write(sha256(later), later)
            val selected = listOf(f.selected.single().copy(hash = sha256(later), size = later.size.toLong()))
            val second = f.transaction().prepare(f.tree, selected, f.identity, f.identity)
            f.transaction().apply(second, f.tree, f.identity)
            f.transaction().recover(f.tree, f.engine.hashes(f.tree), true)
            assertEquals("after", String(f.tree.data.getValue("states/game.state.auto")))
            assertNotNull(f.transaction().protectedIdentity())
            f.transaction().recover(f.tree, f.engine.hashes(f.tree), true)
            assertEquals("before", String(f.tree.data.getValue("states/game.state.auto")))
            assertNull(f.transaction().protectedIdentity())
        }
    }
    @Test fun directoryOrCorruptJournalIsNotTreatedAsMissing() {
        Fixture().use { f ->
            f.store.file("restore.json").mkdir()
            assertTrue(f.engine.launchBlocked())
            f.global.write("restore-gate.json", "invalid".toByteArray())
            assertThrows(IllegalStateException::class.java) { GameRestoreTransaction.requireClear(f.global) }
        }
    }
}
