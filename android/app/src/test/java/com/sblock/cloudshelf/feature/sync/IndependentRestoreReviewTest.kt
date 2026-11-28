package com.sblock.cloudshelf.feature.sync

import java.io.ByteArrayInputStream
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

/** Corrective regressions derived from the preserved independent reproductions.
 * All source bytes are disposable JVM fixtures. No Android device is used. */
class IndependentRestoreReviewTest {
    private class Tree : SaveTree {
        val state = SaveMapping("states/game.state.auto", "auto", SaveRole.STATE)
        val card = SaveMapping("saves/game.srm", "battery-srm", SaveRole.MEMORY_CARD)
        val mappings = listOf(state, card)
        val data = linkedMapOf(state.path to "original-state".toByteArray(), card.path to "original-card".toByteArray())
        var rejectBeforeWrite = false
        var replacements = 0
        override fun list() = mappings.filter { it.path in data }
        override fun allowedMappings() = mappings
        override fun read(path: String) = data[path]?.let(::ByteArrayInputStream)
        override fun replace(path: String, bytes: ByteArray) {
            check(!rejectBeforeWrite) { "Provider refused before creating or replacing a file" }
            replacements++
            data[path] = bytes
        }
        override fun remove(path: String) { data.remove(path) }
    }
    private class Fixture : AutoCloseable {
        val root = Files.createTempDirectory("cloudshelf-independent-review").toFile()
        val global = DurableFiles(root.resolve("global"))
        val store = DurableFiles(root.resolve("game"))
        val tree = Tree()
        val engine = SaveSafety(store)
        val transaction = GameRestoreTransaction(global, store, sha256("binding".toByteArray()))
        val identity = RestoreIdentity(sha256("complete-content".toByteArray()), SaveCompatibility("psx", "disc", "package", "apk-hash", "core", "binary-hash", sha256("core".toByteArray()), "arm64-v8a"))
        init { engine.confirmClosed(engine.recordLaunchBaseline(tree), true) }
        fun prepare(target: SaveMapping, value: String): String {
            val bytes = value.toByteArray()
            store.write(sha256(bytes), bytes)
            return transaction.prepare(tree, listOf(CapturedFile(target, sha256(bytes), bytes.size.toLong())), identity, identity)
        }
        override fun close() { root.deleteRecursively() }
    }

    @Test fun earlierSharedCardMustRemainInCrossGameProtectionAfterStateRestore() {
        Fixture().use { f ->
            val first = f.prepare(f.tree.card, "restored-card")
            f.transaction.apply(first, f.tree, f.identity)
            val second = f.prepare(f.tree.state, "restored-state")
            f.transaction.apply(second, f.tree, f.identity)
            assertEquals("restored-card", String(f.tree.data.getValue(f.tree.card.path)))
            // This is the complete target lookup now used by the coordinator.
            val restarted = GameRestoreTransaction(f.global, f.store, sha256("binding".toByteArray()))
            val guarded = restarted.protectedTargets()
            println("Outstanding restored card: ${f.tree.card.path}; cross-game guard targets: ${guarded.map { it.path }}")
            assertTrue("An outstanding shared-card restore must still guard its folder against another game's launch", guarded.any { it.role == SaveRole.MEMORY_CARD })
            restarted.recover(f.tree, f.engine.hashes(f.tree), true)
            assertEquals(listOf(f.tree.card), restarted.protectedTargets())
            assertEquals("original-state", String(f.tree.data.getValue(f.tree.state.path)))
            restarted.recover(f.tree, f.engine.hashes(f.tree), true)
            assertTrue(restarted.protectedTargets().isEmpty())
            assertEquals("original-card", String(f.tree.data.getValue(f.tree.card.path)))
        }
    }

    @Test fun changedCoreCannotHideBehindADifferentLaterTarget() {
        Fixture().use { f ->
            val first = f.prepare(f.tree.state, "core-a-auto")
            f.transaction.apply(first, f.tree, f.identity)
            val different = f.identity.copy(compatibility = f.identity.compatibility.copy(coreVersion = "binary-sha256:" + sha256("core-b".toByteArray())))
            val bytes = "core-b-card".toByteArray(); f.store.write(sha256(bytes), bytes)
            assertThrows(IllegalArgumentException::class.java) {
                f.transaction.prepare(f.tree, listOf(CapturedFile(f.tree.card, sha256(bytes), bytes.size.toLong())), different, different)
            }
            assertEquals(1, f.tree.replacements)
            assertThrows(IllegalArgumentException::class.java) { f.transaction.protectedIdentity()!!.requireSameVerified(different) }
        }
    }

    @Test fun missingOrCyclicEarlierProtectionFailsClosed() {
        Fixture().use { f ->
            val first = f.prepare(f.tree.card, "card"); f.transaction.apply(first, f.tree, f.identity)
            val second = f.prepare(f.tree.state, "state"); f.transaction.apply(second, f.tree, f.identity)
            val plan = f.store.verifiedJson("review-$first.json")!!
            f.store.writeVerifiedJson("review-$first.json", plan.put("previousProtection", second))
            assertThrows(IllegalStateException::class.java) { f.transaction.protectedTargets() }
            f.store.file("review-$first.json").delete()
            assertThrows(IllegalStateException::class.java) { f.transaction.protectedIdentity() }
            assertThrows(IllegalStateException::class.java) { f.transaction.recover(f.tree, f.engine.hashes(f.tree), true) }
            assertEquals("card", String(f.tree.data.getValue(f.tree.card.path)))
        }
    }

    @Test fun stalePreparedReviewCannotForkTheUndoChainEvenIfBytesAreUnchanged() {
        Fixture().use { f ->
            val stale = f.prepare(f.tree.state, "original-state")
            val first = f.prepare(f.tree.state, "original-state"); f.transaction.apply(first, f.tree, f.identity)
            assertThrows(IllegalStateException::class.java) { f.transaction.apply(stale, f.tree, f.identity) }
            assertEquals(first, f.transaction.protectionReview())
        }
    }

    @Test fun recoveryMustNotDeleteATargetThatThisRestoreNeverCreated() {
        Fixture().use { f ->
            f.tree.data.remove(f.tree.state.path)
            val review = f.prepare(f.tree.state, "candidate-state")
            f.tree.rejectBeforeWrite = true
            assertThrows(IllegalStateException::class.java) { f.transaction.apply(review, f.tree, f.identity) }
            assertEquals(0, f.tree.replacements)
            assertNotNull(GameRestoreTransaction.pending(f.global))
            // An external writer creates a new save after the failed restore.
            val external = "user-created-after-refused-restore".toByteArray()
            f.tree.data[f.tree.state.path] = external
            f.tree.rejectBeforeWrite = false
            println("Restore created no target; recovery labels target for deletion: ${f.transaction.recoveryTargets(review)}")
            assertThrows(IllegalStateException::class.java) { f.transaction.recover(f.tree, f.engine.hashes(f.tree), true) }
            // Private retention is useful, but it does not prove source-file ownership.
            assertTrue(f.store.file(sha256(external)).exists())
            assertNotNull(GameRestoreTransaction.pending(f.global))
            assertArrayEquals("Recovery must not delete a file that the journal did not create", external, f.tree.data[f.tree.state.path])
        }
    }
}
