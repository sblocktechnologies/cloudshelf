package com.sblock.cloudshelf.feature.sync

import java.io.ByteArrayInputStream
import java.nio.file.Files
import java.util.UUID
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

/** R1: only disposable fixture bytes. Restart every transaction API call. */
class RestoreAfterPartialUndoTest {
    private class Fixture : AutoCloseable {
        val root = Files.createTempDirectory("restore-after-partial-undo").toFile()
        val global = DurableFiles(root.resolve("global"))
        val store = DurableFiles(root.resolve("game"))
        val key = sha256("binding".toByteArray())
        val card = SaveMapping("saves/game.srm", "battery-srm", SaveRole.MEMORY_CARD)
        val state = SaveMapping("states/game.state.auto", "auto", SaveRole.STATE)
        val originals = linkedMapOf(card.path to "original-card".toByteArray(), state.path to "original-state".toByteArray())
        val data = originals.mapValues { it.value.copyOf() }.toMutableMap()
        var writes = 0
        var interrupt = false
        val tree = object : SaveTree {
            override fun list() = listOf(card, state)
            override fun read(path: String) = data[path]?.let(::ByteArrayInputStream)
            override fun replace(path: String, bytes: ByteArray) {
                writes++
                data[path] = if (interrupt) "partial".toByteArray() else bytes
                check(!interrupt) { "Injected provider interruption" }
            }
            override fun remove(path: String) { error("No deletion expected") }
        }
        val engine = SaveSafety(store)
        val identity = RestoreIdentity(sha256("complete-content".toByteArray()), SaveCompatibility("psx", "disc", "package", "apk-hash", "core", "binary-hash", sha256("core".toByteArray()), "arm64-v8a"))
        init { engine.confirmClosed(engine.recordLaunchBaseline(tree), true) }
        fun tx() = GameRestoreTransaction(global, store, key)
        fun prepare(target: SaveMapping, value: String): String {
            val bytes = value.toByteArray()
            store.write(sha256(bytes), bytes)
            return tx().prepare(tree, listOf(CapturedFile(target, sha256(bytes), bytes.size.toLong())), identity, identity)
        }
        fun apply(id: String) = tx().apply(id, tree, identity)
        fun undo() = tx().recover(tree, engine.hashes(tree), true)
        fun journal(id: String) = store.verifiedJson("restore-journal-$id.json")!!
        fun plan(id: String) = store.verifiedJson("review-$id.json")!!
        fun gate(id: String) = global.writeVerifiedJson("restore-gate.json", JSONObject().put("key", key).put("review", id).put("phase", "prepared"))
        fun assertProtected(vararg targets: SaveMapping) {
            assertEquals(targets.toSet(), tx().protectedTargets().toSet())
            if (targets.isNotEmpty()) {
                assertEquals(identity, tx().protectedIdentity())
                val changed = identity.copy(compatibility = identity.compatibility.copy(coreVersion = "binary-sha256:" + sha256("other-core".toByteArray())))
                assertThrows(IllegalArgumentException::class.java) { tx().protectedIdentity()!!.requireSameVerified(changed) }
            } else assertNull(tx().protectedIdentity())
        }
        fun assertOriginals() = originals.forEach { (path, bytes) -> assertArrayEquals(path, bytes, data.getValue(path)) }
        fun afterUndoB(): Pair<String, String> {
            val a = prepare(card, "restored-card-A"); apply(a)
            assertProtected(card)
            val b = prepare(state, "restored-state-B"); apply(b)
            assertProtected(card, state)
            undo()
            assertProtected(card)
            assertEquals(journal(b).getString("id"), store.verifiedJson("restore.json")!!.getString("id"))
            assertEquals("recovered", store.verifiedJson("restore.json")!!.getString("phase"))
            assertArrayEquals(originals.getValue(state.path), data.getValue(state.path))
            assertEquals("restored-card-A", String(data.getValue(card.path)))
            return a to b
        }
        override fun close() { check(root.deleteRecursively()) }
    }

