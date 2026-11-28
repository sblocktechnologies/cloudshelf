package com.sblock.cloudshelf.feature.sync

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.io.ByteArrayInputStream
import java.io.File
import java.util.UUID
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SaveSafetyAndroidTest {
    @Test fun sixBackgroundOverwritesRetainEveryImmutableGeneration() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val directory = File(context.noBackupFilesDir, "background-save-fixture-${UUID.randomUUID()}")
        val path = "states/Game.state.auto"
        val values = linkedMapOf(path to "initial".toByteArray())
        val tree = object : SaveTree {
            override fun list() = listOf(SaveMapping(path, "auto", SaveRole.STATE))
            override fun read(path: String) = values[path]?.let(::ByteArrayInputStream)
            override fun replace(path: String, bytes: ByteArray) { error("Capture must never replace the source") }
            override fun remove(path: String) { error("Capture must never remove the source") }
        }
        try {
            val engine = SaveSafety(DurableFiles(directory))
            engine.recordLaunchBaseline(tree)
            val expected = (1..6).map { generation ->
                val bytes = "disposable-generation-$generation".toByteArray()
                values[path] = bytes
                val capture = engine.captureBackgrounded(tree)
                assertEquals(1, capture.files.size)
                assertEquals(sha256(bytes), capture.files.single().hash)
                bytes
            }
            assertArrayEquals(expected.last(), values.getValue(path))
            expected.forEach { bytes ->
                assertArrayEquals(bytes, directory.resolve(sha256(bytes)).readBytes())
            }
            assertEquals(6, directory.listFiles().orEmpty().count { it.name.startsWith("capture-") && it.name.endsWith(".json") })
        } finally {
            directory.deleteRecursively()
        }
    }

    @Test fun appPrivateJournalSurvivesEngineRestartAndPreservesBattery() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val directory = File(context.noBackupFilesDir, "save-fixture-${UUID.randomUUID()}")
        val values = linkedMapOf("states/Game.state.auto" to "state".toByteArray(), "saves/Game.srm" to "battery".toByteArray())
        val tree = object : SaveTree {
            var partial = false
            override fun list() = listOf(SaveMapping("states/Game.state.auto", "auto", SaveRole.STATE), SaveMapping("saves/Game.srm", "battery", SaveRole.BATTERY))
            override fun read(path: String) = values[path]?.let(::ByteArrayInputStream)
            override fun replace(path: String, bytes: ByteArray) { values[path] = if (partial) "partial".toByteArray() else bytes; check(!partial) }
            override fun remove(path: String) { error("No fixture deletion is expected") }
        }
        try {
            var engine = SaveSafety(DurableFiles(directory))
            val token = engine.recordLaunchBaseline(tree); engine.confirmClosed(token, true)
            val capture = engine.capture(tree).files.filter { it.mapping.role == SaveRole.STATE }
            values["states/Game.state.auto"] = "new local".toByteArray()
            val baseline = engine.hashes(tree); tree.partial = true
            assertThrows(IllegalStateException::class.java) { engine.restore(tree, capture, baseline, true) }
            engine = SaveSafety(DurableFiles(directory)); assertTrue(engine.launchBlocked())
            tree.partial = false; engine.recover(tree, engine.hashes(tree)); assertEquals(baseline, engine.hashes(tree))
            engine.restore(tree, capture, baseline, true)
            assertFalse(engine.launchBlocked()); assertEquals("state", String(values.getValue("states/Game.state.auto")))
            assertEquals("battery", String(values.getValue("saves/Game.srm")))
        } finally {
            // Only this test's UUID-named app-private fixture is removed.
            directory.deleteRecursively()
        }
    }
}
