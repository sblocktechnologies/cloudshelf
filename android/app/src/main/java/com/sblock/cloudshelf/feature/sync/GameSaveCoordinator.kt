package com.sblock.cloudshelf.feature.sync

import android.content.Context
import android.content.Intent
import android.net.Uri
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.data.download.GameStorage
import com.sblock.cloudshelf.data.download.hasFolderPicker
import com.sblock.cloudshelf.feature.games.packageResumedSince
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** All app-initiated RetroArch launches pass this coordinator. No resume callback
 * is evidence of closure. Captures only read the explicitly bound save folders. */
internal class GameSaveCoordinator(private val context: Context, private val sync: ProgressSync) {
    private val root = File(context.noBackupFilesDir, "game-save-sync")
    private val files = DurableFiles(root)
    private fun scope() = serverScope(sync.origin())
    private fun key(itemId: String) = sha256("${scope()}\n$itemId".toByteArray())
    private fun bindingKey(binding: JSONObject) = binding.getString("key").also { require(it.matches(Regex("[a-f0-9]{64}"))) }
    private fun transaction(binding: JSONObject) = GameRestoreTransaction(files, store(binding), bindingKey(binding))
    fun binding(itemId: String): JSONObject? = files.verifiedJson("binding-${key(itemId)}.json")
    private fun store(binding: JSONObject) = DurableFiles(File(root, bindingKey(binding)))
    private fun engine(binding: JSONObject) = SaveSafety(store(binding))
    private fun active() = files.verifiedJson("active.json")?.takeIf { it.getBoolean("active") }
    fun pendingContent(): String? = active()?.optString("title")

    enum class RestoreGate { CLEAR, UNDO_AVAILABLE, INTERRUPTED }
    /** Read-only, for display: an interrupted restore blocks every launch; a completed one can be undone. */
    fun restoreGate(itemId: String): RestoreGate = runCatching {
        if (GameRestoreTransaction.pending(files) != null) return@runCatching RestoreGate.INTERRUPTED
        val binding = binding(itemId) ?: return@runCatching RestoreGate.CLEAR
        when {
            engine(binding).launchBlocked() -> RestoreGate.INTERRUPTED
            transaction(binding).protectionReview() != null -> RestoreGate.UNDO_AVAILABLE
            else -> RestoreGate.CLEAR
        }
    }.getOrDefault(RestoreGate.INTERRUPTED)

    suspend fun fingerprint(item: MediaItem): String = withContext(Dispatchers.IO) {
        verifiedGamePackage(item.files) { file ->
            val uri = file.localUri?.let(Uri::parse) ?: error("Download every game file before enabling save capture.")
            require(uri.scheme == "content") { "A verified local content URI is required." }
            context.contentResolver.openInputStream(uri)
        }
    }
    fun suggestedBasenames(item: MediaItem): List<String> {
        val details = item.details as? MediaDetails.Game ?: return emptyList()
        val primary = item.files.firstOrNull { it.id == details.contentFileId } ?: item.primaryFile ?: return emptyList()
        return listOfNotNull(primary.name.substringBeforeLast('.'), primary.localUri?.let(Uri::parse)?.encodedPath?.substringAfterLast('/')?.substringBeforeLast('.'))
            .filter { safeSaveMapping(it) && '/' !in it }.distinct()
    }
    fun needsRetroArchFolder(itemId: String): Boolean = binding(itemId) == null && SafSaveTree.rememberedRetroArchRoot(context) == null && hasFolderPicker(context)

