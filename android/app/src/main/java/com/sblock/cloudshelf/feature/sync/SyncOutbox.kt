package com.sblock.cloudshelf.feature.sync

import java.io.File
import java.net.URI
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

internal enum class ContinueStatus(val label: String) {
    LOCAL("Local"), QUEUED("Queued"), SYNCED("Synced"), AVAILABLE("Available"), ATTENTION("Needs attention")
}
internal data class SyncAck(val revision: Long, val heads: List<Long>, val needsAttention: Boolean, val created: String) {
    fun json() = JSONObject().put("revision", revision).put("heads", JSONArray(heads)).put("needsAttention", needsAttention).put("created", created)
    companion object {
        fun parse(value: JSONObject) = SyncAck(value.getLong("revision"), value.getJSONArray("heads").let { a -> (0 until a.length()).map(a::getLong) }, value.getBoolean("needsAttention"), value.getString("created"))
    }
}
internal interface SyncTransport {
    fun putBlob(hash: String, bytes: ByteArray)
    fun publish(record: JSONObject): SyncAck
    fun records(after: Long): JSONArray
    fun getBlob(hash: String): ByteArray
}

internal fun serverScope(url: String): String {
    val uri = URI(url)
    require(uri.scheme in listOf("http", "https") && uri.host != null && uri.userInfo == null && uri.query == null && uri.fragment == null)
    require(uri.path.isNullOrEmpty() || uri.path == "/") { "Use a server origin, not a path." }
    val port = if (uri.port >= 0) uri.port else if (uri.scheme == "https") 443 else 80
    return sha256("${uri.scheme.lowercase()}://${uri.host.lowercase()}:$port".toByteArray())
}

/** Append-only per-server outbox. No catalog FK and no download cleanup hook.
 * Every operation has immutable wire bytes BEFORE any network call. A lost ack
 * therefore retries the same ID/body after process restart. Older responses
 * cannot clear later generations. Quota errors never discard unique states. */
