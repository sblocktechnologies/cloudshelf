package com.sblock.cloudshelf.feature.sync

import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class SyncOutboxTest {
    private fun record(position: Int) = JSONObject().put("itemId", "video").put("content", sha256("edition".toByteArray())).put("kind", "video").put("slot", "progress").put("device", "device").put("locator", JSONObject().put("position", position).put("duration", 100))
    private class Server : SyncTransport {
        val writes = linkedMapOf<String, String>()
        var loseAck = false
        var onPublish: (() -> Unit)? = null
        override fun publish(record: JSONObject): SyncAck {
            val op = record.getString("operation"); val body = record.toString()
            val existing = writes[op]; if (existing != null) check(existing == body) else writes[op] = body
            onPublish?.invoke()
            if (loseAck) throw IOException("Lost acknowledgment")
            val revision = writes.keys.indexOf(op) + 1L
            return SyncAck(revision, listOf(revision), false, "server-time")
        }
        override fun putBlob(hash: String, bytes: ByteArray) { check(hash == sha256(bytes)) }
        override fun records(after: Long) = JSONArray().apply {
            writes.values.forEachIndexed { index, manifest ->
                val revision = index + 1L
                if (revision > after) put(JSONObject().put("revision", revision).put("heads", JSONArray().put(revision))
                    .put("needsAttention", false).put("created", "server-time").put("manifest", manifest)
                    .put("manifestSha256", sha256(manifest.toByteArray())))
            }
        }
        override fun getBlob(hash: String) = byteArrayOf()
    }
    @Test fun offlineRestartLostAckAndBackwardSeek() {
        val root = Files.createTempDirectory("sync-outbox").toFile(); val scope = serverScope("https://example.test"); val server = Server()
        var outbox = SyncOutbox(root, scope); outbox.queue(record(90)); server.loseAck = true
        try { outbox.synchronize(server); fail() } catch (_: IOException) {}
        assertEquals(ContinueStatus.QUEUED, outbox.status(record(90)))
        outbox = SyncOutbox(root, scope); outbox.queue(record(10)); server.loseAck = false; outbox.synchronize(server)
        assertEquals(2, server.writes.size)
        val values = server.writes.values.map(::JSONObject)
        assertEquals(0, values[0].getLong("baseRevision")); assertEquals(1, values[1].getLong("baseRevision"))
        assertEquals(10, values[1].getJSONObject("locator").getInt("position")); assertEquals(ContinueStatus.SYNCED, outbox.status(record(10)))
        assertEquals(ContinueStatus.LOCAL, SyncOutbox(root, serverScope("https://other.test")).status(record(10)))
    }
    @Test fun lateAckDoesNotClearNewGenerationOrBlockLocalSave() {
        val root = Files.createTempDirectory("sync-outbox").toFile(); val outbox = SyncOutbox(root, serverScope("https://example.test")); val server = Server()
        outbox.queue(record(90)); val entered = CountDownLatch(1); val release = CountDownLatch(1)
        server.onPublish = { entered.countDown(); check(release.await(5, TimeUnit.SECONDS)) }
        val thread = Thread { outbox.synchronize(server) }; thread.start(); assertTrue(entered.await(5, TimeUnit.SECONDS))
        outbox.queue(record(10)); release.countDown(); thread.join(5000); assertFalse(thread.isAlive)
        assertEquals(ContinueStatus.QUEUED, outbox.status(record(10)))
        server.onPublish = null; outbox.synchronize(server); assertEquals(ContinueStatus.SYNCED, outbox.status(record(10)))
    }
    @Test fun quotaDoesNotDiscardPriorOperations() {
        val root = Files.createTempDirectory("sync-outbox").toFile(); val scope = serverScope("https://example.test"); val outbox = SyncOutbox(root, scope, maxRecords = 1)
        outbox.queue(record(90)); try { outbox.queue(record(10)); fail() } catch (_: IllegalStateException) {}
        val server = Server(); SyncOutbox(root, scope).synchronize(server); assertEquals(1, server.writes.size)
        assertEquals(90, JSONObject(server.writes.values.single()).getJSONObject("locator").getInt("position"))
    }
    @Test fun newDeviceAdoptsLatestCloudProgressButKeepsUnsentLocalProgress() {
        val scope = serverScope("https://example.test")
        val server = Server()
        val first = SyncOutbox(Files.createTempDirectory("sync-first").toFile(), scope)
        first.queue(record(63))
        first.synchronize(server)

        val second = SyncOutbox(Files.createTempDirectory("sync-second").toFile(), scope)
        second.synchronize(server)
        val restored = second.resolvedProgress("video", "video", sha256("edition".toByteArray()))!!
        assertEquals(63, restored.getJSONObject("locator").getInt("position"))
        assertEquals(63, second.localRecords("video", "video", sha256("edition".toByteArray())).single().getJSONObject("locator").getInt("position"))

        second.queue(record(12))
        assertEquals(12, second.resolvedProgress("video", "video", sha256("edition".toByteArray()))!!.getJSONObject("locator").getInt("position"))
    }

    /** Tracks heads the way the real server does: a record replaces its base and whatever it resolves. Pages like it too. */
    private class ForkingServer(private val pageSize: Int = 100) : SyncTransport {
        val rows = mutableListOf<String>()
        val heads = sortedSetOf<Long>()
        override fun publish(record: JSONObject): SyncAck {
            val body = record.toString()
            val known = rows.indexOfFirst { JSONObject(it).getString("operation") == record.getString("operation") }
            if (known >= 0) { check(rows[known] == body); return SyncAck(known + 1L, heads.toList(), heads.size > 1, "server-time") }
            rows += body; val revision = rows.size.toLong()
            heads.remove(record.optLong("baseRevision"))
            record.optJSONArray("resolves")?.let { a -> (0 until a.length()).forEach { heads.remove(a.getLong(it)) } }
            heads += revision
            return SyncAck(revision, heads.toList(), heads.size > 1, "server-time")
        }
        override fun putBlob(hash: String, bytes: ByteArray) { check(hash == sha256(bytes)) }
        override fun records(after: Long) = JSONArray().apply {
            rows.withIndex().filter { it.index + 1L > after }.take(pageSize).forEach { (index, manifest) ->
                put(JSONObject().put("revision", index + 1L).put("heads", JSONArray(heads.toList())).put("needsAttention", heads.size > 1)
                    .put("created", "server-time").put("manifest", manifest).put("manifestSha256", sha256(manifest.toByteArray())))
            }
        }
        override fun getBlob(hash: String) = byteArrayOf()
    }
    private fun position(outbox: SyncOutbox) = outbox.resolvedProgress("video", "video", sha256("edition".toByteArray()))!!.getJSONObject("locator").getInt("position")
    @Test fun aForkedPlaceHealsToTheNewestOneOnEveryDevice() {
        val scope = serverScope("https://example.test"); val server = ForkingServer()
        val first = SyncOutbox(Files.createTempDirectory("sync-fork-first").toFile(), scope)
        first.queue(record(63)); first.synchronize(server)
        // A second device saves before it has downloaded anything, so its record has no base and the stream forks.
        val second = SyncOutbox(Files.createTempDirectory("sync-fork-second").toFile(), scope)
        second.queue(record(5)); second.synchronize(server)
        assertEquals(2, server.heads.size)
        first.synchronize(server)
        // The older head gives way, though it is still a head; the newer one stays put.
        assertEquals(5, position(first)); assertEquals(5, position(second))
        first.synchronize(server); second.synchronize(server)
        assertEquals(1, server.heads.size)
        assertEquals(5, position(first)); assertEquals(5, position(second))
        second.synchronize(server)
        assertEquals(1, server.heads.size); assertEquals(ContinueStatus.SYNCED, second.status(record(5)))
        // A device that keeps saving on its own chain forks the stream again; the newest place still wins.
        first.queue(record(70)); first.synchronize(server); second.synchronize(server)
        assertEquals(2, server.heads.size)
        assertEquals(70, position(second)); assertEquals(70, position(first))
        second.synchronize(server)
        assertEquals(1, server.heads.size)
    }
    @Test fun anOpenReaderCanAskForANewerPlaceWithoutMoving() {
        val scope = serverScope("https://example.test"); val server = ForkingServer(); val edition = sha256("edition".toByteArray())
        val first = SyncOutbox(Files.createTempDirectory("sync-newer-first").toFile(), scope)
        val second = SyncOutbox(Files.createTempDirectory("sync-newer-second").toFile(), scope)
        first.queue(record(10)); first.synchronize(server); second.synchronize(server)
        assertEquals(10, position(second)); second.synchronize(server); first.synchronize(server)
        assertNull(second.newerProgress("video", "video", edition))
        // The second device's adoption is a newer record for the first, at the same place: the reader compares places.
        assertEquals(10, first.newerProgress("video", "video", edition)!!.getJSONObject("locator").getInt("position"))
        first.queue(record(40)); first.synchronize(server); second.synchronize(server)
        assertEquals(40, second.newerProgress("video", "video", edition)!!.getJSONObject("locator").getInt("position"))
        // Asking queued nothing and moved nothing.
        assertEquals(10, second.localRecords("video", "video", edition).single().getJSONObject("locator").getInt("position"))
        assertNull(first.newerProgress("video", "video", edition))
        // A save not uploaded yet keeps this device where it is.
        second.queue(record(12)); assertNull(second.newerProgress("video", "video", edition))
    }
    @Test fun aFirstDownloadKeepsOnlyReadablePlacesAndMarksItselfCaughtUp() {
        val scope = serverScope("https://example.test"); val server = ForkingServer(pageSize = 20)
        val first = SyncOutbox(Files.createTempDirectory("sync-history-first").toFile(), scope)
        for (position in 1..65) { first.queue(record(position)); first.synchronize(server) }
        val root = Files.createTempDirectory("sync-history-second").toFile()
        val second = SyncOutbox(root, scope)
        assertFalse(second.caughtUp())
        second.synchronize(server)
        assertTrue(second.caughtUp())
        // Four pages of superseded places, one stream: only its head is on disk.
        assertEquals(1, journal(root, "remote-"))
        assertEquals(65, position(second))
        assertTrue(SyncOutbox(root, scope).caughtUp())
    }

    @Test fun anOfflineRunOfPlacesUploadsAsItsLastOne() {
        val root = Files.createTempDirectory("sync-run").toFile(); val server = ForkingServer()
        val tablet = SyncOutbox(root, serverScope("https://example.test"))
        tablet.queue(record(1)); tablet.synchronize(server)
        for (position in 2..60) tablet.queue(record(position))
        tablet.synchronize(server)
        // One request for 59 page turns, built on the place the first of them followed.
        assertEquals(2, server.rows.size)
        val sent = JSONObject(server.rows.last())
        assertEquals(60, sent.getJSONObject("locator").getInt("position")); assertEquals(1, sent.getLong("baseRevision"))
        assertEquals(listOf(2L), server.heads.toList())
        assertEquals(ContinueStatus.SYNCED, tablet.status(record(60))); assertEquals(1, journal(root, "op-"))
        // A place adopted from another device names its base and is sent whole, then the run after it.
        val phone = SyncOutbox(Files.createTempDirectory("sync-run-phone").toFile(), serverScope("https://example.test"))
        phone.synchronize(server); phone.queue(record(70)); phone.synchronize(server)
        tablet.synchronize(server); assertEquals(70, position(tablet))
        for (position in 71..75) tablet.queue(record(position))
        tablet.synchronize(server)
        assertEquals(listOf(70, 75), server.rows.takeLast(2).map { JSONObject(it).getJSONObject("locator").getInt("position") })
        assertEquals(1, server.heads.size)
        // A save whose acknowledgment was lost may be on the server, so it is sent again as it was.
        tablet.queue(record(80)); val lossy = Server().apply { loseAck = true }
        try { tablet.synchronize(lossy); fail() } catch (_: IOException) {}
        tablet.queue(record(81)); tablet.queue(record(82)); tablet.synchronize(server)
        assertEquals(listOf(80, 82), server.rows.takeLast(2).map { JSONObject(it).getJSONObject("locator").getInt("position") })
        assertEquals(1, server.heads.size); assertEquals(82, position(tablet))
    }
    @Test fun aQueueWaitingToUploadDoesNotHideAnotherDevicesPlace() {
        val scope = serverScope("https://example.test"); val server = ForkingServer()
        val phone = SyncOutbox(Files.createTempDirectory("sync-pull-phone").toFile(), scope)
        phone.queue(record(40)); phone.synchronize(server)
        // The tablet has its own unsent place in another book when it first hears of this one.
        val tablet = SyncOutbox(Files.createTempDirectory("sync-pull-tablet").toFile(), scope)
        tablet.queue(record(5).put("itemId", "other"))
        var seen: Int? = null
        val watching = object : SyncTransport by server {
            override fun publish(record: JSONObject): SyncAck { seen = tablet.newerProgress("video", "video", sha256("edition".toByteArray()))?.getJSONObject("locator")?.getInt("position"); return server.publish(record) }
        }
        tablet.synchronize(watching)
        assertEquals(40, seen); assertEquals(40, position(tablet))
    }
    private fun readAt(position: Int, time: Long) = record(position).apply { getJSONObject("locator").put("readAt", time) }
    @Test fun thePlaceReadLastWinsNotThePlaceThatArrivedLast() {
        val scope = serverScope("https://example.test"); val server = ForkingServer()
        val phone = SyncOutbox(Files.createTempDirectory("sync-time-phone").toFile(), scope)
        val tablet = SyncOutbox(Files.createTempDirectory("sync-time-tablet").toFile(), scope)
        phone.queue(readAt(10, 1_000)); phone.synchronize(server); tablet.synchronize(server); assertEquals(10, position(tablet))
        tablet.synchronize(server); phone.synchronize(server)
        // The tablet reads offline on Monday, the phone reads further on Tuesday, and the tablet's
        // place reaches the server on Wednesday.
        tablet.queue(readAt(20, 2_000)); phone.queue(readAt(30, 3_000)); phone.synchronize(server)
        tablet.synchronize(server); assertEquals(2, server.heads.size)
        assertEquals(30, position(phone)); assertEquals(30, position(tablet))
        tablet.synchronize(server); phone.synchronize(server); tablet.synchronize(server)
        assertEquals(1, server.heads.size); assertEquals(30, position(phone)); assertEquals(30, position(tablet))
        // The adopted place kept Tuesday's time, so a place read after it still wins.
        assertEquals(3_000, JSONObject(server.rows.last()).getJSONObject("locator").getLong("readAt"))
        // An unsent place read before the phone's gives way as soon as the phone's is known.
        phone.queue(readAt(50, 5_000)); phone.synchronize(server)
        tablet.queue(readAt(40, 4_000)); assertEquals(40, position(tablet))
        tablet.synchronize(server); assertEquals(50, position(tablet))
        // The same place saved again is one checkpoint, whatever the clock says.
        val before = tablet.recentRecords().size; val op = tablet.queue(readAt(60, 6_000))
        assertEquals(op, tablet.queue(readAt(60, 7_000))); assertEquals(before, tablet.recentRecords().size)
    }
    private fun journal(root: java.io.File, prefix: String) = java.io.File(root, serverScope("https://example.test")).listFiles().orEmpty().count { it.name.startsWith(prefix) }
    @Test fun progressKeepsOnlyWhatCanStillBeReadAndKeepsEveryQueuedSave() {
        val root = Files.createTempDirectory("sync-compact").toFile(); val server = Server()
        val outbox = SyncOutbox(root, serverScope("https://example.test"))
        for (position in 1..5) { outbox.queue(record(position)); outbox.synchronize(server) }
        // Five acknowledged saves of one stream: only the newest operation, its wire body and its ack stay.
        assertEquals(1, journal(root, "op-")); assertEquals(1, journal(root, "wire-")); assertEquals(1, journal(root, "ack-"))
        // Downloaded copies that are no longer the stream's head are gone; the head stays.
        assertEquals(1, journal(root, "remote-"))
        assertEquals(ContinueStatus.SYNCED, outbox.status(record(5)))
        assertEquals(5, outbox.resolvedProgress("video", "video", sha256("edition".toByteArray()))!!.getJSONObject("locator").getInt("position"))
        // A save that can't be sent survives compaction and later builds on the kept acknowledgment.
        outbox.queue(record(6)); server.loseAck = true
        try { outbox.synchronize(server); fail() } catch (_: IOException) {}
        assertEquals(2, journal(root, "op-"))
        assertEquals(ContinueStatus.QUEUED, outbox.status(record(6)))
        server.loseAck = false; outbox.synchronize(server)
        val sent = server.writes.values.map(::JSONObject).last()
        assertEquals(6, sent.getJSONObject("locator").getInt("position")); assertEquals(5, sent.getLong("baseRevision"))
        assertEquals(ContinueStatus.SYNCED, outbox.status(record(6)))
        assertEquals(1, journal(root, "op-"))
        // A fresh outbox over the compacted journal reads the same state.
        assertEquals(ContinueStatus.SYNCED, SyncOutbox(root, serverScope("https://example.test")).status(record(6)))
    }
    @Test fun gameStreamsKeepEveryVersion() {
        val root = Files.createTempDirectory("sync-compact-game").toFile(); val server = Server()
        val outbox = SyncOutbox(root, serverScope("https://example.test"))
        fun game(n: Int) = JSONObject().put("itemId", "game").put("content", sha256("rom".toByteArray())).put("kind", "game").put("slot", "number-1").put("device", "device").put("n", n)
        for (n in 1..3) { outbox.queue(game(n)); outbox.synchronize(server) }
        assertEquals(3, journal(root, "op-")); assertEquals(3, journal(root, "ack-")); assertEquals(3, journal(root, "remote-"))
        assertEquals(3, outbox.gameVersions("game").count { it.optBoolean("local") })
    }
    @Test fun anInterruptedPassLeavesOnlyOrphansTheNextPassRemoves() {
        val root = Files.createTempDirectory("sync-compact-orphan").toFile(); val server = Server()
        val outbox = SyncOutbox(root, serverScope("https://example.test"))
        outbox.queue(record(1)); outbox.synchronize(server)
        val directory = java.io.File(root, serverScope("https://example.test"))
        // As if a pass died after removing an operation but before its wire body and ack.
        java.io.File(directory, "ack-00000000-0000-0000-0000-000000000000.json").writeText(directory.listFiles()!!.first { it.name.startsWith("ack-") }.readText())
        java.io.File(directory, "wire-00000000-0000-0000-0000-000000000000.json").writeText("{}")
        outbox.queue(record(2)); outbox.synchronize(server)
        assertEquals(1, journal(root, "op-")); assertEquals(1, journal(root, "ack-")); assertEquals(1, journal(root, "wire-"))
        assertEquals(ContinueStatus.SYNCED, outbox.status(record(2)))
    }
}
