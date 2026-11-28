package com.sblock.cloudshelf.feature.sync

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.io.IOException
import java.security.KeyStore
import java.security.cert.CertificateFactory
import java.util.UUID
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SyncServerRoundTripTest {
    @Test fun actualPersonalServerTLSAllSlotsLostAckAndProgressBranches() {
        val port = InstrumentationRegistry.getArguments().getString("syncPort")
        assumeTrue("An explicit local test server is required", port != null)
        val context = ApplicationProvider.getApplicationContext<Context>()
        val certFile = File(context.getExternalFilesDir(null), "sync-fixture-server.der")
        val certificate = certFile.inputStream().use { CertificateFactory.getInstance("X.509").generateCertificate(it) }
        val store = KeyStore.getInstance(KeyStore.getDefaultType()).apply { load(null); setCertificateEntry("fixture", certificate) }
        val trust = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm()).apply { init(store) }
        val tls = SSLContext.getInstance("TLS").apply { init(null, trust.trustManagers, null) }
        val origin = "https://127.0.0.1:$port"
        val transport = SyncHttpTransport(origin, "test-only", connection = { url ->
            (url.openConnection() as HttpsURLConnection).apply { sslSocketFactory = tls.socketFactory }
        })
        val root = File(context.noBackupFilesDir, "round-trip-${UUID.randomUUID()}")
        try {
            var outbox = SyncOutbox(root, serverScope(origin))
            val content = sha256("full-cue-and-siblings".toByteArray())
            for (slot in listOf("auto", "manual", "number-1", "number-99")) {
                val bytes = "opaque-state-$slot".toByteArray(); val hash = sha256(bytes)
                val record = JSONObject().put("itemId", "fixture-game").put("kind", "game").put("content", content).put("slot", slot).put("device", "android-a")
                    .put("compatibility", JSONObject().put("platform", "gba").put("disc", "disc-1").put("package", "fixture-package").put("packageVersion", "test")
                        .put("core", "fixture-core").put("coreVersion", "test").put("coreBuild", "unknown").put("architecture", "arm64"))
                    .put("files", JSONArray().put(JSONObject().put("role", "state").put("mapping", "states/game-$slot.state").put("sha256", hash).put("size", bytes.size)))
                outbox.queue(record, mapOf(hash to bytes))
            }
            var lost = false
            val loseFirstAck = object : SyncTransport by transport {
                override fun publish(record: JSONObject): SyncAck {
                    val ack = transport.publish(record)
                    if (!lost) { lost = true; throw IOException("Fixture dropped the response after server commit") }
                    return ack
                }
            }
            assertThrows(IOException::class.java) { outbox.synchronize(loseFirstAck) }
            outbox = SyncOutbox(root, serverScope(origin)); outbox.synchronize(transport)
            for (slot in listOf("auto", "manual", "number-1", "number-99")) {
                val bytes = "opaque-state-$slot".toByteArray()
                assertArrayEquals(bytes, transport.getBlob(sha256(bytes)))
            }
            fun progress(kind: String, locator: JSONObject) = JSONObject().put("itemId", "fixture-$kind").put("content", content)
                .put("kind", kind).put("slot", "progress").put("device", "android-a").put("locator", locator)
            val first = progress("video", JSONObject().put("position", 90).put("duration", 100))
            outbox.queue(first); outbox.synchronize(transport)
            val base = outbox.remoteRecords("fixture-video", "video", content).first().getLong("revision")
            outbox.queue(progress("video", JSONObject().put("position", 10).put("duration", 100))); outbox.synchronize(transport)
            val rival = SyncOutbox(root, sha256("second-device".toByteArray()))
            rival.queue(progress("video", JSONObject().put("position", 80).put("duration", 100)).put("device", "android-b").put("baseRevision", base))
            rival.synchronize(transport); outbox.synchronize(transport)
            assertEquals(ContinueStatus.ATTENTION, outbox.status(first))
            assertEquals(10, outbox.localRecords("fixture-video", "video", content).single().getJSONObject("locator").getInt("position"))
            outbox.queue(progress("comic", JSONObject().put("page", 2).put("fraction", 0.25).put("mode", "PAGE")))
            outbox.queue(progress("notebook", JSONObject().put("page", 4).put("fraction", 0)))
            outbox.queue(progress("audio", JSONObject().put("position", 17).put("duration", 120)))
            outbox.synchronize(transport)
            val newDevice = SyncOutbox(root, sha256("new-device".toByteArray())); newDevice.synchronize(transport)
            assertEquals(2, newDevice.remoteRecords("fixture-comic", "comic", content).single().getJSONObject("record").getJSONObject("locator").getInt("page"))
            assertEquals(4, newDevice.remoteRecords("fixture-notebook", "notebook", content).single().getJSONObject("record").getJSONObject("locator").getInt("page"))
            assertEquals(17, newDevice.remoteRecords("fixture-audio", "audio", content).single().getJSONObject("record").getJSONObject("locator").getInt("position"))
            assertEquals(3, newDevice.remoteRecords("fixture-video", "video", content).size)
            RealSafRestoreAndroidTest.exercise(transport)
            val original = outbox.localRecords("fixture-game", "game", content).single { it.getString("slot") == "auto" }
            val originalOperation = original.getString("operation")
            val originalRevision = outbox.heads(original).single()
            fun branch(bytes: ByteArray) = JSONObject(original.toString()).put("files", JSONArray().put(JSONObject().put("role", "state")
                .put("mapping", "states/game-auto.state").put("sha256", sha256(bytes)).put("size", bytes.size)))
            val rivalBytes = "rival-auto-version".toByteArray()
            rival.queue(branch(rivalBytes).put("device", "android-b").put("baseRevision", originalRevision), mapOf(sha256(rivalBytes) to rivalBytes)); rival.synchronize(transport)
            val localBytes = "local-auto-version".toByteArray()
            outbox.queue(branch(localBytes), mapOf(sha256(localBytes) to localBytes)); outbox.synchronize(transport)
            val reviewed = outbox.heads(original)
            assertEquals(2, reviewed.size)
            assertThrows(IllegalArgumentException::class.java) { outbox.chooseGameVersion("fixture-game", originalOperation, reviewed.take(1), "android-a") }
            outbox.chooseGameVersion("fixture-game", originalOperation, reviewed, "android-a")
            val offline = object : SyncTransport by transport { override fun publish(record: JSONObject): SyncAck { throw IOException("Fixture offline before send") } }
            assertThrows(IOException::class.java) { outbox.synchronize(offline) }
            outbox = SyncOutbox(root, serverScope(origin)); outbox.synchronize(transport)
            assertEquals(1, outbox.heads(original).size)
            assertEquals(4, outbox.gameVersions("fixture-game").count { it.getJSONObject("record").getString("slot") == "auto" })
            assertEquals(originalRevision, outbox.localRecords("fixture-game", "game", content).single { it.getString("slot") == "auto" }.getLong("baseRevision"))
        } finally { root.deleteRecursively() }
    }
}
