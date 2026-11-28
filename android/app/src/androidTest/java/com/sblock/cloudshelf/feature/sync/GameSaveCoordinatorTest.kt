package com.sblock.cloudshelf.feature.sync

import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.core.model.*
import kotlinx.coroutines.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.ByteArrayInputStream
import java.io.File
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class GameSaveCoordinatorTest {
    private class Fixture : AutoCloseable {
        val base = ApplicationProvider.getApplicationContext<Context>()
        val id = UUID.randomUUID().toString()
        val directory = File(base.cacheDir, "game-coordinator-$id").apply { mkdirs() }
        val context = object : ContextWrapper(base) {
            override fun getNoBackupFilesDir() = directory
            override fun getSharedPreferences(name: String, mode: Int) = base.getSharedPreferences("$id-$name", mode)
        }
        val sync = ProgressSync(context, { "https://coordinator.test" }, { null })
        val coordinator = GameSaveCoordinator(context, sync)
        val root = File(directory, "game-save-sync")
        override fun close() { directory.deleteRecursively(); base.deleteSharedPreferences("$id-cloudshelf_settings") }
    }
    private fun item(type: String = "retroarch") = MediaItem(
        id = "fixture-game", libraryId = "games", kind = MediaKind.GAME, title = "Disposable game", summary = null, description = null,
        artwork = emptyMap(), sortTitle = "Disposable game",
        details = MediaDetails.Game("gba", "Game Boy Advance", type, "rom", "mgba_libretro_android.so"), files = emptyList(),
    )
    @Test fun globalRecoveryAndOtherServerSessionBlockEveryGameLauncher() = runBlocking {
        Fixture().use { f ->
            val files = DurableFiles(f.root)
            files.write("restore-gate.json", "interrupted or corrupt".toByteArray())
            var calls = 0
            for (type in listOf("retroarch", "play")) {
                try { f.coordinator.launch(item(type), Intent()) { calls++ }; fail("Recovery gate was bypassed") }
                catch (_: IllegalStateException) { }
            }
            assertEquals(0, calls)
            files.file("restore-gate.json").delete()
            files.writeVerifiedJson("active.json", JSONObject().put("active", true).put("key", "other-server-binding").put("title", "Another server's game"))
            try { f.coordinator.launch(item(), Intent()) { calls++ }; fail("Active content was bypassed") }
            catch (_: IllegalStateException) { }
            assertEquals(0, calls)
            files.writeVerifiedJson("active.json", JSONObject().put("active", false))
            f.coordinator.launch(item(), Intent()) { calls++ } // Only a fake callback, never an activity or game.
            assertEquals(1, calls)
        }
    }
    @Test fun completedRestoreAlsoBlocksUnmappedGamesAndSharedCardFolderReuse() = runBlocking {
        Fixture().use { f ->
            val files = DurableFiles(f.root)
            val owner = sha256("other-server-owner".toByteArray())
            val states = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2Ffixture-states"
            val saves = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2Ffixture-saves"
            files.writeVerifiedJson("binding-$owner.json", JSONObject().put("key", owner).put("states", states).put("saves", saves).put("basenames", org.json.JSONArray().put("Shared")))
            val store = DurableFiles(File(f.root, owner))
            val identity = RestoreIdentity(sha256("package".toByteArray()), SaveCompatibility("psx", "disc", "package", "apk-hash", "core", "binary-hash", sha256("core".toByteArray()), "arm64-v8a"))
            val card = SaveMapping("saves/Shared.mcr", "card", SaveRole.MEMORY_CARD)
            val state = SaveMapping("states/Alternate.state.auto", "auto", SaveRole.STATE)
            val data = linkedMapOf(card.path to "card-before".toByteArray(), state.path to "state-before".toByteArray())
            val tree = object : SaveTree {
                override fun list() = listOf(card, state)
                override fun read(path: String) = data[path]?.let(::ByteArrayInputStream)
                override fun replace(path: String, bytes: ByteArray) { data[path] = bytes }
                override fun remove(path: String) { error("No deletion expected") }
            }
            val engine = SaveSafety(store)
            engine.confirmClosed(engine.recordLaunchBaseline(tree), true)
            fun restore(target: SaveMapping) {
                val bytes = "restored-${target.path}".toByteArray(); store.write(sha256(bytes), bytes)
                val transaction = GameRestoreTransaction(files, store, owner)
                val review = transaction.prepare(tree, listOf(CapturedFile(target, sha256(bytes), bytes.size.toLong())), identity, identity)
                transaction.apply(review, tree, identity)
            }
            restore(card)
            var called = false
            try { f.coordinator.launch(item(), Intent()) { called = true }; fail("Unmapped launch bypassed completed restore protection") } catch (_: IllegalArgumentException) {}
            val current = sha256("${serverScope("https://coordinator.test")}\nfixture-game".toByteArray())
            files.writeVerifiedJson("binding-$current.json", JSONObject().put("key", current).put("states", states).put("saves", saves).put("basenames", org.json.JSONArray().put("Other")))
            try { f.coordinator.launch(item(), Intent()) { called = true }; fail("Another game reused the protected card folder") } catch (_: IllegalStateException) {}
            assertFalse(called)
            restore(state) // B
            GameRestoreTransaction(files, store, owner).recover(tree, engine.hashes(tree), true)
            assertEquals(listOf(card), GameRestoreTransaction(files, store, owner).protectedTargets())
            assertEquals("state-before", String(data.getValue(state.path)))
            // A non-RetroArch launch has no binding of its own, so the protection refuses it outright.
            try { GameSaveCoordinator(f.context, f.sync).launch(item("play"), Intent()) { called = true }; fail("Undo B dropped A's shared-card protection") } catch (_: IllegalArgumentException) {}
            assertFalse(called)
            restore(state) // C after undo B must still permit ordered undo C, then A.
            assertEquals(setOf(card, state), GameRestoreTransaction(files, store, owner).protectedTargets().toSet())
            // A new coordinator reads durable protection, not in-memory state.
            val restarted = GameSaveCoordinator(f.context, f.sync)
            repeat(2) {
                try { restarted.launch(item("play"), Intent()) { called = true }; fail("Earlier card protection was lost") } catch (_: IllegalArgumentException) {}
                assertFalse(called)
                GameRestoreTransaction(files, store, owner).recover(tree, engine.hashes(tree), true)
            }
            assertEquals("card-before", String(data.getValue(card.path)))
            assertEquals("state-before", String(data.getValue(state.path)))
            restarted.launch(item("play"), Intent()) { called = true }
            assertTrue(called)
        }
    }
    @Test fun syncOptInDoesNotFollowAServerSwitchOrAnUnscopedLegacyFlag() {
        Fixture().use { f ->
            val preferences = f.context.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE)
            preferences.edit().putBoolean("progress_sync_enabled", true).commit()
            val first = ProgressSync(f.context, { "https://coordinator.test" }, { null })
            val second = ProgressSync(f.context, { "https://another.test" }, { null })
            assertFalse(first.enabled()); assertFalse(second.enabled())
            assertNotNull(first.message.value)
            preferences.edit().putBoolean(progressSyncPreferenceKey("https://coordinator.test"), true).commit()
            assertTrue(first.enabled()); assertFalse(second.enabled())
            first.setEnabled(false)
            assertFalse(first.enabled()); assertFalse(second.enabled())
        }
    }
    @Test fun launchGateStaysLockedThroughTheActualHandoff() = runBlocking {
        Fixture().use { f ->
            val entered = CompletableDeferred<Unit>(); val release = CompletableDeferred<Unit>()
            val first = async { f.coordinator.launch(item(), Intent()) { entered.complete(Unit); release.await() } }
            entered.await()
            val removing = CompletableDeferred<Unit>()
            val second = async { removing.complete(Unit); f.coordinator.remove("fixture-game") { } }
            removing.await()
            assertNull(withTimeoutOrNull(100) { second.await(); true })
            release.complete(Unit)
            first.await(); second.await()
        }
    }
    @Test fun completedCaptureReplaysAfterRestartAndLostJournalAcknowledgmentWithoutSourceAccess() = runBlocking {
        Fixture().use { f ->
            val scope = serverScope("https://coordinator.test")
            val key = sha256("$scope\nfixture-game".toByteArray())
            val store = DurableFiles(File(f.root, key))
            val source = object : SaveTree {
                override fun list() = listOf(SaveMapping("states/fixture.state.auto", "alias-auto", SaveRole.STATE), SaveMapping("states/fixture.state99", "alias-number-99", SaveRole.STATE), SaveMapping("saves/fixture.srm", "alias-battery-srm", SaveRole.BATTERY))
                override fun read(path: String) = ByteArrayInputStream("immutable-$path".toByteArray())
                override fun replace(path: String, bytes: ByteArray) { error("Original replacement forbidden") }
                override fun remove(path: String) { error("Original removal forbidden") }
            }
            val safety = SaveSafety(store)
            safety.confirmClosed(safety.recordLaunchBaseline(source), true)
            val id = UUID.randomUUID().toString()
            val intent = JSONObject().put("scope", scope).put("sequence", 1).put("capture", id).put("itemId", "fixture-game")
                .put("content", sha256("synthetic-complete-package".toByteArray())).put("platform", "gba").put("next", 0).put("queued", false)
            store.writeVerifiedJson("capture-context-$id.json", intent)
            f.coordinator.replayCaptured()
            assertTrue(f.coordinator.versions("fixture-game").isEmpty()) // No complete capture, nothing queued.
            safety.capture(source, id)
            f.coordinator.replayCaptured()
            assertEquals(3, f.coordinator.versions("fixture-game").size)
            // Simulate loss of the journal checkpoint after durable queue commit.
            store.writeVerifiedJson("capture-context-$id.json", intent)
            val restarted = GameSaveCoordinator(f.context, ProgressSync(f.context, { "https://coordinator.test" }, { null }))
            restarted.replayCaptured()
            val versions = restarted.versions("fixture-game")
            assertEquals(3, versions.size)
            assertTrue(store.verifiedJson("capture-context-$id.json")!!.getBoolean("queued"))
            versions.forEach { assertEquals("unknown", it.getJSONObject("record").getJSONObject("compatibility").getString("coreBuild")) }
            assertEquals(setOf("alias-auto", "alias-number-99", "alias-battery-srm"), versions.map { it.getJSONObject("record").getString("slot") }.toSet())
        }
    }
}
