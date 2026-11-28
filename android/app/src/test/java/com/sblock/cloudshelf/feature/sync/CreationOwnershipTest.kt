package com.sblock.cloudshelf.feature.sync

import java.io.ByteArrayInputStream
import java.nio.file.Files
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class CreationOwnershipTest {
    private class Tree(val mode: String) : SaveTree {
        val mapping = SaveMapping("states/game.state99", "number-99", SaveRole.STATE)
        val data = linkedMapOf<String, ByteArray>()
        var identity = "created-object"
        override fun allowedMappings() = listOf(mapping)
        override fun list() = allowedMappings().filter { it.path in data }
        override fun read(path: String) = data[path]?.let(::ByteArrayInputStream)
        override fun replace(path: String, bytes: ByteArray) { error("Use creation evidence") }
        override fun replaceWithCreationEvidence(path: String, bytes: ByteArray, expected: String?, created: (JSONObject) -> Unit) {
            check(expected == null)
            check(mode != "refused")
            val name = if (mode == "renamed") "game (1).state99" else path.substringAfter('/')
            data["states/$name"] = byteArrayOf()
            check(mode != "lost-ack") { "Interrupted after provider creation, before durable receipt" }
            created(JSONObject().put("path", path).put("name", name).put("object", identity))
            check(mode != "partial" && mode != "renamed") { "Interrupted after durable creation receipt" }
            data[path] = bytes
        }
        override fun removeCreated(path: String, evidence: JSONObject, expected: String) {
            check(evidence.getString("object") == identity) { "External replacement is not the created object" }
            check(sha256(data.getValue(path)) == expected)
            data.remove(path)
        }
        override fun remove(path: String) { error("Unverified deletion forbidden") }
    }
    private fun scenario(mode: String, external: Boolean = false, unresolved: Boolean) {
        val root = Files.createTempDirectory("creation-ownership").toFile()
        try {
            val store = DurableFiles(root); val tree = Tree(mode); val engine = SaveSafety(store)
            engine.confirmClosed(engine.recordLaunchBaseline(tree), true)
            val bytes = "restored".toByteArray(); store.write(sha256(bytes), bytes)
            val selected = listOf(CapturedFile(tree.mapping, sha256(bytes), bytes.size.toLong()))
            if (mode == "complete") engine.restore(tree, selected, emptyMap(), true)
            else assertThrows(IllegalStateException::class.java) { engine.restore(tree, selected, emptyMap(), true) }
            if (external) { tree.identity = "external-object"; tree.data[tree.mapping.path] = "external-save".toByteArray() }
            val before = tree.data.mapValues { it.value.copyOf() }
            val restarted = SaveSafety(DurableFiles(root))
            if (unresolved) {
                assertThrows(IllegalStateException::class.java) { restarted.recover(tree, restarted.hashes(tree), true) }
                assertTrue(restarted.launchBlocked())
                assertEquals(before.keys, tree.data.keys)
                before.forEach { (path, value) -> assertArrayEquals(value, tree.data[path]) }
                if (external) assertTrue(store.file(sha256("external-save".toByteArray())).exists())
            } else {
                restarted.recover(tree, restarted.hashes(tree), true)
                assertFalse(restarted.launchBlocked()); assertTrue(tree.data.isEmpty())
            }
        } finally { root.deleteRecursively() }
    }
    @Test fun refusalBeforeCreationCannotAuthorizeExternalDeletion() = scenario("refused", external = true, unresolved = true)
    @Test fun lostCreationAcknowledgmentPreservesUncertainTarget() = scenario("lost-ack", unresolved = true)
    @Test fun lostAcknowledgmentThenExternalCreationRemainsUnresolved() = scenario("lost-ack", external = true, unresolved = true)
    @Test fun renamedProviderObjectIsPreservedAndRecoveryStaysVisible() = scenario("renamed", unresolved = true)
    @Test fun acknowledgedPartialCreationCanBeRemovedAfterRestart() = scenario("partial", unresolved = false)
    @Test fun completedCreationCanBeUndone() = scenario("complete", unresolved = false)
    @Test fun externalReplacementEvenAfterAcknowledgedCreationIsPreserved() = scenario("complete", external = true, unresolved = true)
}