internal class SyncOutbox(root: File, val scope: String, private val maxRecords: Int = 10000, private val maxBytes: Long = 1L shl 30) {
    private val directory = File(root, scope)
    private val files = DurableFiles(directory)
    private val lock = locks.computeIfAbsent(directory.absolutePath) { Any() }
    private val syncLock = locks.computeIfAbsent(directory.absolutePath + ":network") { Any() }
    private var integrityError: Exception? = null
    private fun requireIntegrity() { check(integrityError == null) { "The local sync journal needs recovery. No records were removed." } }
    private fun pendingFiles() = directory.listFiles().orEmpty().filter { it.name.startsWith("op-") && it.extension == "json" }.sortedBy { it.name }
    private fun stream(record: JSONObject) = listOf("itemId", "content", "kind", "slot").joinToString("/") { record.getString(it) }
    private fun streamKey(record: JSONObject) = sha256(stream(record).toByteArray())
    private fun checkQuota(extra: Long) {
        check(pendingFiles().size < maxRecords && directory.listFiles().orEmpty().sumOf { it.length() } + extra <= maxBytes) { "Sync storage is full. All saves are retained. Review storage before retrying." }
    }
    fun queue(record: JSONObject, blobs: Map<String, ByteArray> = emptyMap()): String = synchronized(lock) {
        requireIntegrity()
        val copy = JSONObject(record.toString())
        val key = streamKey(copy)
        val last = files.json("local-$key.json")
        // Do not queue identical periodic checkpoints, but preserve backward
        // seeks and all distinct state bytes. Metadata is part of identity.
        // The read time is not part of identity either: the same place saved again is the same checkpoint.
        val payload = JSONObject(copy.toString()).apply { remove("operation"); remove("baseRevision"); remove("resolves"); optJSONObject("locator")?.remove("readAt") }.toString()
        if (!copy.has("baseRevision") && !copy.has("resolves") && last?.optString("payload") == payload) return@synchronized last.getString("operation")
        checkQuota(payload.length.toLong() * 4 + blobs.values.sumOf { it.size.toLong() })
        blobs.forEach { (hash, bytes) ->
            require(hash == sha256(bytes))
            val existing = files.file(hash)
            if (existing.exists()) check(sha256(existing.readBytes()) == hash) else files.write(hash, bytes)
        }
        val operation = UUID.randomUUID().toString()
        val generation = (files.json("sequence.json")?.optLong("generation") ?: 0) + 1
        files.write("sequence.json", JSONObject().put("generation", generation).toString().toByteArray())
        copy.put("operation", operation).put("version", 1)
        val envelope = JSONObject().put("record", copy).put("generation", generation).put("previous", if (copy.has("baseRevision")) null else last?.getString("operation")).put("payload", payload)
        files.write("op-${generation.toString().padStart(20, '0')}-$operation.json", envelope.toString().toByteArray())
        // If interrupted here, reconstruct local pointers from the append log.
        files.write("local-$key.json", JSONObject().put("operation", operation).put("generation", generation).put("payload", payload).put("record", copy).toString().toByteArray())
        files.write("committed.json", JSONObject().put("generation", generation).put("format", 1).toString().toByteArray())
        operation
    }
    private fun recoverPointers() {
        val latest = linkedMapOf<String, JSONObject>()
        pendingFiles().forEach { file -> val envelope = JSONObject(file.readText()); latest[streamKey(envelope.getJSONObject("record"))] = envelope }
        latest.forEach { (key, e) ->
            val r = e.getJSONObject("record")
            if (files.json("local-$key.json")?.optLong("generation") != e.getLong("generation"))
                files.write("local-$key.json", JSONObject().put("operation", r.getString("operation")).put("generation", e.getLong("generation")).put("payload", e.getString("payload")).put("record", r).toString().toByteArray())
        }
    }
    init { synchronized(lock) { try {
        val sequence = files.json("sequence.json")
        val committed = files.json("committed.json")
        if (sequence?.optLong("generation") != committed?.optLong("generation") || sequence != null && committed?.optInt("format") != 1) {
            recoverPointers()
            sequence?.let { files.write("committed.json", it.put("format", 1).toString().toByteArray()) }
        }
    } catch (error: Exception) { integrityError = error } } }

