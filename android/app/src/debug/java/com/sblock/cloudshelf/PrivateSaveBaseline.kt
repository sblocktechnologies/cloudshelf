package com.sblock.cloudshelf

import com.sblock.cloudshelf.feature.sync.DurableFiles
import com.sblock.cloudshelf.feature.sync.SaveTree
import com.sblock.cloudshelf.feature.sync.sha256
import com.sblock.cloudshelf.feature.sync.verifiedBytes
import org.json.JSONArray
import org.json.JSONObject

/** Debug-only source reads. No source replacement, removal, or network method
 * is called. Baselines and all distinct blobs are retained in noBackupFilesDir. */
internal class PrivateSaveBaseline(private val files: DurableFiles) {
    fun copy(request: String, sources: Map<String, SaveTree>, checkActive: () -> Unit = {}): JSONObject {
        require(java.util.UUID.fromString(request).toString() == request)
        val manifestName = "baseline-$request.json"
        checkActive()
        files.verifiedJson(manifestName)?.let { existing ->
            val entries = existing.getJSONArray("files")
            for (index in 0 until entries.length()) {
                val entry = entries.getJSONObject(index)
                val bytes = files.file(entry.getString("sha256")).inputStream().verifiedBytes(64L shl 20, checkActive)
                check(bytes.size.toLong() == entry.getLong("size") && sha256(bytes) == entry.getString("sha256"))
            }
            return existing
        }
        val captured = linkedMapOf<String, ByteArray>()
        val entries = JSONArray()
        var total = 0L
        sources.forEach { (namespace, tree) ->
            require(namespace.matches(Regex("[a-z0-9-]{1,64}")))
            val mappings = tree.list().sortedBy { it.path }
            require(mappings.size <= 256)
            val hashes = linkedMapOf<String, String>()
            mappings.forEach { mapping ->
                checkActive()
                val bytes = tree.read(mapping.path)?.verifiedBytes(64L shl 20, checkActive) ?: error("A source save disappeared.")
                total += bytes.size
                check(total <= 256L shl 20) { "Baseline copy is too large. Source saves were not changed." }
                val hash = sha256(bytes); hashes[mapping.path] = hash; captured[hash] = bytes
                entries.put(JSONObject().put("namespace", namespace).put("mapping", mapping.path).put("slot", mapping.slot)
                    .put("role", mapping.role.wire).put("size", bytes.size).put("sha256", hash))
            }
            check(tree.list().sortedBy { it.path } == mappings) { "Source save names changed." }
            mappings.forEach { mapping ->
                checkActive()
                val bytes = tree.read(mapping.path)?.verifiedBytes(64L shl 20, checkActive) ?: error("A source save disappeared.")
                check(sha256(bytes) == hashes[mapping.path]) { "Source saves changed during the copy. No baseline was published." }
            }
        }
        check(entries.length() > 0) { "No FFV saves were found in the approved folders." }
        captured.forEach { (hash, bytes) ->
            checkActive()
            if (!files.file(hash).exists()) files.write(hash, bytes)
            check(sha256(files.file(hash).inputStream().verifiedBytes(64L shl 20)) == hash)
        }
        val result = JSONObject().put("version", 1).put("request", request).put("sourceReadOnly", true)
            .put("stableTwoReads", true).put("sourceGameIdentityVerified", false).put("coreCompatibilityVerified", false)
            .put("normalCloseNotVerifiedByApp", true).put("files", entries)
        checkActive()
        files.writeVerifiedJson(manifestName, result)
        return result
    }
}