    @Test fun restoreAThenBThenUndoBThenCThenRestartUndoCAndUndoARetainsProtectionAndOriginals() {
        Fixture().use { f ->
            val (a, b) = f.afterUndoB()
            val c = f.prepare(f.state, "restored-state-C")
            assertEquals(f.journal(b).getString("id"), f.plan(c).getString("previousJournal"))
            assertEquals(f.journal(a).getString("id"), f.plan(c).getString("previousProtectionJournal"))
            f.apply(c)
            assertEquals("restored-state-C", String(f.data.getValue(f.state.path)))
            f.assertProtected(f.card, f.state)
            val writes = f.writes
            f.apply(c) // Exact retry is an acknowledgment, not another source write.
            assertEquals(writes, f.writes)
            f.undo()
            f.assertProtected(f.card)
            assertArrayEquals(f.originals.getValue(f.state.path), f.data.getValue(f.state.path))
            assertEquals("restored-card-A", String(f.data.getValue(f.card.path)))
            assertThrows(IllegalStateException::class.java) { f.apply(c) }
            f.undo()
            f.assertProtected()
            f.assertOriginals()
            assertNull(GameRestoreTransaction.pending(f.global))
            for (value in listOf("restored-card-A", "restored-state-B", "restored-state-C")) {
                assertArrayEquals(value.toByteArray(), f.store.file(sha256(value.toByteArray())).readBytes())
            }
            println("R1_PASS: A / B / undo B / C / restart / exact retry / undo C / undo A; card/core protection and original fixture bytes verified")
        }
    }

    @Test fun prospectiveMalformedPredecessorsAreRejectedBeforeGateOrSourceWrites() {
        for (mode in listOf("wrong-protection-id", "missing-recovered", "unrecovered", "wrong-recovered-id", "legacy-mismatch")) {
            Fixture().use { f ->
                val (_, b) = f.afterUndoB()
                val c = f.prepare(f.state, "restored-state-C")
                val plan = f.plan(c)
                val engineId = f.journal(b).getString("id")
                when (mode) {
                    "wrong-protection-id" -> f.store.writeVerifiedJson("review-$c.json", plan.put("previousProtectionJournal", UUID.randomUUID().toString()))
                    "missing-recovered" -> check(f.store.file("restore-$engineId.json").delete())
                    "unrecovered" -> f.store.writeVerifiedJson("restore-$engineId.json", f.store.verifiedJson("restore-$engineId.json")!!.put("phase", "complete"))
                    "wrong-recovered-id" -> f.store.writeVerifiedJson("restore-$engineId.json", f.store.verifiedJson("restore-$engineId.json")!!.put("id", UUID.randomUUID().toString()))
                    "legacy-mismatch" -> { plan.remove("previousProtectionJournal"); f.store.writeVerifiedJson("review-$c.json", plan) }
                }
                val before = f.engine.hashes(f.tree)
                val writes = f.writes
                val gate = f.global.file("restore-gate.json").readBytes()
                assertThrows(mode, IllegalStateException::class.java) { f.apply(c) }
                assertEquals(mode, before, f.engine.hashes(f.tree))
                assertEquals(mode, writes, f.writes)
                assertArrayEquals(mode, gate, f.global.file("restore-gate.json").readBytes())
            }
        }
    }

    @Test fun prepareRejectsAnUnverifiableRecoveredSnapshot() {
        Fixture().use { f ->
            val (_, b) = f.afterUndoB()
            check(f.store.file("restore-${f.journal(b).getString("id")}.json").delete())
            val writes = f.writes
            assertThrows(IllegalStateException::class.java) { f.prepare(f.state, "restored-state-C") }
            assertEquals(writes, f.writes)
            f.assertProtected(f.card)
        }
    }

    @Test fun malformedPublishedChainStillBlocksProtectionAndUndoWithoutWrites() {
        for (mode in listOf("missing", "cycle", "wrong-id")) {
            Fixture().use { f ->
                val (a, _) = f.afterUndoB()
                val c = f.prepare(f.state, "restored-state-C"); f.apply(c)
                when (mode) {
                    "missing" -> check(f.store.file("restore-journal-$a.json").delete())
                    "cycle" -> f.store.writeVerifiedJson("review-$a.json", f.plan(a).put("previousProtection", c))
                    "wrong-id" -> f.store.writeVerifiedJson("review-$c.json", f.plan(c).put("previousProtectionJournal", UUID.randomUUID().toString()))
                }
                val before = f.engine.hashes(f.tree)
                val writes = f.writes
                assertThrows(IllegalStateException::class.java) { f.tx().protectedTargets() }
                assertThrows(IllegalStateException::class.java) { f.undo() }
                assertEquals(before, f.engine.hashes(f.tree))
                assertEquals(writes, f.writes)
            }
        }
    }

