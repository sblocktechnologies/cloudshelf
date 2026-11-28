package com.sblock.cloudshelf.feature.sync

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import android.view.accessibility.AccessibilityNodeInfo
import androidx.documentfile.provider.DocumentFile
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.DisposableSavePickerActivity
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.UUID

@RunWith(AndroidJUnit4::class)
class RealSafRestoreAndroidTest {
    @Test fun realProviderCaptureMappedRestoreInterruptionRecoveryAndUndo() { exercise(null) }

    companion object {
        /** The TLS fixture invokes this same provider path with its real Go transport.
         * Bytes and compatibility here are synthetic, not playable state evidence. */
        internal fun exercise(transport: SyncTransport?) {
            val context = ApplicationProvider.getApplicationContext<Context>()
            val name = "CloudShelfSaveFixture-${UUID.randomUUID()}"
            val privateRoot = File(context.noBackupFilesDir, name)
            val grants = mutableListOf<Uri>()
            var folder: DocumentFile? = null
            ActivityScenario.launch(DisposableSavePickerActivity::class.java).use { scenario ->
                try {
                    val rootUri = pick(scenario, name, DocumentsContract.buildDocumentUri("com.android.externalstorage.documents", "primary:"), create = true)
                    grants += rootUri
                    folder = DocumentFile.fromTreeUri(context, rootUri)!!
                    assertEquals(name, folder!!.name)
                    fun child(label: String): Uri {
                        val document = folder!!.createDirectory(label)!!
                        val initial = DocumentsContract.buildDocumentUri(document.uri.authority!!, DocumentsContract.getDocumentId(document.uri))
                        return pick(scenario, name, initial, false).also { grants += it }
                    }
                    val states = child("states"); val saves = child("saves")
                    fun write(uri: Uri, filename: String, bytes: ByteArray) {
                        val root = DocumentFile.fromTreeUri(context, uri)!!
                        val document = root.findFile(filename) ?: root.createFile("application/octet-stream", filename)!!
                        context.contentResolver.openOutputStream(document.uri, "wt")!!.use { it.write(bytes) }
                    }
                    val originals = linkedMapOf(
                        "states/Fixture.state.auto" to ByteArray(180000) { (it % 127).toByte() },
                        "states/Fixture.state" to "manual".toByteArray(),
                        "states/Fixture.state1" to "number-one".toByteArray(),
                        "states/Fixture.state99" to "number-ninety-nine".toByteArray(),
                        "states/Fixture.state.auto.png" to "opaque-preview-fixture".toByteArray(),
                        "saves/Fixture.srm" to "battery-original".toByteArray(),
                        "saves/Fixture.rtc" to "rtc-original".toByteArray(),
                        "saves/Fixture.mcr" to "card-original".toByteArray())
                    originals.forEach { (path, bytes) -> write(if (path.startsWith("states/")) states else saves, path.substringAfter('/'), bytes) }
                    val card = SaveMapping("saves/Fixture.mcr", "memory-card", SaveRole.MEMORY_CARD)
                    val source = SafSaveTree(context, states, saves, "Fixture", listOf(card))
                    val captureStore = DurableFiles(File(privateRoot, "captures"))
                    val safety = SaveSafety(captureStore)
                    safety.confirmClosed(safety.recordLaunchBaseline(source), true)
                    val first = safety.capture(source)
                    assertEquals(8, first.files.size); assertEquals(7, first.files.map { it.mapping.slot }.distinct().size)
                    val identity = RestoreIdentity(sha256("disposable-full-package".toByteArray()), SaveCompatibility("gba", "fixture-disc", "synthetic-only", "fixture-apk", "fixture-core", "fixture-version", "fixture-build", "x86_64"))
                    val outbox = SyncOutbox(File(privateRoot, "sender"), sha256("fixture-server".toByteArray()))
                    fun queue(capture: SaveCapture) {
                        capture.files.groupBy { it.mapping.slot }.forEach { (slot, files) ->
                            val refs = JSONArray(); val blobs = linkedMapOf<String, ByteArray>()
                            files.forEach { f ->
                                refs.put(JSONObject().put("mapping", f.mapping.path).put("role", f.mapping.role.wire).put("sha256", f.hash).put("size", f.size).put("stateSha256", f.stateHash))
                                blobs[f.hash] = captureStore.file(f.hash).readBytes()
                            }
                            outbox.queue(identity.json().put("kind", "game").put("itemId", "saf-fixture-game").put("device", "fixture-sender").put("slot", slot).put("files", refs), blobs)
                        }
                    }
                    queue(first)
                    safety.recordLaunchBaseline(source)
                    val changed = ByteArray(180001) { (it % 113).toByte() }
                    write(states, "Fixture.state.auto", changed)
                    val second = safety.captureBackgrounded(source); queue(second)
                    assertFalse("An unchanged old preview must not be attached to a changed state", second.files.any { it.mapping.role == SaveRole.THUMBNAIL })
                    assertEquals(8, outbox.gameVersions("saf-fixture-game").size)
                    val destinationStore = DurableFiles(File(privateRoot, "destination"))
                    val latest = if (transport != null) {
                        outbox.synchronize(transport)
                        val receiver = SyncOutbox(File(privateRoot, "receiver"), sha256("new-device".toByteArray()))
                        receiver.synchronize(transport)
                        assertEquals(8, receiver.gameVersions("saf-fixture-game").size)
                        val versions = receiver.gameVersions("saf-fixture-game").map { GameSaveVersion(it.getJSONObject("record")) }
                        versions.flatMap { it.files }.forEach { f ->
                            val bytes = transport.getBlob(f.hash); assertEquals(f.size, bytes.size.toLong()); assertEquals(f.hash, sha256(bytes))
                            receiver.retainDownloadedBlob(f.hash, bytes); destinationStore.write(f.hash, bytes)
                        }
                        versions.single { it.record.getString("slot") == "auto" && it.files.first().hash == sha256(changed) }
                    } else {
                        outbox.gameVersions("saf-fixture-game").forEach { row -> GameSaveVersion(row.getJSONObject("record")).files.forEach { f -> destinationStore.write(f.hash, captureStore.file(f.hash).readBytes()) } }
                        GameSaveVersion(outbox.gameVersions("saf-fixture-game").single { it.getJSONObject("record").getString("slot") == "auto" && it.getJSONObject("record").getJSONArray("files").getJSONObject(0).getString("sha256") == sha256(changed) }.getJSONObject("record"))
                    }
                    write(states, "Target.state.auto", "target-before".toByteArray())
                    write(saves, "Target.srm", "target-battery".toByteArray())
                    val target = SaveMapping("states/Target.state.auto", "auto", SaveRole.STATE)
                    var checks = 0; var interrupt = false
                    val destination = SafSaveTree(context, states, saves, "Target", listOf(target)) {
                        checks++; if (interrupt && checks == 7) error("Injected focus loss after one actual 64 KiB provider write")
                    }
                    val targetSafety = SaveSafety(destinationStore)
                    targetSafety.confirmClosed(targetSafety.recordLaunchBaseline(destination), true)
                    val selected = latest.select("states/Fixture.state.auto", target, false)
                    val global = DurableFiles(File(privateRoot, "global")); val key = sha256("fixture-binding".toByteArray())
                    fun transaction() = GameRestoreTransaction(global, destinationStore, key)
                    val review = transaction().prepare(destination, selected, identity, identity)
                    interrupt = true; checks = 0
                    assertThrows(IllegalStateException::class.java) { transaction().apply(review, destination, identity) }
                    assertEquals(65536, destination.read(target.path)!!.verifiedBytes(1L shl 20).size)
                    assertNotNull(GameRestoreTransaction.pending(global)); assertTrue(targetSafety.launchBlocked())
                    val partial = targetSafety.hashes(destination).getValue(target.path)
                    interrupt = false
                    transaction().recover(destination, targetSafety.hashes(destination), true)
                    assertEquals("target-before", String(destination.read(target.path)!!.verifiedBytes(100)))
                    assertTrue(destinationStore.exists(partial)); assertNull(GameRestoreTransaction.pending(global))
                    val next = transaction().prepare(destination, selected, identity, identity)
                    transaction().apply(next, destination, identity)
                    assertArrayEquals(changed, destination.read(target.path)!!.verifiedBytes(1L shl 20))
                    write(saves, "Target.srm", "newer-battery".toByteArray())
                    transaction().recover(destination, targetSafety.hashes(destination), true)
                    assertEquals("target-before", String(destination.read(target.path)!!.verifiedBytes(100)))
                    assertEquals("newer-battery", String(destination.read("saves/Target.srm")!!.verifiedBytes(100)))
                    assertTrue(destinationStore.exists(sha256("newer-battery".toByteArray())))
                    // Missing numbered target is created only from an explicit mapping and removed by undo.
                    val numbered = SaveMapping("states/Target.state99", "number-99", SaveRole.STATE)
                    val extended = SafSaveTree(context, states, saves, "Target", listOf(target, numbered), beforeWrite = {})
                    val newFiles = latest.select("states/Fixture.state.auto", numbered, false)
                    val createReview = transaction().prepare(extended, newFiles, identity, identity)
                    transaction().apply(createReview, extended, identity)
                    assertArrayEquals(changed, extended.read(numbered.path)!!.verifiedBytes(1L shl 20))
                    transaction().recover(extended, targetSafety.hashes(extended), true)
                    assertNull(extended.read(numbered.path))
                    // R1: A/card, B/state, undo B, C/state, restart, undo C, undo A.
                    // Use separate journals and disposable provider files, not original saves.
                    write(states, "Chain.state.auto", "original-state".toByteArray())
                    write(saves, "Chain.mcr", "original-card".toByteArray())
                    val chainCard = SaveMapping("saves/Chain.mcr", "memory-card", SaveRole.MEMORY_CARD)
                    val chainState = SaveMapping("states/Chain.state.auto", "auto", SaveRole.STATE)
                    var chainWriteChecks = 0
                    val chainTree = SafSaveTree(context, states, saves, "Chain", listOf(chainCard, chainState)) { chainWriteChecks++ }
                    val chainStore = DurableFiles(File(privateRoot, "chain"))
                    val chainGlobal = DurableFiles(File(privateRoot, "chain-global"))
                    val chainSafety = SaveSafety(chainStore)
                    chainSafety.confirmClosed(chainSafety.recordLaunchBaseline(chainTree), true)
                    fun chainTransaction() = GameRestoreTransaction(chainGlobal, chainStore, key)
                    fun chainRestore(mapping: SaveMapping, value: String) {
                        val bytes = value.toByteArray(); chainStore.write(sha256(bytes), bytes)
                        val id = chainTransaction().prepare(chainTree, listOf(CapturedFile(mapping, sha256(bytes), bytes.size.toLong())), identity, identity)
                        chainTransaction().apply(id, chainTree, identity)
                    }
                    chainRestore(chainCard, "restored-card-A")
                    chainRestore(chainState, "restored-state-B")
                    chainTransaction().recover(chainTree, chainSafety.hashes(chainTree), true)
                    assertEquals(listOf(chainCard), chainTransaction().protectedTargets())
                    assertEquals("original-state", String(chainTree.read(chainState.path)!!.verifiedBytes(100)))
                    chainRestore(chainState, "restored-state-C")
                    assertEquals("restored-state-C", String(chainTree.read(chainState.path)!!.verifiedBytes(100)))
                    assertEquals(setOf(chainCard, chainState), chainTransaction().protectedTargets().toSet())
                    assertEquals(identity, chainTransaction().protectedIdentity())
                    chainTransaction().recover(chainTree, chainSafety.hashes(chainTree), true)
                    assertEquals(listOf(chainCard), chainTransaction().protectedTargets())
                    assertEquals("restored-card-A", String(chainTree.read(chainCard.path)!!.verifiedBytes(100)))
                    assertEquals("original-state", String(chainTree.read(chainState.path)!!.verifiedBytes(100)))
                    chainTransaction().recover(chainTree, chainSafety.hashes(chainTree), true)
                    assertTrue(chainTransaction().protectedTargets().isEmpty())
                    assertEquals("original-card", String(chainTree.read(chainCard.path)!!.verifiedBytes(100)))
                    assertEquals("original-state", String(chainTree.read(chainState.path)!!.verifiedBytes(100)))
                    assertNull(GameRestoreTransaction.pending(chainGlobal))
                    assertTrue("Disposable fixture explicitly authorizes each provider write", chainWriteChecks > 0)
                    println("REAL_SAF_R1: A / B / undo B / C / restart / undo C / undo A; original disposable card and state restored")
                    // Creation ownership failures use separate disposable journals.
                    // No inferred ownership may remove a provider or external file.
                    for (mode in listOf("refused", "lost-ack", "after-ack", "external-replacement", "renamed")) {
                        val basename = "Ownership-${mode.replace("-", "")}"
                        val mapping = SaveMapping("states/$basename.state99", "number-99", SaveRole.STATE)
                        val ownedStore = DurableFiles(File(privateRoot, mode))
                        ownedStore.write(sha256(changed), changed)
                        var refuse = mode == "refused"
                        var boundary = 0
                        val adapter = SafSaveTree(context, states, saves, basename, listOf(mapping)) {
                            check(!refuse) { "Refused before provider creation" }
                            boundary++
                            // The provider must rename its create when another writer wins this race.
                            if (mode == "renamed" && boundary == 2) write(states, "$basename.state99", "external-race".toByteArray())
                        }
                        val wrapped = object : SaveTree by adapter {
                            override fun replaceWithCreationEvidence(path: String, bytes: ByteArray, expected: String?, created: (JSONObject) -> Unit) {
                                adapter.replaceWithCreationEvidence(path, bytes, expected) { receipt ->
                                    check(mode != "lost-ack") { "Interrupted before durable creation acknowledgment" }
                                    created(receipt)
                                    check(mode != "after-ack") { "Interrupted after durable creation acknowledgment" }
                                }
                            }
                        }
                        val ownership = SaveSafety(ownedStore)
                        ownership.confirmClosed(ownership.recordLaunchBaseline(wrapped), true)
                        val chosen = listOf(CapturedFile(mapping, sha256(changed), changed.size.toLong()))
                        if (mode == "external-replacement") ownership.restore(wrapped, chosen, emptyMap(), true)
                        else assertThrows(IllegalStateException::class.java) { ownership.restore(wrapped, chosen, emptyMap(), true) }
                        refuse = false
                        val stateRoot = DocumentFile.fromTreeUri(context, states)!!
                        if (mode == "external-replacement") {
                            // Retain the created inode under a separate basename, then create a new object at its old URI.
                            assertTrue(stateRoot.findFile("$basename.state99")!!.renameTo("Retained-$basename.state99"))
                        }
                        if (mode in listOf("refused", "external-replacement")) write(states, "$basename.state99", "external-save".toByteArray())
                        val sourceBefore = stateRoot.listFiles().filter { it.isFile }.associate { document ->
                            document.name!! to context.contentResolver.openInputStream(document.uri)!!.verifiedBytes(1L shl 20)
                        }
                        val restarted = SaveSafety(ownedStore)
                        if (mode == "after-ack") {
                            restarted.recover(wrapped, restarted.hashes(wrapped), true)
                            assertNull(adapter.read(mapping.path))
                            assertFalse(restarted.launchBlocked())
                        } else {
                            // Renamed files are deliberately unmapped, so even the recovery hash review can refuse.
                            assertThrows(IllegalStateException::class.java) { restarted.recover(wrapped, restarted.hashes(wrapped), true) }
                            assertTrue(restarted.launchBlocked())
                            sourceBefore.forEach { (filename, bytes) ->
                                assertArrayEquals(bytes, context.contentResolver.openInputStream(stateRoot.findFile(filename)!!.uri)!!.verifiedBytes(1L shl 20))
                            }
                        }
                        println("REAL_SAF_OWNERSHIP: $mode preserved uncertain objects or removed only the acknowledged created object")
                    }
                    // Revocation fails closed, and none of the source slots were replaced by restore.
                    grants.distinct().forEach { context.contentResolver.releasePersistableUriPermission(it, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION) }
                    assertThrows(IllegalStateException::class.java) { destination.list() }
                    val regrantedStates = pick(scenario, name, DocumentsContract.buildDocumentUri(states.authority!!, DocumentsContract.getTreeDocumentId(states)), false)
                    val regrantedSaves = pick(scenario, name, DocumentsContract.buildDocumentUri(saves.authority!!, DocumentsContract.getTreeDocumentId(saves)), false)
                    grants += regrantedStates; grants += regrantedSaves
                    assertEquals(states, regrantedStates); assertEquals(saves, regrantedSaves)
                    originals.forEach { (path, bytes) -> assertArrayEquals(if (path.endsWith(".state.auto")) changed else bytes, source.read(path)!!.verifiedBytes(1L shl 20)) }
                    println("REAL_SAF_ACCEPTANCE: 7 slots, 8 versions, verified bytes, partial-write recovery, undo, explicit creation/removal, revoked grant; source fixtures preserved; TLS=${transport != null}")
                } finally {
                    folder?.let { check(it.name == name); check(it.delete()) { "Disposable provider fixture cleanup failed: $name" } }
                    grants.distinct().forEach { runCatching { context.contentResolver.releasePersistableUriPermission(it, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION) } }
                    privateRoot.deleteRecursively()
                }
            }
        }

        private fun pick(scenario: ActivityScenario<DisposableSavePickerActivity>, name: String, initial: Uri, create: Boolean): Uri {
            val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
            automation.serviceInfo = automation.serviceInfo.apply { flags = flags or AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS }
            scenario.onActivity { it.choose(name, initial) }
            var made = !create; var requested = false; var entered = false; var last = ""
            val deadline = System.currentTimeMillis() + 20000
            while (System.currentTimeMillis() < deadline) {
                val nodes = mutableListOf<AccessibilityNodeInfo>()
                fun visit(n: AccessibilityNodeInfo?) { if (n == null) return; nodes += n; for (i in 0 until n.childCount) visit(n.getChild(i)) }
                visit(automation.rootInActiveWindow)
                last = nodes.joinToString(" | ") { "${it.text}:${it.contentDescription}:${it.viewIdResourceName}" }
                fun click(node: AccessibilityNodeInfo) { var n = node; while (!n.isClickable) n = n.parent ?: break; n.performAction(AccessibilityNodeInfo.ACTION_CLICK) }
                val editor = nodes.firstOrNull { it.isEditable }
                if (!made && editor != null) {
                    if (!entered) { editor.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, name) }); entered = true }
                    else nodes.firstOrNull { it.isEnabled && it.text?.toString()?.uppercase() in setOf("OK", "CREATE") }?.let { click(it); made = true }
                } else if (!made) {
                    val newFolder = nodes.firstOrNull { it.isEnabled && (it.text?.toString()?.equals("New folder", true) == true || it.contentDescription?.toString()?.equals("New folder", true) == true || it.viewIdResourceName?.endsWith("menu_create_dir") == true) }
                    if (newFolder != null) click(newFolder)
                    else if (!requested) nodes.firstOrNull { it.contentDescription?.toString() == "More options" }?.let { click(it); requested = true }
                } else nodes.firstOrNull { it.isEnabled && it.text?.toString()?.uppercase() in setOf("SELECT", "USE THIS FOLDER", "ALLOW") }?.let(::click)
                var selected: Uri? = null
                scenario.onActivity { it.failure?.let { error(it) }; selected = it.selected }
                if (selected != null) return selected!!
                Thread.sleep(250)
            }
            error("Fixture folder picker did not finish: $last")
        }
    }
}