    fun status(record: JSONObject): ContinueStatus = synchronized(lock) {
        if (integrityError != null) return@synchronized ContinueStatus.ATTENTION
        val local = files.json("local-${streamKey(record)}.json") ?: return@synchronized when (remoteHeads(record).size) { 0 -> ContinueStatus.LOCAL; 1 -> ContinueStatus.AVAILABLE; else -> ContinueStatus.ATTENTION }
        val heads = remoteHeads(record)
        if (heads.size > 1) return@synchronized ContinueStatus.ATTENTION
        val ack = files.json("ack-${local.getString("operation")}.json") ?: return@synchronized ContinueStatus.QUEUED
        when {
            heads.isNotEmpty() && ack.getLong("revision") !in heads -> ContinueStatus.AVAILABLE
            heads.isEmpty() && ack.getBoolean("needsAttention") -> ContinueStatus.ATTENTION
            else -> ContinueStatus.SYNCED
        }
    }
    fun localRecords(itemId: String, kind: String, content: String): List<JSONObject> = synchronized(lock) {
        requireIntegrity()
        directory.listFiles().orEmpty().filter { it.name.startsWith("local-") }.map { JSONObject(it.readText()).getJSONObject("record") }
            .filter { it.getString("itemId") == itemId && it.getString("kind") == kind && it.getString("content") == content }
            .sortedBy { it.getString("slot") }
    }
    /** Resolve ordinary progress as latest acknowledged server state unless this
     * device has a newer unsent checkpoint. Progress is last-writer-wins; game
     * versions retain their explicit conflict/restore workflow.
     *
     * When a stream has forked into several heads, the place read last wins on every device, and
     * a device on another head adopts it with a record that resolves the others. Keeping the local
     * place merely because it was still one of the heads left each device on its own place forever.
     *
     * "Read last" is the locator's `readAt`, the device's clock at the page turn, and the higher
     * revision between equal times. Arrival order alone let a tablet that read offline and synced
     * days later beat a newer place from the phone. A place without a time (older builds) loses to
     * any place with one. An adopted place keeps the time it was first read. */
    fun resolvedProgress(itemId: String, kind: String, content: String): JSONObject? = synchronized(lock) {
        requireIntegrity()
        val local = localRecords(itemId, kind, content).firstOrNull { it.getString("slot") == "progress" }
        val selected = newerHead(local, itemId, kind, content) ?: return@synchronized local
        chooseRemote(selected)
        selected.getJSONObject("record")
    }
    /** The place [resolvedProgress] would move this device to, or null while this device is
     * current. Changes nothing, so a reader that is already open can ask before it jumps. */
    fun newerProgress(itemId: String, kind: String, content: String): JSONObject? = synchronized(lock) {
        requireIntegrity()
        val local = localRecords(itemId, kind, content).firstOrNull { it.getString("slot") == "progress" }
        newerHead(local, itemId, kind, content)?.getJSONObject("record")
    }
    private fun newerHead(local: JSONObject?, itemId: String, kind: String, content: String): JSONObject? {
        val streamRecord = local ?: JSONObject().put("itemId", itemId).put("kind", kind).put("content", content).put("slot", "progress")
        val heads = remoteHeads(streamRecord).toSet()
        val last = remoteRecords(itemId, kind, content).filter { it.getLong("revision") in heads }
            .maxWithOrNull(compareBy({ readAt(it.getJSONObject("record")) }, { it.getLong("revision") })) ?: return null
        if (local == null) return last
        val acknowledgement = files.json("ack-${local.getString("operation")}.json")
        // A place still waiting to upload stays unless another device's was read after it.
        if (acknowledgement == null) return last.takeIf { readAt(local) > 0 && readAt(it.getJSONObject("record")) > readAt(local) }
        // The device already on that place leaves the fork alone: were it to resolve as well, both
        // resolutions would land as two new heads.
        return last.takeIf { it.getLong("revision") != acknowledgement.getLong("revision") }
    }
    private fun readAt(record: JSONObject) = record.optJSONObject("locator")?.optLong("readAt") ?: 0L
    fun remoteRecords(itemId: String, kind: String, content: String): List<JSONObject> = synchronized(lock) {
        directory.listFiles().orEmpty().filter { it.name.startsWith("remote-") }.map { JSONObject(it.readText()) }
            .filter { val r = it.getJSONObject("record"); r.getString("itemId") == itemId && r.getString("kind") == kind && r.getString("content") == content }
            .sortedByDescending { it.getLong("revision") }
    }
    fun savedBlob(hash: String, size: Long): ByteArray? = synchronized(lock) {
        requireIntegrity(); require(hash.matches(Regex("[a-f0-9]{64}")) && size in 0..(64L shl 20))
        if (!files.exists(hash)) return@synchronized null
        files.file(hash).inputStream().verifiedBytes(64L shl 20).also { check(it.size.toLong() == size && sha256(it) == hash) { "Retained save bytes failed verification." } }
    }
    fun retainDownloadedBlob(hash: String, bytes: ByteArray) = synchronized(lock) {
        requireIntegrity(); require(hash == sha256(bytes))
        if (savedBlob(hash, bytes.size.toLong()) == null) {
            check(directory.listFiles().orEmpty().sumOf { it.length() } + bytes.size <= maxBytes) { "Private sync storage is full. No versions were removed." }
            files.write(hash, bytes)
        }
    }
    fun gameVersions(itemId: String): List<JSONObject> = synchronized(lock) {
        requireIntegrity()
        val local = pendingFiles().asReversed().map { JSONObject(it.readText()).getJSONObject("record") to it.lastModified() }
            .filter { (record, _) -> record.getString("kind") == "game" && record.getString("itemId") == itemId }
            .map { (record, queuedAt) -> JSONObject().put("record", record).put("local", true).put("queuedAt", queuedAt).put("needsAttention", remoteHeads(record).size > 1).put("ack", files.json("ack-${record.getString("operation")}.json")) }
        val operations = local.map { it.getJSONObject("record").getString("operation") }.toSet()
        local + directory.listFiles().orEmpty().filter { it.name.startsWith("remote-") }.map { JSONObject(it.readText()) }
            .filter { row -> val r = row.getJSONObject("record"); r.getString("kind") == "game" && r.getString("itemId") == itemId && r.getString("operation") !in operations }
            .sortedByDescending { it.getLong("revision") }.map { it.put("needsAttention", remoteHeads(it.getJSONObject("record")).size > 1) }
    }
    fun recentRemoteRecords(): List<JSONObject> = synchronized(lock) {
        directory.listFiles().orEmpty().filter { it.name.startsWith("heads-") }.flatMap { file ->
            val heads = JSONObject(file.readText()).getJSONArray("heads")
            (0 until heads.length()).mapNotNull { files.json("remote-${heads.getLong(it)}.json") }
        }.sortedByDescending { it.getLong("revision") }
    }
    fun recentRecords(): List<JSONObject> = synchronized(lock) {
        requireIntegrity()
        directory.listFiles().orEmpty().filter { it.name.startsWith("local-") }.map { JSONObject(it.readText()) }
            .sortedByDescending { it.getLong("generation") }.map { it.getJSONObject("record") }
    }
    fun chooseLocal(record: JSONObject): String = synchronized(lock) {
        val local = files.json("local-${streamKey(record)}.json") ?: error("No local checkpoint is available.")
        val ack = files.json("ack-${local.getString("operation")}.json") ?: error("Sync the queued checkpoint before resolving its conflict.")
        val copy = JSONObject(local.getJSONObject("record").toString())
        copy.put("baseRevision", ack.getLong("revision")).put("resolves", JSONArray(remoteHeads(copy).filter { it != ack.getLong("revision") }))
        queue(copy)
    }
    fun chooseRemote(selected: JSONObject): String = synchronized(lock) {
        require(selected.getJSONObject("record").getString("kind") != "game") { "Game restore requires verified blob staging and explicit local backup." }
        val record = JSONObject(selected.getJSONObject("record").toString())
        val heads = remoteHeads(record)
        val revision = selected.getLong("revision")
        require(revision in heads) { "This choice is not a current server head. Refresh and review again." }
        record.remove("operation")
        record.put("baseRevision", revision).put("resolves", JSONArray(heads.filter { it != revision }))
        queue(record)
    }
    /** Select a retained server version without replacing any local game file.
     * baseRevision identifies the copied source; its compatibility is inherited,
     * not asserted as a new emulator observation on this device. */
    fun chooseGameVersion(itemId: String, operation: String, reviewedHeads: List<Long>, device: String): String = synchronized(lock) {
        requireIntegrity()
        val row = gameVersions(itemId).single { it.getJSONObject("record").getString("operation") == operation }
        val record = JSONObject(row.getJSONObject("record").toString())
        val heads = remoteHeads(record)
        require(heads.isNotEmpty() && heads.sorted() == reviewedHeads.sorted()) { "Server heads changed. Refresh and review the choice again." }
        val revision = row.optJSONObject("ack")?.getLong("revision") ?: row.optLong("revision", 0)
        require(revision > 0) { "Sync this version before choosing a server head." }
        check(pendingFiles().none { file -> val r = JSONObject(file.readText()).getJSONObject("record"); stream(r) == stream(record) && !files.exists("ack-${r.getString("operation")}.json") }) { "Sync queued versions in this slot before resolving its conflict." }
        GameSaveVersion(record).files.forEach { check(savedBlob(it.hash, it.size) != null) { "Download and verify every file before choosing this version." } }
        record.remove("operation")
        record.put("device", device).put("baseRevision", revision).put("resolves", JSONArray(heads.filter { it != revision }))
        queue(record)
    }
    fun heads(record: JSONObject): List<Long> = synchronized(lock) { remoteHeads(record) }
    private fun remoteHeads(record: JSONObject): List<Long> {
        val value = files.json("heads-${streamKey(record)}.json") ?: return emptyList()
        return value.getJSONArray("heads").let { a -> (0 until a.length()).map(a::getLong) }
    }
    fun synchronize(transport: SyncTransport) = synchronized(syncLock) {
        try { exchange(transport) } finally { runCatching { compact() } }
    }
    private fun exchange(transport: SyncTransport) {
        requireIntegrity()
        // Download before uploading as well as after: a reader that is opening a book waits on this
        // pass for another device's place, and must not wait behind this device's own queue.
        download(transport)
        upload(transport)
        download(transport)
    }
    private fun upload(transport: SyncTransport) {
        val pending = pendingFiles().map { it to JSONObject(it.readText()) }
        // A run of unsent places in one stream goes up as its last one, built on what the first
        // would have built on. A tablet that read five chapters offline otherwise sent 160 page
        // turns one request at a time, and a book opened meanwhile started over (2026-11-25).
        // Game versions, a save that may already have reached the server (it has a wire body), and
        // a record that names its own base are always sent.
        val superseded = HashMap<String, String>()
        val supersededFiles = mutableListOf<File>()
        val later = HashMap<String, JSONObject>()
        for ((file, envelope) in pending.asReversed()) {
            val record = envelope.getJSONObject("record"); val op = record.getString("operation")
            val next = later.put(streamKey(record), record) ?: continue
            if (record.getString("kind") == "game" || record.has("baseRevision") || next.has("baseRevision")) continue
            if (files.exists("ack-$op.json") || files.exists("wire-$op.json")) continue
            superseded[op] = envelope.optString("previous"); supersededFiles += file
        }
        for ((_, envelope) in pending) {
            val record = envelope.getJSONObject("record"); val op = record.getString("operation")
            if (op in superseded || files.file("ack-$op.json").exists()) continue
            var wire = files.json("wire-$op.json")
            if (wire == null) {
                wire = JSONObject(record.toString())
                var previous = envelope.optString("previous")
                while (previous in superseded) previous = superseded.getValue(previous)
                if (previous.isNotEmpty()) {
                    val priorAck = files.json("ack-$previous.json") ?: error("A preceding operation is still queued.")
                    wire.put("baseRevision", priorAck.getLong("revision"))
                } else if (!wire.has("baseRevision")) wire.put("baseRevision", 0)
                files.write("wire-$op.json", wire.toString().toByteArray())
            }
            val refs = wire.optJSONArray("files") ?: JSONArray()
            for (index in 0 until refs.length()) {
                val ref = refs.getJSONObject(index); val hash = ref.getString("sha256")
                val bytes = files.file(hash).inputStream().verifiedBytes(64L shl 20)
                check(sha256(bytes) == hash && bytes.size.toLong() == ref.getLong("size")) { "Queued save failed verification. Source saves were not changed." }
                transport.putBlob(hash, bytes)
            }
            val ack = transport.publish(wire)
            check(ack.revision > 0 && ack.heads.all { it > 0 }) { "Invalid server acknowledgment." }
            synchronized(lock) { files.write("ack-$op.json", ack.json().toString().toByteArray()) }
        }
        // Every survivor now has its wire body, which carries its base, so the skipped saves go.
        synchronized(lock) { supersededFiles.forEach { it.delete() } }
    }
    private fun download(transport: SyncTransport) {
        var cursor = files.json("cursor.json")?.optLong("revision") ?: 0
        // Bounded work pass. The next worker continues from a durable cursor.
        repeat(100) {
            val page = transport.records(cursor)
            if (page.length() == 0) {
                if (!files.exists(CAUGHT_UP)) synchronized(lock) { files.write(CAUGHT_UP, JSONObject().put("revision", cursor).toString().toByteArray()) }
                return
            }
            var previous = cursor
            val values = (0 until page.length()).map { index ->
                val value = page.getJSONObject(index); val revision = value.getLong("revision")
                val manifest = value.getString("manifest")
                check(sha256(manifest.toByteArray(Charsets.UTF_8)) == value.getString("manifestSha256")) { "Downloaded manifest failed verification." }
                value.put("record", JSONObject(manifest))
                check(revision > previous); previous = revision
                value
            }
            // Each write is synced to disk, so a page writes only what a read can use: every game
            // version, and for other streams the records that are still heads once the page ends.
            // A new device downloads the whole history, and one write per record made that take
            // minutes; a book opened meanwhile started from page one and forked its stream.
            val newest = LinkedHashMap<String, JSONObject>()
            values.forEach { newest[streamKey(it.getJSONObject("record"))] = it }
            synchronized(lock) {
                checkQuota(values.sumOf { it.toString().length.toLong() * 4 })
                for (value in values) {
                    val record = value.getJSONObject("record"); val revision = value.getLong("revision")
                    val heads = newest.getValue(streamKey(record)).getJSONArray("heads").let { a -> (0 until a.length()).map(a::getLong) }
                    if (record.getString("kind") == "game" || revision in heads) files.write("remote-$revision.json", value.toString().toByteArray())
                }
                newest.forEach { (key, value) -> files.write("heads-$key.json", value.toString().toByteArray()) }
                cursor = previous
                files.write("cursor.json", JSONObject().put("revision", cursor).toString().toByteArray())
            }
        }
    }
    /** True once this journal has downloaded everything the server had, at least once. Until then
     * a stream with no local record may still have a place saved by another device. */
    fun caughtUp(): Boolean = files.exists(CAUGHT_UP)
    /**
     * Drops what ordinary progress can never read again, so the journal stays small and each save
     * stays fast. Runs under the network lock, after an exchange, so no acknowledgment or download
     * is in flight. Game streams keep every version and are never touched.
     *
     * - An acknowledged progress operation is dropped once a newer one in its stream is also
     *   acknowledged. Operations are acknowledged in generation order, so the newest acknowledged
     *   one is the only one a later operation can name as `previous`, and it is kept, as is every
     *   operation still waiting to be sent.
     * - A downloaded progress record is dropped once it is no longer a head of its stream; reads
     *   only ever select current heads.
     *
     * Files go in the order op, wire, ack, so an interrupted pass leaves at most an orphan
     * acknowledgment, which the next pass removes. Nothing here changes what any read returns.
     */
    private fun compact() {
        if (integrityError != null) return
        val listed = directory.listFiles().orEmpty()
        val ops = listed.filter { it.name.startsWith("op-") && it.extension == "json" }.sortedBy { it.name }
        val live = HashSet<String>()
        val newestAcknowledged = HashMap<String, String>()
        val dropOperations = mutableListOf<String>()
        val opFile = HashMap<String, File>()
        for (file in ops) {
            val record = JSONObject(file.readText()).getJSONObject("record")
            val operation = record.getString("operation")
            opFile[operation] = file
            if (record.getString("kind") == "game" || !files.exists("ack-$operation.json")) { live += operation; continue }
            newestAcknowledged.put(streamKey(record), operation)?.let { dropOperations += it }
        }
        live += newestAcknowledged.values
        val dropRemote = listed.filter { it.name.startsWith("remote-") && it.extension == "json" }.filter { file ->
            val value = JSONObject(file.readText())
            val record = value.getJSONObject("record")
            record.getString("kind") != "game" && value.getLong("revision") !in remoteHeads(record)
        }
        val orphans = listed.filter { file ->
            (file.name.startsWith("ack-") || file.name.startsWith("wire-")) && file.extension == "json" &&
                file.name.substringAfter('-').removeSuffix(".json").let { it !in live && it !in opFile }
        }
        // Small batches, so a large first pass never holds the journal lock for long.
        val deletions = dropOperations.flatMap { op -> listOf(opFile.getValue(op), files.file("wire-$op.json"), files.file("ack-$op.json")) } + dropRemote + orphans
        deletions.chunked(200).forEach { batch -> synchronized(lock) { batch.forEach { it.delete() } } }
    }
    companion object {
        private val locks = java.util.concurrent.ConcurrentHashMap<String, Any>()
        private const val CAUGHT_UP = "caught-up.json"
    }
}
