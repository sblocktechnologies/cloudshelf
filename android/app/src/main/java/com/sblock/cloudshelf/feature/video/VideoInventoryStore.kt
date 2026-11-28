package com.sblock.cloudshelf.feature.video

import android.content.Context
import android.util.AtomicFile
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest

/** Revision-keyed metadata, retained independently of network availability. No media bytes. */
class VideoInventoryStore(context: Context) {
    private val directory = File(context.filesDir, "video-inventories")
    private fun file(id: String, sha: String): AtomicFile {
        val key = MessageDigest.getInstance("SHA-256").digest("$id\u0000$sha".toByteArray()).joinToString("") { "%02x".format(it) }
        return AtomicFile(File(directory, "$key.json"))
    }
    fun save(id: String, json: String) {
        val sha = JSONObject(json).optString("fileSha256")
        if (sha.isBlank()) return
        directory.mkdirs()
        val target = file(id, sha)
        val output = target.startWrite()
        try { output.write(json.toByteArray()); target.finishWrite(output) } catch (error: Exception) { target.failWrite(output); throw error }
    }
    fun load(id: String, sha: String): String? = runCatching { file(id, sha).openRead().bufferedReader().use { it.readText() } }.getOrNull()
}
