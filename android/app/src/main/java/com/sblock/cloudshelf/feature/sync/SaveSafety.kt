package com.sblock.cloudshelf.feature.sync

import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

internal fun sha256(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
internal fun InputStream.verifiedBytes(limit: Long, checkActive: () -> Unit = {}): ByteArray = use { input ->
    val output = java.io.ByteArrayOutputStream()
    val buffer = ByteArray(65536)
    var total = 0L
    while (true) {
        checkActive()
        val count = input.read(buffer)
        if (count < 0) break
        total += count
        check(total <= limit) { "Save exceeds the configured size limit. No saves were removed." }
        output.write(buffer, 0, count)
    }
    output.toByteArray()
}

/** No path from a server is ever used as an absolute path or document URI. */
internal fun safeSaveMapping(path: String): Boolean = path.isNotEmpty() && path.length <= 512 &&
    !path.any { it in "\\:\u0000<>\"|?*" || it.code < 32 || it.code == 127 } &&
    path.split('/').all { part ->
        part.isNotEmpty() && part != "." && part != ".." && part.trim() == part && !part.endsWith('.') &&
            !part.substringBefore('.').uppercase(java.util.Locale.ROOT).matches(Regex("CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9]"))
    }

internal enum class SaveRole(val wire: String) { STATE("state"), BATTERY("battery"), MEMORY_CARD("memory-card"), RTC("rtc"), THUMBNAIL("thumbnail") }
internal data class SaveMapping(val path: String, val slot: String, val role: SaveRole, val statePath: String? = null)

/** Conservative filename discovery. Core-specific memory cards need an explicit
 * mapping. Unknown files are not guessed, removed, or silently called states. */
internal fun discoverSaveMappings(paths: List<String>, coreFolder: String, contentBasename: String): List<SaveMapping> {
    require(safeSaveMapping(coreFolder) && '/' !in coreFolder)
    require(safeSaveMapping(contentBasename) && '/' !in contentBasename)
    val prefix = "$coreFolder/$contentBasename"
    val result = mutableListOf<SaveMapping>()
    for (path in paths) {
        require(safeSaveMapping(path))
        if (!path.startsWith(prefix)) continue
        val suffix = path.removePrefix(prefix)
        val mapping = when {
            suffix == ".state.auto" -> SaveMapping(path, "auto", SaveRole.STATE)
            suffix == ".state" -> SaveMapping(path, "manual", SaveRole.STATE)
            suffix.matches(Regex("\\.state[0-9]+")) -> SaveMapping(path, "number-${suffix.removePrefix(".state")}", SaveRole.STATE)
            suffix == ".srm" || suffix == ".sav" -> SaveMapping(path, "battery-${suffix.drop(1)}", SaveRole.BATTERY)
            suffix == ".rtc" -> SaveMapping(path, "rtc", SaveRole.RTC)
            else -> null
        }
        if (mapping != null) result += mapping
    }
    for (state in result.toList().filter { it.role == SaveRole.STATE }) {
        if (state.path + ".png" in paths) result += SaveMapping(state.path + ".png", state.slot, SaveRole.THUMBNAIL, state.path)
    }
    return result.sortedBy { it.path }
}

/** A provider adapter must reject duplicate names and unsupported replacement.
 * list() returns only the explicitly mapped game's files, not the whole tree. */
internal interface SaveTree {
    fun list(): List<SaveMapping>
    fun allowedMappings(): List<SaveMapping> = list()
    fun read(path: String): InputStream?
    fun replace(path: String, bytes: ByteArray)
    fun replaceReviewed(path: String, bytes: ByteArray, expected: String?) {
        check(read(path)?.verifiedBytes(64L shl 20)?.let(::sha256) == expected) { "The target changed at the write boundary." }
        replace(path, bytes)
    }
    /** Only the adapter can attest which provider object it actually created.
     * A missing receipt, including an interrupted acknowledgment, is not ownership. */
    fun replaceWithCreationEvidence(path: String, bytes: ByteArray, expected: String?, created: (JSONObject) -> Unit) {
        replaceReviewed(path, bytes, expected)
    }
    fun removeCreated(path: String, evidence: JSONObject, expected: String) {
        error("This provider cannot verify creation ownership. The source was preserved; recovery remains unresolved.")
    }
    fun remove(path: String)
}
internal data class CapturedFile(val mapping: SaveMapping, val hash: String, val size: Long, val stateHash: String? = null)
internal data class SaveCapture(val id: String, val files: List<CapturedFile>) {
    fun hashes(): Map<String, String> = files.associate { it.mapping.path to it.hash }
}
internal data class StableSaveCapture(val sealedAt: Long, val hashes: Map<String, String>)

/** Writes are synced before publication. All writable state is app-private.
 * The directory must not be a catalog download directory or a shared cache. */
internal class DurableFiles(private val directory: File, private val maxBytes: Long = 1L shl 30) {
    init { check(directory.isDirectory || directory.mkdirs()) }
    fun file(name: String): File { require(name.matches(Regex("[A-Za-z0-9_.-]+")) && name != "." && name != ".."); return File(directory, name) }
    fun write(name: String, bytes: ByteArray) {
        check(directory.listFiles().orEmpty().sumOf { it.length() } + bytes.size <= maxBytes) { "Private save storage is full. No saves were pruned." }
        val temp = File.createTempFile("pending-", ".tmp", directory)
        try {
            FileOutputStream(temp).use { it.write(bytes); it.fd.sync() }
            Files.move(temp.toPath(), file(name).toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
            // Failure to sync the directory is fatal, not a claimed durable ack.
            java.nio.channels.FileChannel.open(directory.toPath(), java.nio.file.StandardOpenOption.READ).use { it.force(true) }
        } finally { temp.delete() }
    }
    fun exists(name: String): Boolean = try {
        Files.readAttributes(file(name).toPath(), java.nio.file.attribute.BasicFileAttributes::class.java, java.nio.file.LinkOption.NOFOLLOW_LINKS)
        true
    } catch (_: java.nio.file.NoSuchFileException) { false }
    fun json(name: String): JSONObject? = try {
        val path = file(name).toPath()
        check(!Files.isSymbolicLink(path)) { "Private save metadata cannot be a symbolic link." }
        JSONObject(String(Files.newInputStream(path).verifiedBytes(4L shl 20), Charsets.UTF_8))
    } catch (_: java.nio.file.NoSuchFileException) { null }
    fun writeVerifiedJson(name: String, value: JSONObject) {
        val payload = value.toString()
        write(name, JSONObject().put("payload", payload).put("sha256", sha256(payload.toByteArray(Charsets.UTF_8))).toString().toByteArray(Charsets.UTF_8))
    }
    fun verifiedJson(name: String): JSONObject? = json(name)?.let { envelope ->
        val payload = envelope.getString("payload")
        check(sha256(payload.toByteArray(Charsets.UTF_8)) == envelope.getString("sha256")) { "Private save journal failed verification. Launch and restore remain blocked." }
        JSONObject(payload)
    }
}

/** Serialized by the per-game repository. Returning from RetroArch never calls
 * confirmClosed. No code here changes RetroArch options or sends save commands. */
internal class SaveSafety(private val files: DurableFiles, private val maxBlobBytes: Long = 64L shl 20, private val maxCaptureBytes: Long = 256L shl 20) {
    private val sessionFile = "session.json"
    private val restoreFile = "restore.json"
    fun launchBlocked(): Boolean = runCatching { files.verifiedJson(restoreFile)?.optString("phase")?.let { it != "complete" && it != "recovered" } == true }.getOrDefault(true)
    fun sessionToken(): String? = files.verifiedJson(sessionFile)?.optString("token")
    fun needsCloseConfirmation(): Boolean = files.verifiedJson(sessionFile)?.optBoolean("closed", false) != true

    @Synchronized fun recordLaunchBaseline(tree: SaveTree): String = recordLaunchBaseline(hashes(tree))
    @Synchronized fun recordLaunchBaseline(baseline: Map<String, String>): String {
        check(!launchBlocked()) { "Recover the interrupted save restore before launch." }
        check(!needsCloseConfirmation() || sessionToken() == null) { "Confirm that the previous content closed normally first." }
        require(baseline.size <= 256 && baseline.all { safeSaveMapping(it.key) && it.value.matches(Regex("[a-f0-9]{64}")) })
        val token = UUID.randomUUID().toString()
        files.writeVerifiedJson(sessionFile, JSONObject().put("token", token).put("closed", false).put("baseline", JSONObject(baseline)))
        return token
    }
    @Synchronized fun confirmClosed(token: String, normalContentCloseConfirmed: Boolean) {
        require(normalContentCloseConfirmed) { "Close content normally in RetroArch first." }
        closeSession(token, "normal-close")
    }
    /** A stable, fully hashed background capture seals the CloudShelf session
     * even when Android killed RetroArch instead of reporting a normal exit. */
    @Synchronized fun sealBackgroundCapture(token: String, baseline: Map<String, String>) =
        closeSession(token, "stable-background-capture", baseline)
    @Synchronized fun sealStableCapture(token: String, baseline: Map<String, String>) =
        closeSession(token, "stable-capture", baseline)
    @Synchronized fun stableCapture(): StableSaveCapture? {
        val session = files.verifiedJson(sessionFile) ?: return null
        if (!session.optBoolean("closed") || !session.optString("closure").startsWith("stable-")) return null
        val sealedAt = session.optLong("sealedAt")
        if (sealedAt <= 0L) return null
        val baseline = session.getJSONObject("baseline")
        return StableSaveCapture(sealedAt, baseline.keys().asSequence().associateWith(baseline::getString))
    }
    private fun closeSession(token: String, reason: String, baseline: Map<String, String>? = null) {
        val session = files.verifiedJson(sessionFile) ?: error("No launch baseline is recorded.")
        check(session.getString("token") == token) { "A different launch owns this session." }
        baseline?.let {
            require(it.size <= 256 && it.all { entry -> safeSaveMapping(entry.key) && entry.value.matches(Regex("[a-f0-9]{64}")) })
            session.put("baseline", JSONObject(it)).put("sealedAt", System.currentTimeMillis())
        }
        files.writeVerifiedJson(sessionFile, session.put("closed", true).put("closure", reason))
    }
    private fun requireClosed() { check(!needsCloseConfirmation()) { "Returning to CloudShelf does not prove that content closed. Confirm normal content close first." } }
    private fun mappings(tree: SaveTree): List<SaveMapping> {
        val values = tree.list().sortedBy { it.path }
        check(values.size <= 256 && values.all { safeSaveMapping(it.path) })
        check(values.map { it.path.lowercase(java.util.Locale.ROOT) }.distinct().size == values.size) { "Ambiguous save names." }
        return values
    }
    private fun bytes(tree: SaveTree, path: String): ByteArray? { require(safeSaveMapping(path)); return tree.read(path)?.verifiedBytes(maxBlobBytes) }
    private fun hashes(tree: SaveTree, mappings: List<SaveMapping>): Map<String, String> =
        mappings.associate { it.path to sha256(bytes(tree, it.path) ?: error("Save disappeared during capture.")) }
    fun hashes(tree: SaveTree): Map<String, String> = mappings(tree).let { hashes(tree, it) }

    @Synchronized fun capture(tree: SaveTree, id: String = UUID.randomUUID().toString()): SaveCapture =
        captureStable(tree, id, requireNormalClose = true)

    /** A backgrounded emulator can be copied without claiming normal content
     * closure. Repeated source hashes still reject a concurrent RetroArch write. */
    @Synchronized fun captureBackgrounded(tree: SaveTree, id: String = UUID.randomUUID().toString()): SaveCapture =
        captureStable(tree, id, requireNormalClose = false)

    private fun captureStable(tree: SaveTree, id: String, requireNormalClose: Boolean): SaveCapture {
        require(UUID.fromString(id).toString() == id)
        check(!files.file("capture-$id.json").exists()) { "A capture ID cannot be reused." }
        if (requireNormalClose) requireClosed()
        check(!launchBlocked())
        val beforeMappings = mappings(tree)
        val snapshot = linkedMapOf<String, ByteArray>()
        var total = 0L
        beforeMappings.forEach { mapping ->
            val data = bytes(tree, mapping.path) ?: error("Save disappeared during capture.")
            total += data.size; check(total <= maxCaptureBytes) { "Capture storage limit reached. All source saves remain unchanged." }
            snapshot[mapping.path] = data
        }
        val before = snapshot.mapValues { sha256(it.value) }
        val captured = mutableListOf<CapturedFile>()
        val baseline = files.verifiedJson(sessionFile)?.optJSONObject("baseline")
        for (mapping in beforeMappings) {
            if (mapping.role == SaveRole.THUMBNAIL && mapping.statePath != null &&
                baseline?.optString(mapping.statePath) != before[mapping.statePath] &&
                baseline?.optString(mapping.path) == before[mapping.path]) continue // Old preview, changed state.
            val data = snapshot.getValue(mapping.path)
            val hash = before.getValue(mapping.path)
            val blob = files.file(hash)
            if (blob.exists()) check(sha256(blob.inputStream().verifiedBytes(maxBlobBytes)) == hash) { "Staged save is corrupt." }
            else files.write(hash, data)
            captured += CapturedFile(mapping, hash, data.size.toLong(), mapping.statePath?.let { before[it] ?: error("Thumbnail has no matching state.") })
        }
        val afterMappings = mappings(tree)
        check(beforeMappings == afterMappings && before == hashes(tree, afterMappings)) { "Save files changed during capture. Nothing was queued." }
        // A thumbnail association is based on exact state basename and the same
        // closed, stable capture, never on artwork or a wall-clock winner.
        val manifest = JSONArray()
        captured.forEach { f -> manifest.put(JSONObject().put("path", f.mapping.path).put("slot", f.mapping.slot).put("role", f.mapping.role.wire).put("hash", f.hash).put("size", f.size).put("stateHash", f.stateHash)) }
        files.writeVerifiedJson("capture-$id.json", JSONObject().put("files", manifest))
        return SaveCapture(id, captured)
    }

    /** Restore only selected files, not a state's historical battery companion.
     * Back up ALL mapped battery/RTC/cards because loading a state can later
     * overwrite save RAM. Keep these backups after launch and normal close. */
    @Synchronized fun restore(tree: SaveTree, selected: List<CapturedFile>, expectedLocal: Map<String, String>, compatibilityVerified: Boolean) {
        requireClosed(); check(!launchBlocked()); require(compatibilityVerified) { "Core/package/content compatibility is not verified." }
        require(selected.isNotEmpty() && selected.size <= 256)
        require(selected.all { it.size in 0..maxBlobBytes } && selected.sumOf { it.size } <= maxCaptureBytes)
        require(selected.map { it.mapping.path.lowercase(java.util.Locale.ROOT) }.distinct().size == selected.size)
        val allowed = tree.allowedMappings()
        require(allowed.all { safeSaveMapping(it.path) } && allowed.map { it.path.lowercase(java.util.Locale.ROOT) }.distinct().size == allowed.size)
        val known = allowed.associateBy { it.path }
        require(selected.all { safeSaveMapping(it.mapping.path) && known[it.mapping.path] == it.mapping }) { "Restore targets must be explicitly mapped local files." }
        check(hashes(tree) == expectedLocal) { "Local saves changed. Keep both versions and review again." }
        val backupId = UUID.randomUUID().toString()
        val entries = JSONArray()
        var total = 0L
        for ((path, hash) in expectedLocal) {
            val data = bytes(tree, path) ?: error("Local save disappeared.")
            check(sha256(data) == hash); total += data.size; check(total <= maxCaptureBytes)
            files.write("backup-$backupId-${sha256(path.toByteArray())}", data)
        }
        selected.forEach { f ->
            val data = files.file(f.hash).inputStream().verifiedBytes(maxBlobBytes)
            check(data.size.toLong() == f.size && sha256(data) == f.hash) { "Downloaded state failed verification." }
            entries.put(JSONObject().put("path", f.mapping.path).put("hash", f.hash).put("before", expectedLocal[f.mapping.path]))
        }
        val journal = JSONObject().put("id", backupId).put("phase", "prepared").put("entries", entries).put("baseline", JSONObject(expectedLocal))
        files.writeVerifiedJson(restoreFile, journal)
        check(hashes(tree) == expectedLocal) { "Local saves changed before replacement. Recovery review is required." }
        val expected = expectedLocal.toMutableMap()
        for (index in 0 until entries.length()) {
            requireClosed()
            check(hashes(tree) == expected) { "A local file changed. Recovery review is required." }
            val entry = entries.getJSONObject(index); val path = entry.getString("path"); val hash = entry.getString("hash")
            files.writeVerifiedJson(restoreFile, journal.put("phase", "writing").put("index", index))
            val data = files.file(hash).inputStream().verifiedBytes(maxBlobBytes)
            check(sha256(data) == hash)
            // SAF is not atomic. A failed/truncated replacement leaves this
            // durable journal in place and launch remains blocked.
            tree.replaceWithCreationEvidence(path, data, expected[path]) { evidence ->
                check(expected[path] == null)
                entry.put("creation", evidence)
                files.writeVerifiedJson(restoreFile, journal)
            }
            check(bytes(tree, path)?.let(::sha256) == hash) { "Partial SAF restore. Recover before launch." }
            expected[path] = hash
        }
        check(hashes(tree) == expected)
        files.writeVerifiedJson("restore-$backupId.json", journal.put("phase", "complete"))
        files.writeVerifiedJson(restoreFile, journal)
    }

    /** Recovery is explicit. The UI must show current hashes to the user and
     * obtain fresh consent. An unknown partial file is never auto-overwritten. */
    @Synchronized fun recover(tree: SaveTree, userReviewedCurrent: Map<String, String>, undoCompleted: Boolean = false) {
        requireClosed()
        val journal = files.verifiedJson(restoreFile) ?: error("Recovery journal is missing.")
        check(launchBlocked() || undoCompleted && journal.getString("phase") == "complete")
        val id = journal.getString("id")
        val entries = journal.getJSONArray("entries")
        check(hashes(tree) == userReviewedCurrent) { "Local saves changed since recovery review." }
        // Retain even unexpected or partial bytes before explicit recovery.
        // User consent to recover is not consent to discard another version.
        userReviewedCurrent.forEach { (path, hash) ->
            val bytes = tree.read(path)?.verifiedBytes(maxBlobBytes) ?: error("Recovery source disappeared.")
            check(sha256(bytes) == hash) { "Local saves changed during recovery backup." }
            if (!files.file(hash).exists()) files.write(hash, bytes)
            check(sha256(files.file(hash).inputStream().verifiedBytes(maxBlobBytes)) == hash)
        }
        files.writeVerifiedJson("recovery-${UUID.randomUUID()}.json", JSONObject().put("restore", id).put("files", JSONObject(userReviewedCurrent)))
        files.writeVerifiedJson(restoreFile, journal.put("phase", "recovering"))
        val expected = userReviewedCurrent.toMutableMap()
        for (index in 0 until entries.length()) {
            val entry = entries.getJSONObject(index); val path = entry.getString("path")
            check(hashes(tree) == expected)
            val original = entry.optString("before")
            if (original.isEmpty()) {
                // Prior absence is not creation ownership. A crash before the
                // provider receipt is durable leaves recovery unresolved, even
                // if the provider renamed its new file outside this mapping.
                val creation = entry.optJSONObject("creation")
                    ?: error("Creation ownership is unverified. Source files were preserved; recovery remains unresolved.")
                check(creation.getString("path") == path && creation.getString("name") == path.substringAfter('/')) {
                    "The provider renamed the created file. Source files were preserved; recovery remains unresolved."
                }
                if (path in expected) tree.removeCreated(path, creation, expected.getValue(path))
                expected.remove(path)
                check(hashes(tree) == expected)
                continue
            }
            val backup = files.file("backup-$id-${sha256(path.toByteArray())}").inputStream().verifiedBytes(maxBlobBytes)
            check(sha256(backup) == original) { "Recovery backup is corrupt. No replacement was made." }
            if (expected[path] != original) tree.replaceReviewed(path, backup, expected[path])
            check(bytes(tree, path)?.let(::sha256) == original)
            expected[path] = original
        }
        check(hashes(tree) == expected)
        files.writeVerifiedJson("restore-$id.json", journal.put("phase", "recovered"))
        files.writeVerifiedJson(restoreFile, journal)
    }
}
