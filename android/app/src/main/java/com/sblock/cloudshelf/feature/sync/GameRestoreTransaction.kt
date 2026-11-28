package com.sblock.cloudshelf.feature.sync

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

internal data class RestoreIdentity(val content: String, val compatibility: SaveCompatibility) {
    fun requireSameVerified(other: RestoreIdentity) {
        require(content.matches(Regex("[a-f0-9]{64}")) && content == other.content && compatibility.verifiedFor(other.compatibility)) {
            "The complete game package and installed core build must match this version. Unknown metadata cannot authorize restore."
        }
    }
    fun json() = JSONObject().put("content", content).put("compatibility", compatibility.json())
    companion object { fun parse(value: JSONObject) = RestoreIdentity(value.getString("content"), SaveCompatibility.parse(value.getJSONObject("compatibility"))) }
}

/** The coordinator holds its global mutex throughout every call here. The
 * global journal precedes all source writes. A review is immutable and cannot
 * authorize a different target, identity, or later local file set. */
internal class GameRestoreTransaction(private val global: DurableFiles, private val store: DurableFiles, private val key: String) {
    init { require(key.matches(Regex("[a-f0-9]{64}"))) }
    private val engine = SaveSafety(store)
    private fun protectionChain(): List<String> = try {
        val chain = mutableListOf<String>()
        var next = protectionReview()
        check(next != null || store.verifiedJson("restore.json")?.optString("phase") != "complete" || pending(global)?.getString("key") == key) {
            "Completed restore protection is missing. Launch remains blocked."
        }
        while (next != null) {
            check(next !in chain && chain.size < 10000) { "Restore protection chain is invalid. Launch remains blocked." }
            val plan = review(next)
            val journal = store.verifiedJson("restore-journal-$next.json") ?: error("Restore protection journal is missing. Launch remains blocked.")
            check(journal.getString("phase") == "complete") { "Restore protection cannot be verified." }
            val entries = journal.getJSONArray("entries")
            val paths = targets(next).map { it.path }
            check(paths.isNotEmpty() && paths.size == paths.distinct().size &&
                paths == (0 until entries.length()).map { entries.getJSONObject(it).getString("path") }) { "Restore protection targets cannot be verified." }
            verifyPredecessors(plan)
            val identity = RestoreIdentity.parse(plan.getJSONObject("identity"))
            identity.requireSameVerified(identity)
            chain += next
            next = plan.optString("previousProtection").takeIf(String::isNotEmpty)
        }
        chain
    } catch (error: Exception) {
        throw IllegalStateException("Restore protection chain cannot be verified. Launch and undo remain blocked.", error)
    }
    private fun verifyPredecessors(plan: JSONObject) {
        // The engine keeps the last recovered journal for crash retry. It need
        // not be the journal of the previous outstanding protection after undo.
        val engineId = plan.optString("previousJournal")
        // Old reviews used one reference for both purposes. Keep their strict
        // validation; do not infer a missing link in an already broken chain.
        val protectionId = if (plan.has("previousProtectionJournal")) plan.getString("previousProtectionJournal") else engineId
        val previous = plan.optString("previousProtection").takeIf(String::isNotEmpty)
        if (previous != null) {
            review(previous) // Validate the ID before using it in a private filename.
            val prior = store.verifiedJson("restore-journal-$previous.json") ?: error("Earlier restore journal is missing.")
            check(prior.getString("phase") == "complete" && protectionId == prior.getString("id")) { "Restore undo order cannot be verified." }
        } else {
            check(!plan.has("previousProtectionJournal") || protectionId.isEmpty()) { "Earlier restore protection is missing." }
        }
        if (engineId.isNotEmpty() && (previous == null || engineId != protectionId)) {
            require(UUID.fromString(engineId).toString() == engineId)
            val recovered = store.verifiedJson("restore-$engineId.json")
            check(recovered?.getString("id") == engineId && recovered.getString("phase") == "recovered") { "Earlier restore protection is missing." }
        } else {
            check(previous == null || engineId.isNotEmpty()) { "Restore engine predecessor is missing." }
        }
    }
    private fun verifyProspective(id: String, plan: JSONObject) {
        val chain = protectionChain()
        check(id !in chain && chain.size < 10000) { "Restore protection chain is invalid. No replacement was made." }
        verifyPredecessors(plan)
    }
    fun protectedIdentity(): RestoreIdentity? {
        val identities = protectionChain().map { RestoreIdentity.parse(review(it).getJSONObject("identity")) }
        return identities.firstOrNull()?.also { first -> identities.forEach(first::requireSameVerified) }
    }
    fun protectedTargets(): List<SaveMapping> {
        protectedIdentity() // A broken or conflicting identity anywhere in the chain blocks every launcher.
        return protectionChain().flatMap(::targets).distinct()
    }
    private fun review(id: String): JSONObject { require(UUID.fromString(id).toString() == id); return store.verifiedJson("review-$id.json") ?: error("Restore review is missing.") }
    fun prepare(tree: SaveTree, selected: List<CapturedFile>, source: RestoreIdentity, current: RestoreIdentity): String {
        requireClear(global); source.requireSameVerified(current)
        protectedIdentity()?.requireSameVerified(current)
        check(!engine.needsCloseConfirmation() && !engine.launchBlocked()) { "Confirm normal content closure and finish recovery first." }
        require(selected.isNotEmpty() && selected.size <= 256)
        val allowed = tree.allowedMappings().associateBy { it.path }
        require(selected.all { allowed[it.mapping.path] == it.mapping }) { "Every target needs an explicit local mapping." }
        val entries = JSONArray()
        selected.forEach { file ->
            val bytes = store.file(file.hash).inputStream().verifiedBytes(64L shl 20)
            check(bytes.size.toLong() == file.size && sha256(bytes) == file.hash) { "A staged save failed verification." }
            entries.put(JSONObject().put("path", file.mapping.path).put("slot", file.mapping.slot).put("role", file.mapping.role.wire)
                .put("statePath", file.mapping.statePath).put("hash", file.hash).put("size", file.size).put("stateHash", file.stateHash))
        }
        val id = UUID.randomUUID().toString()
        val previous = protectionReview()
        val plan = JSONObject().put("identity", source.json()).put("files", entries)
            .put("expected", JSONObject(engine.hashes(tree))).put("previousJournal", store.verifiedJson("restore.json")?.optString("id"))
            .put("previousProtection", previous)
            .put("previousProtectionJournal", previous?.let { store.verifiedJson("restore-journal-$it.json")!!.getString("id") }.orEmpty())
        verifyProspective(id, plan)
        store.writeVerifiedJson("review-$id.json", plan)
        return id
    }
    fun targets(id: String): List<SaveMapping> {
        val entries = review(id).getJSONArray("files")
        return (0 until entries.length()).map { index -> val f = entries.getJSONObject(index)
            SaveMapping(f.getString("path"), f.getString("slot"), SaveRole.entries.single { it.wire == f.getString("role") }, f.optString("statePath").takeIf(String::isNotEmpty))
        }
    }
    fun recoveryTargets(id: String): Map<String, String?> {
        val plan = review(id)
        val journal = store.verifiedJson("restore-journal-$id.json") ?: store.verifiedJson("restore.json")?.takeIf { it.getString("id") != plan.optString("previousJournal") } ?: return emptyMap()
        val entries = journal.getJSONArray("entries")
        return (0 until entries.length()).associate { index -> val entry = entries.getJSONObject(index); entry.getString("path") to entry.optString("before").takeIf(String::isNotEmpty) }
    }
    fun protectionReview(): String? = store.verifiedJson("restore-protection.json")?.optString("review")?.takeIf(String::isNotEmpty)
    fun apply(id: String, tree: SaveTree, current: RestoreIdentity) {
        requireClear(global)
        global.verifiedJson("restore-gate.json")?.takeIf { it.getString("key") == key && it.getString("review") == id }?.let {
            check(it.getString("phase") == "complete") { "This review was recovered. Make a fresh restore review." }
            return // Durable acknowledgment of this exact attempt, not a second write.
        }
        val review = review(id)
        RestoreIdentity.parse(review.getJSONObject("identity")).requireSameVerified(current)
        protectedIdentity()?.requireSameVerified(current)
        check(review.optString("previousProtection") == protectionReview().orEmpty() &&
            review.optString("previousJournal") == store.verifiedJson("restore.json")?.optString("id").orEmpty()) {
            "Another restore changed the protection chain. Make a fresh review."
        }
        verifyProspective(id, review) // Validate the full prospective chain before the gate or any source write.
        check(!engine.needsCloseConfirmation()) { "Content closure needs fresh confirmation." }
        val expected = hashes(review.getJSONObject("expected"))
        check(engine.hashes(tree) == expected) { "Local saves changed after review. No replacement was made." }
        val entries = review.getJSONArray("files")
        val selected = (0 until entries.length()).map { index ->
            val f = entries.getJSONObject(index)
            CapturedFile(SaveMapping(f.getString("path"), f.getString("slot"), SaveRole.entries.single { it.wire == f.getString("role") }, f.optString("statePath").takeIf(String::isNotEmpty)),
                f.getString("hash"), f.getLong("size"), f.optString("stateHash").takeIf(String::isNotEmpty))
        }
        global.writeVerifiedJson("restore-gate.json", JSONObject().put("key", key).put("review", id).put("phase", "prepared"))
        engine.restore(tree, selected, expected, compatibilityVerified = true) // Identity verified above, never a UI boolean.
        store.writeVerifiedJson("restore-journal-$id.json", store.verifiedJson("restore.json") ?: error("Restore journal is missing."))
        store.writeVerifiedJson("restore-protection.json", JSONObject().put("review", id))
        global.writeVerifiedJson("restore-gate.json", JSONObject().put("key", key).put("review", id).put("phase", "complete"))
    }
    fun recover(tree: SaveTree, reviewedCurrent: Map<String, String>, undoCompleted: Boolean) {
        val gate = global.verifiedJson("restore-gate.json")
        val id = if (gate != null && gate.getString("key") == key && gate.getString("phase") == "prepared") gate.getString("review")
            else { requireClear(global); check(undoCompleted); store.verifiedJson("restore-protection.json")?.getString("review") ?: error("No restored version can be undone.") }
        val review = review(id)
        protectionChain() // Ordered undo must not discard an unverifiable earlier protection.
        check(!engine.needsCloseConfirmation() && engine.hashes(tree) == reviewedCurrent) { "Confirm closure and review the current files again." }
        val currentJournal = store.verifiedJson("restore.json")
        val archived = store.verifiedJson("restore-journal-$id.json")
        val journal = archived ?: currentJournal?.takeIf { it.getString("id") != review.optString("previousJournal") }
        if (journal != null) {
            // Undo is a source-writing transaction too. Its outer gate must be
            // durable even when the original restore had already completed.
            global.writeVerifiedJson("restore-gate.json", JSONObject().put("key", key).put("review", id).put("phase", "prepared"))
            if (archived == null) store.writeVerifiedJson("restore-journal-$id.json", journal)
            if (currentJournal?.getString("id") != journal.getString("id")) {
                check(!engine.launchBlocked()) { "Another restore journal still needs recovery." }
                store.writeVerifiedJson("restore.json", journal)
            }
            // A completed write or recovery can lose its outer acknowledgment.
            if (store.verifiedJson("restore.json")!!.getString("phase") != "recovered") engine.recover(tree, reviewedCurrent, undoCompleted = true)
            store.writeVerifiedJson("restore-protection.json", JSONObject().put("review", review.optString("previousProtection")))
        }
        // If no new engine journal exists, the engine made no source writes.
        global.writeVerifiedJson("restore-gate.json", JSONObject().put("key", key).put("review", id).put("phase", "recovered"))
    }
    companion object {
        fun pending(global: DurableFiles): JSONObject? = try {
            global.verifiedJson("restore-gate.json")?.let { gate ->
                check(gate.getString("phase") in setOf("prepared", "complete", "recovered"))
                require(gate.getString("key").matches(Regex("[a-f0-9]{64}")))
                require(UUID.fromString(gate.getString("review")).toString() == gate.getString("review"))
                gate.takeIf { it.getString("phase") == "prepared" }
            }
        } catch (error: Exception) { throw IllegalStateException("Private restore journal needs recovery. Launch remains blocked.", error) }
        fun requireClear(global: DurableFiles) { check(pending(global) == null) { "Recover the interrupted save restore before launch or changing bindings." } }
        fun hashes(value: JSONObject): Map<String, String> = value.keys().asSequence().associateWith(value::getString)
    }
}
