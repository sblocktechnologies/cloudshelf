package com.sblock.cloudshelf

import android.net.Uri
import android.os.Bundle
import android.provider.DocumentsContract
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.feature.sync.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

/** Debug-only provider probe. The manifest restricts external callers to DUMP
 * permission holders, such as the authorized shell. No source write action. */
class SaveAccessProbeActivity : ComponentActivity() {
    private var probeJob: Job? = null
    override fun onPause() { probeJob?.cancel(); super.onPause() }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) probeJob?.cancel()
    }
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val preferences = getSharedPreferences("save_access_probe", MODE_PRIVATE)
        fun selected(role: String): Uri? {
            val saved = preferences.getString(role, null)?.let(Uri::parse)
            return contentResolver.persistedUriPermissions.firstOrNull { grant ->
                grant.isReadPermission && grant.isWritePermission && (if (saved != null) grant.uri == saved else
                    runCatching { DocumentsContract.getTreeDocumentId(grant.uri) == "primary:Android/media/com.retroarch/RetroArch/$role/mGBA" }.getOrDefault(false))
            }?.uri
        }
        setContent {
            var states by remember { mutableStateOf(selected("states")) }
            var saves by remember { mutableStateOf(selected("saves")) }
            var basename by remember { mutableStateOf("Final Fantasy V Advance (Japan)") }
            var result by remember { mutableStateOf("No scan has run. Source files are read-only. No upload, restore, or game launch is available.") }
            var busy by remember { mutableStateOf(false) }
            val scope = rememberCoroutineScope()
            fun runProbe(action: suspend () -> String) {
                if (busy) return
                busy = true
                probeJob = scope.launch {
                    try { result = withContext(Dispatchers.IO) { action() } }
                    catch (cancelled: CancellationException) {
                        result = "Probe stopped. Inspect any retained request manifest before a retry. Source files were not written."
                        throw cancelled
                    }
                    catch (error: Exception) { result = "Needs attention: ${error.message}" }
                    finally { busy = false }
                }
            }
            val statePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
                if (uri != null) runCatching {
                    SafSaveTree.persistUserSelection(this, uri)
                    check(preferences.edit().putString("states", uri.toString()).commit()); states = uri
                }.onFailure { result = it.message.orEmpty() }
            }
            val savePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
                if (uri != null) runCatching {
                    SafSaveTree.persistUserSelection(this, uri)
                    check(preferences.edit().putString("saves", uri.toString()).commit()); saves = uri
                }.onFailure { result = it.message.orEmpty() }
            }
            fun copyBaseline(request: String) {
                val stateUri = states; val saveUri = saves
                if (stateUri == null || saveUri == null) { result = "Select the existing approved folders first."; return }
                runProbe {
                    val job = currentCoroutineContext()
                    val sources = linkedMapOf(
                        "plain-ffv" to SafSaveTree(this@SaveAccessProbeActivity, stateUri, saveUri, "Final Fantasy V Advance (Japan)"),
                        "encoded-ffv" to SafSaveTree(this@SaveAccessProbeActivity, stateUri, saveUri, "primary%3ADocuments%2FCloudShelf%2FCloudShelf%2FGames%2Fgba%2FFinal%20Fantasy%20V%20Advance%20(Japan)"),
                    )
                    val manifest = PrivateSaveBaseline(DurableFiles(File(noBackupFilesDir, "save-probe-baselines"))).copy(request, sources) { job.ensureActive() }
                    "Private baseline retained: ${manifest.getJSONArray("files").length()} files, request $request. Source files were only read. No upload or restore occurred."
                }
            }
            LaunchedEffect(Unit) { intent.getStringExtra("approvedBaselineRequest")?.let(::copyBaseline) }
            MaterialTheme {
                Surface(Modifier.fillMaxSize()) {
                    Column(Modifier.systemBarsPadding().padding(24.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text("CloudShelf save access test", style = MaterialTheme.typography.headlineSmall)
                        Text("Close content normally in RetroArch before this test. Select its existing mGBA states and saves folders, not its ROM folder. This probe only reads source files and stops work if it loses focus.")
                        OutlinedTextField(basename, { basename = it }, label = { Text("Exact game filename without extension") })
                        Button(onClick = { statePicker.launch(null) }, enabled = !busy) { Text(if (states == null) "Select existing state folder" else "State folder selected") }
                        Button(onClick = { savePicker.launch(null) }, enabled = !busy) { Text(if (saves == null) "Select existing battery folder" else "Battery folder selected") }
                        Button(enabled = states != null && saves != null && !busy, onClick = {
                            val stateUri = states!!; val saveUri = saves!!; val name = basename
                            runProbe {
                                val job = currentCoroutineContext()
                                val tree = SafSaveTree(this@SaveAccessProbeActivity, stateUri, saveUri, name)
                                fun scan(): JSONArray {
                                    val entries = JSONArray()
                                    tree.list().forEach { mapping ->
                                        job.ensureActive()
                                        val bytes = tree.read(mapping.path)?.verifiedBytes(64L shl 20) { job.ensureActive() } ?: error("A mapped save disappeared.")
                                        entries.put(JSONObject().put("mapping", mapping.path).put("slot", mapping.slot).put("role", mapping.role.wire).put("size", bytes.size).put("sha256", sha256(bytes)))
                                    }
                                    return entries
                                }
                                val before = scan(); val after = scan()
                                check(before.length() > 0) { "No mapped saves were found. Check the selected core folders and exact basename." }
                                check(before.toString() == after.toString()) { "Files changed during the scan. This is not a stable capture." }
                                val evidence = JSONObject().put("readOnly", true).put("files", before).put("stableTwoReads", true).put("normalCloseNotVerifiedByApp", true)
                                job.ensureActive()
                                File(noBackupFilesDir, "save-access-probe.json").writeText(evidence.toString(2))
                                "Read-only scan passed for ${before.length()} files. No save bytes were stored or changed. This does not prove that content closed or that restore is safe."
                            }
                        }) { Text(if (busy) "Reading…" else "Run read-only scan") }
                        Text("Private baseline copies retain both observed FFV filename namespaces separately. They do not prove game identity or core compatibility. Copies stay in app-private storage and are never pruned by this probe.")
                        Button(enabled = states != null && saves != null && !busy, onClick = { copyBaseline(UUID.randomUUID().toString()) }) { Text("Copy approved FFV private baseline") }
                        Text(result)
                    }
                }
            }
        }
    }
}
