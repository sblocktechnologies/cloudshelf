package com.sblock.cloudshelf.feature.sync

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import org.json.JSONArray
import org.json.JSONObject

internal class SyncHttpException(val status: Int) : IOException(when (status) {
    401 -> "Save sync needs a valid server access token."
    403 -> "Save sync requires secure transport."
    409 -> "The server rejected a changed operation or revision. All local versions are retained."
    413, 507 -> "Save storage limit reached. All local versions are retained."
    else -> "Save sync could not complete (HTTP $status)."
})

/** Redirects are forbidden, including same-origin redirects. TLS uses Android's
 * normal certificate and hostname validation. No trust-all test mode exists. */
internal class SyncHttpTransport(
    origin: String,
    private val token: String,
    private val connection: (URL) -> HttpURLConnection = { it.openConnection() as HttpURLConnection },
    private val verifiedEncryptedConnection: Boolean = false,
) : SyncTransport {
    private val origin = origin.trimEnd('/')
    init { serverScope(origin); require(token.isNotBlank()); require(URL(origin).protocol == "https" || verifiedEncryptedConnection) { "Use HTTPS or a verified encrypted Tailnet connection for save sync." } }
    private fun request(method: String, path: String, body: ByteArray? = null, json: Boolean = false): ByteArray {
        val url = URL(origin + "/api/v1/sync/" + path)
        val conn = connection(url)
        check(conn.url == url) { "Sync transport changed origin." }
        try {
            conn.instanceFollowRedirects = false
            conn.connectTimeout = 15000; conn.readTimeout = 120000
            conn.requestMethod = method
            conn.setRequestProperty("Authorization", "Bearer $token")
            conn.setRequestProperty("Accept", if (json) "application/json" else "application/octet-stream")
            if (body != null) {
                conn.doOutput = true
                conn.setFixedLengthStreamingMode(body.size)
                conn.setRequestProperty("Content-Type", if (json) "application/json" else "application/octet-stream")
                conn.outputStream.use { it.write(body) }
            }
            val status = conn.responseCode
            if (status != 200) throw SyncHttpException(status)
            return conn.inputStream.verifiedBytes(64L shl 20)
        } finally { conn.disconnect() }
    }
    override fun putBlob(hash: String, bytes: ByteArray) {
        require(hash.matches(Regex("[a-f0-9]{64}")) && sha256(bytes) == hash)
        val ack = JSONObject(String(request("PUT", "blobs/$hash", bytes), Charsets.UTF_8))
        check(ack.getString("sha256") == hash) { "Invalid blob acknowledgment." }
    }
    override fun publish(record: JSONObject) = SyncAck.parse(JSONObject(String(request("POST", "records", record.toString().toByteArray(Charsets.UTF_8), true), Charsets.UTF_8)))
    override fun records(after: Long): JSONArray { require(after >= 0); return JSONArray(String(request("GET", "records?after=$after", json = true), Charsets.UTF_8)) }
    override fun getBlob(hash: String): ByteArray {
        require(hash.matches(Regex("[a-f0-9]{64}")))
        return request("GET", "blobs/$hash").also { check(sha256(it) == hash) { "Downloaded save failed verification." } }
    }
}