    /** Play turns backups on for an unbound game: the remembered RetroArch grant,
     * the launch core's folders, and the suggested basenames. A stable capture
     * seals the binding; nothing here claims a normal content close. */
    suspend fun bindDefault(item: MediaItem, intent: Intent) {
        if ((item.details as? MediaDetails.Game)?.launchType != "retroarch") return
        withContext(Dispatchers.IO) {
            if (binding(item.id) != null) return@withContext
            // Without a folder picker Android cannot grant the RetroArch folder,
            // so the game plays with RetroArch's own local saves and no backups.
            if (SafSaveTree.rememberedRetroArchRoot(context) == null && !hasFolderPicker(context)) return@withContext
            try {
                val root = SafSaveTree.rememberedRetroArchRoot(context) ?: error("Press Play on the game's page and choose the RetroArch folder once.")
                val (states, saves) = SafSaveTree.coreFolders(context, root, intent.getStringExtra("LIBRETRO")?.substringAfterLast('/'))
                mutex.withLock { bindLocked(item, states, saves, suggestedBasenames(item), emptyList(), normalClose = false) }
            } catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
            catch (error: Exception) {
                throw IllegalStateException("Save backups could not start, so the game was not opened. ${error.message ?: "Save access needs attention."} Open Saves on the game's page to fix it.", error)
            }
        }
    }
    suspend fun bind(item: MediaItem, states: Uri, saves: Uri, names: List<String>, confirmedClosed: Boolean, memoryCards: List<String> = emptyList()) = withContext(Dispatchers.IO) { mutex.withLock {
        require(confirmedClosed) { "Confirm that all RetroArch content is closed first." }
        bindLocked(item, states, saves, names, memoryCards, normalClose = true)
    } }
    private suspend fun bindLocked(item: MediaItem, states: Uri, saves: Uri, names: List<String>, memoryCards: List<String>, normalClose: Boolean) {
        GameRestoreTransaction.requireClear(files)
        if (!normalClose) sealPreviousSession()
        binding(item.id)?.let { check(transaction(it).protectedIdentity() == null) { "Undo the restored version before changing its save binding." } }
        check(active() == null) { "Confirm closure of the previous tracked content before changing bindings." }
        require((item.details as? MediaDetails.Game)?.launchType == "retroarch")
        require(states != saves && names.isNotEmpty() && names.size <= 16 && names.distinct().size == names.size)
        require(names.all { safeSaveMapping(it) && '/' !in it })
        require(memoryCards.size <= 32 && memoryCards.distinct().size == memoryCards.size)
        memoryCards.forEach { card ->
            val name = names.single { card.startsWith("$it.") }
            standardRestoreTarget(name, SaveRole.MEMORY_CARD, card.removePrefix("$name."))
        }
        fun overlaps(a: Uri, b: Uri): Boolean = a.authority == b.authority && runCatching {
            val left = SafSaveTree.documentId(a); val right = SafSaveTree.documentId(b)
            left == right || left.startsWith("$right/") || right.startsWith("$left/")
        }.getOrDefault(true)
        GameStorage(context).treeUri?.let { download -> require(!overlaps(states, download) && !overlaps(saves, download)) { "Save folders must be separate from the download tree." } }
        val value = JSONObject().put("key", key(item.id)).put("scope", scope()).put("itemId", item.id).put("title", item.title)
            .put("autoCapture", true).put("content", fingerprint(item)).put("states", states.toString()).put("saves", saves.toString()).put("basenames", JSONArray(names))
            .put("platform", (item.details as MediaDetails.Game).platformId).put("memoryCards", JSONArray(memoryCards))
        check(!engine(value).launchBlocked()) { "Recover this game's interrupted restore before changing its binding." }
        tree(value).list() // Verify the actual grants and complete mappings before binding.
        fun publish() {
            files.writeVerifiedJson("binding-history-${UUID.randomUUID()}.json", value)
            files.writeVerifiedJson("binding-${key(item.id)}.json", value)
        }
        val safety = engine(value)
        if (normalClose) {
            publish()
            safety.sessionToken()?.let { if (safety.needsCloseConfirmation()) safety.confirmClosed(it, true) }
            val token = safety.recordLaunchBaseline(tree(value))
            safety.confirmClosed(token, true)
            safety.sealStableCapture(token, captureBound(value).hashes())
        } else {
            // Capture before publishing. A failed first capture leaves the game
            // unbound, so the next Play retries instead of launching unprotected.
            val hashes = captureBound(value, backgrounded = true, deferReplay = true).hashes()
            publish()
            safety.sealStableCapture(safety.recordLaunchBaseline(hashes), hashes)
        }
    }
    private fun sealPreviousSession() {
        active()?.let { previous ->
            val previousBinding = files.verifiedJson("binding-${previous.getString("key")}.json")
                ?: error("The active game binding is unavailable; use the recovery controls before launching again.")
            completeBackgroundSession(previousBinding, previous)
        }
    }
    private fun tree(binding: JSONObject, targets: List<SaveMapping> = emptyList(), writable: Boolean = false, beforeWrite: () -> Unit = { error("A focused restore action is required.") }): SaveTree {
        val names = binding.getJSONArray("basenames").let { a -> (0 until a.length()).map(a::getString) }
        require(targets.all { target -> names.count { target.path.substringAfter('/').startsWith("$it.") } == 1 }) { "Every restore target must use one approved basename." }
        val delegates = names.map { name ->
            val prefix = "${sha256(name.toByteArray()).take(16)}-"
            val approvedCards = binding.optJSONArray("memoryCards") ?: JSONArray()
            val cards = (0 until approvedCards.length()).map(approvedCards::getString).filter { it.startsWith("$name.") }.map { filename ->
                standardRestoreTarget(name, SaveRole.MEMORY_CARD, filename.removePrefix("$name.")).let { it.copy(slot = it.slot.removePrefix(prefix)) }
            }
            val extra = targets.filter { it.path.substringAfter('/').startsWith("$name.") }.map { target ->
                require(target.slot.startsWith(prefix)); target.copy(slot = target.slot.removePrefix(prefix))
            }
            require(extra.all { target -> cards.none { it.path == target.path && it != target } }) { "The target does not match the approved card mapping." }
            val explicit = cards.filter { card -> extra.none { it.path == card.path } } + extra
            name to SafSaveTree(context, Uri.parse(binding.getString("states")), Uri.parse(binding.getString("saves")), name, explicit, beforeWrite)
        }
        return object : SaveTree {
            fun mappings(allowed: Boolean): List<SaveMapping> = delegates.flatMap { (name, tree) ->
                (if (allowed) tree.allowedMappings() else tree.list()).map { mapping -> mapping.copy(slot = "${sha256(name.toByteArray()).take(16)}-${mapping.slot}",
                    role = if (binding.getString("platform") == "psx" && mapping.role == SaveRole.BATTERY && mapping.path.endsWith(".srm")) SaveRole.MEMORY_CARD else mapping.role) }
            }.also { check(it.map { m -> m.path.lowercase(java.util.Locale.ROOT) }.distinct().size == it.size) { "Save aliases overlap." } }
            override fun list() = mappings(false)
            override fun allowedMappings() = mappings(true)
            fun delegate(path: String) = delegates.single { (_, tree) -> tree.allowedMappings().any { it.path == path } }.second
            override fun read(path: String) = delegate(path).read(path)
            override fun replace(path: String, bytes: ByteArray) { error("A reviewed replacement is required.") }
            override fun replaceReviewed(path: String, bytes: ByteArray, expected: String?) { check(writable); beforeWrite(); delegate(path).replaceReviewed(path, bytes, expected) }
            override fun replaceWithCreationEvidence(path: String, bytes: ByteArray, expected: String?, created: (JSONObject) -> Unit) {
                check(writable); beforeWrite(); delegate(path).replaceWithCreationEvidence(path, bytes, expected, created)
            }
            override fun removeCreated(path: String, evidence: JSONObject, expected: String) { check(writable); beforeWrite(); delegate(path).removeCreated(path, evidence, expected) }
            override fun remove(path: String) { check(writable); delegate(path).remove(path) }
        }
    }
    private fun bindings() = root.listFiles().orEmpty().filter { it.name.matches(Regex("binding-[a-f0-9]{64}\\.json")) }.map { files.verifiedJson(it.name) ?: error("A save binding disappeared.") }
    private fun requireSeparateRestoredBindings(current: JSONObject?) {
        val others = bindings()
        fun location(binding: JSONObject, field: String): String {
            val uri = Uri.parse(binding.getString(field))
            require(uri.authority == "com.android.externalstorage.documents") { "Separate restore paths require system-storage folder mappings." }
            val id = SafSaveTree.documentId(uri)
            return (if (id.startsWith("home:")) "primary:Documents" + id.removePrefix("home:").let { if (it.isEmpty()) "" else "/$it" } else id).lowercase(java.util.Locale.ROOT)
        }
        for (owner in others) {
            if (current != null && bindingKey(owner) == bindingKey(current)) continue
            val transaction = transaction(owner)
            val targets = transaction.protectedTargets()
            if (targets.isEmpty()) continue
            requireNotNull(current) { "Another game has protected restored saves. Approve separate save mappings for this game, or undo that restore first." }
            val names = current.getJSONArray("basenames").let { a -> (0 until a.length()).map { a.getString(it).lowercase(java.util.Locale.ROOT) } }
            for (target in targets) {
                val ownerFolder = location(owner, if (target.path.startsWith("states/")) "states" else "saves")
                val sameFolder = listOf("states", "saves").any { location(current, it) == ownerFolder }
                val filename = target.path.substringAfter('/').lowercase(java.util.Locale.ROOT)
                check(!sameFolder || target.role != SaveRole.MEMORY_CARD && names.none { filename.startsWith("$it.") }) {
                    "Another restored version protects this save path or shared card folder. Undo that restore before using this game."
                }
            }
        }
    }
    suspend fun launch(item: MediaItem, intent: Intent, start: suspend () -> Unit) = mutex.withLock {
        val startedAt = android.os.SystemClock.elapsedRealtime()
        fun trace(stage: String) = android.util.Log.i("CloudShelfGameLaunch", "$stage ${android.os.SystemClock.elapsedRealtime() - startedAt}ms")
        trace("acquired")
        var recorded: Pair<JSONObject, JSONObject>? = null
        withContext(Dispatchers.IO) {
        // This marker is global, not server-scoped, so switching server cannot
        // bypass an interrupted restore. Production restore will own it.
        GameRestoreTransaction.requireClear(files)
        trace("recovery-checked")
        val retroArch = (item.details as? MediaDetails.Game)?.launchType == "retroarch"
        val binding = if (retroArch) binding(item.id) else null
        sealPreviousSession()
        trace("previous-session-complete")
        requireSeparateRestoredBindings(binding)
        if (!retroArch) return@withContext
        binding ?: return@withContext
        val protection = transaction(binding).protectedIdentity()
        if (!binding.optBoolean("autoCapture", true) && protection == null) return@withContext
        // Binding already re-read and hashed every local package byte. Rebuild
        // that identity from the download-verified catalog instead of rereading
        // a large ROM on every widget or detail-screen launch.
        val content = declaredGamePackage(item.files)
        trace("content-identified")
        val coreIdentity = installedCoreIdentity(context, item, intent)
        trace("core-identified")
        protection?.requireSameVerified(RestoreIdentity(content, coreIdentity))
        check(content == binding.getString("content")) { "The game package changed. Review its save binding before launch." }
        val engine = engine(binding); val tree = tree(binding)
        check(!engine.launchBlocked())
        var launchBaseline: Map<String, String>? = null
        if (engine.sessionToken() != null) {
            check(!engine.needsCloseConfirmation()) { "Confirm the previous content closed normally first." }
            val stable = engine.stableCapture()
            val packageName = intent.component?.packageName
            val directEmulatorUse = stable == null || packageName == null || packageResumedSince(context, packageName, stable.sealedAt)
            launchBaseline = if (directEmulatorUse) {
                // No trusted post-session capture, or RetroArch was launched
                // directly afterward. Seal current bytes before hand-off.
                captureBound(binding, RestoreIdentity(content, coreIdentity), deferReplay = true).hashes()
            } else stable.hashes
            trace(if (directEmulatorUse) "prelaunch-captured" else "stable-capture-reused")
        }
        val token = launchBaseline?.let(engine::recordLaunchBaseline) ?: engine.recordLaunchBaseline(tree)
        trace("baseline-recorded")
        val launch = JSONObject().put("active", true).put("handedOff", false).put("key", bindingKey(binding)).put("title", item.title).put("token", token)
            .put("compatibility", coreIdentity.json()).put("content", binding.getString("content"))
        store(binding).writeVerifiedJson("launch.json", launch)
        files.writeVerifiedJson("active.json", launch)
        recorded = binding to launch
        }
        trace("launch-recorded")
        currentCoroutineContext().ensureActive()
        start() // Keep the global mutex through the actual activity hand-off.
        trace("activity-started")
        withContext(kotlinx.coroutines.NonCancellable + Dispatchers.IO) {
            recorded?.let { (binding, launch) ->
                store(binding).writeVerifiedJson("launch.json", launch.put("handedOff", true))
                files.writeVerifiedJson("active.json", launch)
                sync.schedule()
            }
        }
    }
    suspend fun confirmClosed(confirmed: Boolean) = withContext(Dispatchers.IO) { mutex.withLock {
        require(confirmed) { "Returning to CloudShelf does not prove normal content closure." }
        val active = active() ?: return@withLock
        val binding = files.verifiedJson("binding-${active.getString("key")}.json") ?: error("The active save binding is unavailable.")
        engine(binding).confirmClosed(active.getString("token"), true)
        files.writeVerifiedJson("active.json", active.put("active", false))
    } }
    suspend fun remove(itemId: String, action: suspend () -> Unit) = mutex.withLock {
        require(itemId.isNotBlank())
        withContext(Dispatchers.IO) { check(active() == null) { "Close tracked content normally before removing a game download, including after a server switch." } }
        action()
    }
    suspend fun disable(itemId: String) = withContext(Dispatchers.IO) { mutex.withLock {
        check(active() == null) { "Confirm tracked content closure before disabling capture." }
        GameRestoreTransaction.requireClear(files)
        val binding = binding(itemId) ?: return@withLock
        check(transaction(binding).protectedIdentity() == null) { "Undo the restored version before disabling its protection." }
        binding.put("autoCapture", false)
        files.writeVerifiedJson("binding-history-${UUID.randomUUID()}.json", binding)
        files.writeVerifiedJson("binding-${key(itemId)}.json", binding)
    } }
    suspend fun captureBackgrounded(itemId: String): Boolean = withContext(Dispatchers.IO) { mutex.withLock {
        val binding = binding(itemId) ?: return@withLock false
        if (!binding.optBoolean("autoCapture", true)) return@withLock false
        val active = active() ?: return@withLock false
        if (active.getString("key") != bindingKey(binding)) return@withLock false
        completeBackgroundSession(binding, active)
        true
    } }