    @Test fun crashAtEachOuterRestoreBoundaryAfterPartialUndoKeepsEarlierProtection() {
        for (mode in listOf("before-engine", "before-archive", "before-protection", "before-ack")) {
            Fixture().use { f ->
                val (a, _) = f.afterUndoB()
                val c = f.prepare(f.state, "restored-state-C")
                if (mode != "before-engine") f.apply(c)
                // Reconstruct durable publication boundaries, with real completed engine bytes.
                if (mode == "before-archive") check(f.store.file("restore-journal-$c.json").delete())
                if (mode in listOf("before-archive", "before-protection")) {
                    f.store.writeVerifiedJson("restore-protection.json", JSONObject().put("review", a))
                }
                f.gate(c)
                assertThrows(IllegalStateException::class.java) { f.apply(c) }
                assertNotNull(GameRestoreTransaction.pending(f.global))
                f.undo()
                f.assertProtected(f.card)
                assertArrayEquals(f.originals.getValue(f.state.path), f.data.getValue(f.state.path))
                f.undo()
                f.assertOriginals()
                f.assertProtected()
                assertNull(GameRestoreTransaction.pending(f.global))
            }
        }
    }

    @Test fun interruptedCWriteAndUndoRetryRetainPartialBytesAndCardProtection() {
        for (duringUndo in listOf(false, true)) {
            Fixture().use { f ->
                f.afterUndoB()
                val c = f.prepare(f.state, "restored-state-C")
                if (duringUndo) f.apply(c)
                f.interrupt = true
                assertThrows(IllegalStateException::class.java) { if (duringUndo) f.undo() else f.apply(c) }
                assertNotNull(GameRestoreTransaction.pending(f.global))
                assertTrue(f.engine.launchBlocked())
                f.interrupt = false
                f.undo()
                assertTrue(f.store.exists(sha256("partial".toByteArray())))
                f.assertProtected(f.card)
                f.undo()
                f.assertOriginals()
                f.assertProtected()
            }
        }
    }

    @Test fun lostUndoAcknowledgmentBeforeOrAfterPointerRewindDoesNotUndoATwice() {
        for (rewound in listOf(false, true)) {
            Fixture().use { f ->
                val (a, _) = f.afterUndoB()
                val c = f.prepare(f.state, "restored-state-C"); f.apply(c)
                f.gate(c)
                f.engine.recover(f.tree, f.engine.hashes(f.tree), true)
                if (rewound) f.store.writeVerifiedJson("restore-protection.json", JSONObject().put("review", a))
                val writes = f.writes
                f.undo()
                assertEquals(writes, f.writes)
                f.assertProtected(f.card)
                assertEquals("restored-card-A", String(f.data.getValue(f.card.path)))
                f.undo()
                f.assertOriginals()
            }
        }
    }

    @Test fun validLegacyReviewsAndStaleReviewChecksRemainSupported() {
        Fixture().use { f ->
            fun legacy(target: SaveMapping, bytes: String): String {
                val id = f.prepare(target, bytes)
                val plan = f.plan(id); plan.remove("previousProtectionJournal")
                f.store.writeVerifiedJson("review-$id.json", plan)
                f.apply(id)
                return id
            }
            legacy(f.card, "restored-card-A")
            legacy(f.state, "restored-state-B")
            val stale = f.prepare(f.state, "restored-state-C")
            f.undo()
            assertThrows(IllegalStateException::class.java) { f.apply(stale) }
            val c = f.prepare(f.state, "restored-state-C"); f.apply(c)
            f.assertProtected(f.card, f.state)
            f.undo(); f.undo()
            f.assertOriginals()
            f.assertProtected()
        }
    }
}