    private fun completeBackgroundSession(binding: JSONObject, active: JSONObject) {
        val captured = captureBound(binding, backgrounded = true)
        engine(binding).sealBackgroundCapture(active.getString("token"), captured.hashes())
        files.writeVerifiedJson("active.json", active.put("active", false))
    }

    suspend fun capture(item: MediaItem, confirmedClosed: Boolean) = withContext(Dispatchers.IO) { mutex.withLock {
        require(confirmedClosed)
        GameRestoreTransaction.requireClear(files)
        check(active() == null) { "Confirm closure of the tracked content first." }
        val binding = binding(item.id) ?: error("Select the existing save folders first.")
        check(fingerprint(item) == binding.getString("content")) { "The game package changed. Review the binding; no source saves were changed." }
        val engine = engine(binding)
        val token = engine.sessionToken() ?: engine.recordLaunchBaseline(tree(binding))
        if (engine.needsCloseConfirmation()) engine.confirmClosed(token, true)
        val intent = com.sblock.cloudshelf.feature.games.GameActions(context).prepareForSave(item).getOrNull()
        captureBound(binding, intent?.let { RestoreIdentity(binding.getString("content"), installedCoreIdentity(context, item, it)) })
    } }
    private fun captureBound(binding: JSONObject, observed: RestoreIdentity? = null, backgrounded: Boolean = false, deferReplay: Boolean = false): SaveCapture {
        check(binding.getString("scope") == scope())
        if (!deferReplay) replayCapturedUnlocked()
        // Reserve a full bounded capture plus its metadata. Never make room by
        // pruning old versions. The outbox has a separate per-server quota.
        val retainedBytes = java.nio.file.Files.walk(root.toPath()).use { paths ->
            paths.filter { java.nio.file.Files.isRegularFile(it) }.mapToLong { java.nio.file.Files.size(it) }.sum()
        }
        check(retainedBytes <= (2L shl 30) - (257L shl 20)) { "Private captured-save storage is full. Existing versions were not pruned." }
        val id = UUID.randomUUID().toString()
        val sequence = (files.verifiedJson("capture-sequence.json")?.getLong("sequence") ?: 0) + 1
        check(sequence > 0)
        files.writeVerifiedJson("capture-sequence.json", JSONObject().put("sequence", sequence))
        // This context is durable before a complete capture manifest can exist.
        // An interrupted outbox enqueue can thus resume without source access.
        val intent = JSONObject().put("scope", scope()).put("sequence", sequence).put("capture", id)
            .put("itemId", binding.getString("itemId")).put("content", binding.getString("content")).put("platform", binding.getString("platform"))
            .put("next", 0).put("queued", false)
        store(binding).writeVerifiedJson("capture-context-$id.json", intent)
        val captured = if (backgrounded) engine(binding).captureBackgrounded(tree(binding), id) else engine(binding).capture(tree(binding), id)
        val launch = store(binding).verifiedJson("launch.json")
        val session = store(binding).verifiedJson("session.json")
        val capturedIdentity = observed ?: launch?.takeIf { backgrounded }?.let {
            RestoreIdentity(it.getString("content"), SaveCompatibility.parse(it.getJSONObject("compatibility")))
        }
        if (capturedIdentity != null && launch?.optBoolean("handedOff") == true && launch.getString("token") == session?.getString("token") &&
            launch.getString("content") == capturedIdentity.content && SaveCompatibility.parse(launch.getJSONObject("compatibility")).verifiedFor(capturedIdentity.compatibility)) {
            val baseline = session.getJSONObject("baseline")
            val changed = captured.files.filter { it.mapping.role != SaveRole.THUMBNAIL && baseline.optString(it.mapping.path) != it.hash }.map { it.mapping.slot }.distinct()
            store(binding).writeVerifiedJson("capture-context-$id.json", intent.put("knownSlots", JSONArray(changed)).put("compatibility", capturedIdentity.compatibility.json()))
        }
        if (!deferReplay) replayCapturedUnlocked()
        return captured
    }
    suspend fun replayCaptured() = withContext(Dispatchers.IO) { mutex.withLock { replayCapturedUnlocked() } }
    private fun replayCapturedUnlocked() {
        val work = root.listFiles().orEmpty().filter { it.isDirectory && it.name.matches(Regex("[a-f0-9]{64}")) }.flatMap { directory ->
            val store = DurableFiles(directory)
            directory.listFiles().orEmpty().filter { it.name.startsWith("capture-context-") }.map { file -> Triple(store, file.name, store.verifiedJson(file.name)!!) }
        }.filter { (_, _, intent) -> intent.getString("scope") == scope() && !intent.getBoolean("queued") }.sortedBy { it.third.getLong("sequence") }
        for ((store, name, intent) in work) {
            // A failed, unstable capture has no sealed manifest. Never queue its
            // partial reads. Keep its private evidence without pruning it.
            val capture = store.verifiedJson("capture-${intent.getString("capture")}.json") ?: continue
            val entries = capture.getJSONArray("files")
            val groups = (0 until entries.length()).map(entries::getJSONObject).groupBy { it.getString("slot") }.entries.toList()
            val next = intent.getInt("next"); check(next in 0..groups.size)
            for (index in next until groups.size) {
                val (slot, group) = groups[index]
                val refs = JSONArray(); val blobs = linkedMapOf<String, ByteArray>()
                group.forEach { file ->
                    val hash = file.getString("hash"); val bytes = store.file(hash).inputStream().verifiedBytes(64L shl 20)
                    check(sha256(bytes) == hash && bytes.size.toLong() == file.getLong("size")); blobs[hash] = bytes
                    refs.put(JSONObject().put("mapping", file.getString("path")).put("role", file.getString("role")).put("sha256", hash)
                        .put("size", file.getLong("size")).put("stateSha256", file.opt("stateHash")))
                }
                // A selected package is not proof of an old slot's producer.
                // Preserve launch observations separately, never certify them.
                val knownSlots = intent.optJSONArray("knownSlots") ?: JSONArray()
                val verified = (0 until knownSlots.length()).any { knownSlots.getString(it) == slot }
                val compatibility = if (verified) intent.getJSONObject("compatibility") else JSONObject().put("platform", intent.getString("platform")).put("disc", "unverified-import")
                    .put("package", "unknown").put("packageVersion", "unknown").put("core", "unknown").put("coreVersion", "unknown").put("coreBuild", "unknown").put("architecture", "unknown")
                sync.session().queueGame(JSONObject().put("kind", "game").put("itemId", intent.getString("itemId")).put("content", intent.getString("content"))
                    .put("slot", slot).put("compatibility", compatibility).put("files", refs), blobs)
                store.writeVerifiedJson(name, intent.put("next", index + 1))
            }
            store.writeVerifiedJson(name, intent.put("queued", true))
        }
    }
    private fun compatibility(item: MediaItem, intent: Intent): JSONObject {
        return installedCoreIdentity(context, item, intent).json()
    }
    suspend fun coreReadPicker(item: MediaItem): Pair<String, Intent> = withContext(Dispatchers.IO) {
        val launch = com.sblock.cloudshelf.feature.games.GameActions(context).prepareForSave(item).getOrThrow()
        val packageName = launch.component?.packageName ?: error("Choose the RetroArch app first.")
        packageName to CoreReadAccess.picker(context, packageName)
    }
    suspend fun downloadVersion(itemId: String, operation: String): GameSaveVersion = sync.downloadGameVersion(itemId, operation)
    /** This phone's emulator identity for the restore screen, or null while it can't be read. Read-only. */
    suspend fun localCompatibility(item: MediaItem): SaveCompatibility? = withContext(Dispatchers.IO) {
        runCatching { restoreIdentity(item).compatibility }.getOrNull()
    }
    private suspend fun restoreIdentity(item: MediaItem): RestoreIdentity {
        val intent = com.sblock.cloudshelf.feature.games.GameActions(context).prepareForSave(item).getOrThrow()
        return RestoreIdentity(fingerprint(item), installedCoreIdentity(context, item, intent))
    }
    suspend fun prepareRestore(item: MediaItem, operation: String, sourcePath: String, basename: String, slot: String, preview: Boolean, confirmedClosed: Boolean): String = withContext(Dispatchers.IO) { mutex.withLock {
        require(confirmedClosed); check(active() == null); GameRestoreTransaction.requireClear(files)
        val binding = binding(item.id) ?: error("Approve the existing game save folders first.")
        requireSeparateRestoredBindings(binding)
        val approved = binding.getJSONArray("basenames")
        require((0 until approved.length()).any { approved.getString(it) == basename })
        val record = versions(item.id).single { it.getJSONObject("record").getString("operation") == operation }.getJSONObject("record")
        val version = GameSaveVersion(record)
        val current = restoreIdentity(item)
        require(version.identity.content == current.content) { "This version belongs to a different game package." }
        // The restore protection and every later launch check this phone's own emulator identity.
        check(current.compatibility.verifiedFor(current.compatibility)) {
            "CloudShelf can't identify this phone's RetroArch core yet. Choose the cores folder under Saves > Advanced first."
        }
        require(current.content == binding.getString("content"))
        val source = version.files.single { it.mapping.path == sourcePath }
        val target = standardRestoreTarget(basename, source.mapping.role, slot)
        if (source.mapping.role == SaveRole.MEMORY_CARD && slot !in setOf("srm", "sav")) {
            val cards = binding.optJSONArray("memoryCards") ?: JSONArray()
            require((0 until cards.length()).any { cards.getString(it) == target.path.substringAfter('/') }) { "Approve this exact card filename in the save binding first." }
        }
        val selected = version.select(sourcePath, target, preview)
        requireCrossDeviceRestorable(version.identity.compatibility, current.compatibility, selected.map { it.mapping.role })
        val store = store(binding)
        selected.forEach { file ->
            val bytes = sync.session().outbox.savedBlob(file.hash, file.size) ?: error("Download and verify this version before restore review.")
            if (!store.exists(file.hash)) {
                val used = java.nio.file.Files.walk(root.toPath()).use { paths -> paths.filter { java.nio.file.Files.isRegularFile(it) }.mapToLong { java.nio.file.Files.size(it) }.sum() }
                check(used + bytes.size <= 2L shl 30) { "Private save storage is full. No versions were pruned." }
                store.write(file.hash, bytes)
            }
        }
        // Preserve the current observed slots in the outbox before any restore.
        captureBound(binding)
        // The review records this phone's identity: the restored files are protected for this emulator.
        transaction(binding).prepare(tree(binding, selected.map { it.mapping }, true), selected, current, current)
    } }
    suspend fun applyRestore(item: MediaItem, review: String, confirmedClosed: Boolean, sourceAccessAllowed: () -> Boolean) = withContext(Dispatchers.IO) { mutex.withLock {
        require(confirmedClosed); check(active() == null)
        val binding = binding(item.id) ?: error("The restore binding is missing.")
        requireSeparateRestoredBindings(binding)
        val transaction = transaction(binding)
        transaction.apply(review, tree(binding, transaction.targets(review), true) { check(sourceAccessAllowed()) { "Restore lost focus. Review recovery before launch." } }, restoreIdentity(item))
        sync.changed()
    } }
    data class RecoveryReview(val key: String, val review: String, val title: String, val hashes: Map<String, String>, val targets: Map<String, String?>)
    suspend fun reviewRecovery(itemId: String): RecoveryReview = withContext(Dispatchers.IO) { mutex.withLock {
        check(active() == null) { "Confirm normal closure of tracked content first." }
        val pending = GameRestoreTransaction.pending(files)
        val binding = if (pending != null) files.verifiedJson("binding-${pending.getString("key")}.json") else
            binding(itemId)?.takeIf { transaction(it).protectionReview() != null } ?: bindings().firstOrNull { transaction(it).protectionReview() != null }
        requireNotNull(binding) { "The saved recovery binding is unavailable." }
        val transaction = transaction(binding)
        val review = pending?.getString("review") ?: transaction.protectionReview() ?: error("No restore needs recovery or undo.")
        RecoveryReview(bindingKey(binding), review, binding.getString("title"), engine(binding).hashes(tree(binding, transaction.targets(review), true)), transaction.recoveryTargets(review))
    } }
    suspend fun recover(review: RecoveryReview, confirmedClosed: Boolean, sourceAccessAllowed: () -> Boolean) = withContext(Dispatchers.IO) { mutex.withLock {
        require(confirmedClosed); check(active() == null)
        require(review.key.matches(Regex("[a-f0-9]{64}")))
        val binding = files.verifiedJson("binding-${review.key}.json") ?: error("Recovery binding is unavailable.")
        val transaction = transaction(binding)
        val pending = GameRestoreTransaction.pending(files)
        check((pending?.getString("review") ?: transaction.protectionReview()) == review.review) { "Recovery changed. Review it again." }
        val safety = engine(binding)
        safety.sessionToken()?.let { if (safety.needsCloseConfirmation()) safety.confirmClosed(it, true) }
        transaction.recover(tree(binding, transaction.targets(review.review), true) { check(sourceAccessAllowed()) { "Recovery lost focus. Review it again before launch." } }, review.hashes, undoCompleted = true)
        sync.changed()
    } }
    fun versions(itemId: String): List<JSONObject> = sync.session().outbox.gameVersions(itemId)
    companion object { private val mutex = Mutex() }
}
