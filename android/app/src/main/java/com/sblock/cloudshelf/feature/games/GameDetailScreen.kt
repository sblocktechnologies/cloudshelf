package com.sblock.cloudshelf.feature.games

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.data.download.GameStorage
import com.sblock.cloudshelf.ui.collection.formatDownloadEstimate
import com.sblock.cloudshelf.ui.collection.kindLabel
import com.sblock.cloudshelf.ui.collection.openVerb
import com.sblock.cloudshelf.ui.collection.openVerbIcon
import com.sblock.cloudshelf.ui.collection.rememberDownloadEstimate
import com.sblock.cloudshelf.ui.detail.DetailAction
import com.sblock.cloudshelf.ui.detail.DetailSection
import com.sblock.cloudshelf.ui.detail.DetailStatus
import com.sblock.cloudshelf.ui.detail.MediaDetailLayout
import com.sblock.cloudshelf.ui.detail.languageDisplayName
import com.sblock.cloudshelf.ui.detail.sizeFact
import com.sblock.cloudshelf.ui.detail.storedFact
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
fun GameDetailScreen(
    item: MediaItem,
    onBack: () -> Unit,
    onChooseStorage: (downloadAfterSelection: Boolean) -> Unit,
    onMessage: (String) -> Unit,
    related: List<MediaItem> = emptyList(),
    onRelated: (MediaItem) -> Unit = {},
    onActivity: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val actions = remember { GameActions(context.applicationContext) }
    val scope = rememberCoroutineScope()
    val details = item.details as? MediaDetails.Game
    val retroArch = details?.launchType == "retroarch"
    val downloadEstimate = rememberDownloadEstimate(item)
    var configureCore by remember { mutableStateOf(false) }
    val operationState = remember(item.id) { GameOperationState() }
    val play = rememberGamePlay(onMessage, operationState)
    fun remove() {
        if (!operationState.tryStart(GameOperation.REMOVE)) return
        scope.launch {
            try {
                actions.remove(item.id)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Throwable) {
                onMessage(error.message ?: "Could not remove game")
            } finally {
                operationState.finish(GameOperation.REMOVE)
            }
        }
    }
    val downloading = item.downloadState in setOf(DownloadState.DOWNLOADING, DownloadState.VERIFYING, DownloadState.QUEUED)
    MediaDetailLayout(
        item = item,
        onBack = onBack,
        byline = kindLabel(item),
        primary = if (item.isCached) {
            DetailAction(
                label = when (operationState.active) {
                    GameOperation.LAUNCH -> "Opening…"
                    GameOperation.REMOVE -> "Removing…"
                    null -> openVerb(item.kind)
                },
                icon = openVerbIcon(item.kind),
                enabled = !operationState.isActive,
            ) { play(item) }
        } else {
            DetailAction(
                label = if (item.downloadState == DownloadState.ERROR) "Retry download" else "Download",
                icon = Icons.Outlined.Download,
                enabled = !downloading,
            ) { if (GameStorage(context).treeUri == null) onChooseStorage(true) else actions.download(item.id) }
        },
        status = when (item.downloadState) {
            DownloadState.VERIFYING -> DetailStatus("Verifying files…", progress = item.downloadProgress)
            DownloadState.QUEUED -> DetailStatus("Waiting to download…", progress = item.downloadProgress)
            DownloadState.DOWNLOADING -> DetailStatus(
                buildString {
                    append("Downloading ${(item.downloadProgress.coerceIn(0f, 1f) * 100).toInt()}%")
                    downloadEstimate?.let { append(" · ${formatDownloadEstimate(it)}") }
                },
                progress = item.downloadProgress,
            )
            DownloadState.ERROR -> DetailStatus(item.downloadError ?: "Download failed", isError = true)
            else -> null
        },
        more = listOfNotNull(
            DetailAction("RetroArch app and core", Icons.Outlined.Tune) { configureCore = true }.takeIf { retroArch },
            DetailAction("Download folder", Icons.Outlined.Folder) { onChooseStorage(false) },
            DetailAction("Remove download", Icons.Outlined.Delete, enabled = !operationState.isActive, destructive = true) { remove() }
                .takeIf { item.isCached },
        ),
        facts = listOfNotNull(
            details?.platformName?.let { "Platform" to it },
            details?.language?.let { "Language" to languageDisplayName(it) },
            details?.launchType?.let { "Plays in" to gameLauncherDisplayName(it) },
            sizeFact(item),
            storedFact(item),
        ),
        related = related,
        onRelated = onRelated,
        onActivity = onActivity,
        sections = {
            if (retroArch) DetailSection("Saves") { com.sblock.cloudshelf.feature.sync.GameSavesCard(item) }
        },
    )
    if (configureCore && details != null) CoreDialog(context, details, { configureCore = false })
}

@Composable
private fun CoreDialog(context: Context, details: MediaDetails.Game, dismiss: () -> Unit) {
    val preferences = remember { context.getSharedPreferences("cloudshelf_settings", Context.MODE_PRIVATE) }
    val availableLaunchers = remember {
        retroArchContracts().filter { launcher ->
            Intent(launcher.action)
                .setComponent(ComponentName(launcher.packageName, launcher.activityName))
                .resolveActivity(context.packageManager) != null
        }
    }
    var core by remember { mutableStateOf(preferences.getString("core_${details.platformId}", details.suggestedCore).orEmpty()) }
    var packageName by remember {
        val preferred = preferences.getString(RETROARCH_PACKAGE_PREFERENCE, null)
        val selected = runCatching {
            selectedRetroArchContract(preferred) { candidate -> availableLaunchers.any { it.packageName == candidate.packageName } }
        }.getOrNull()
        mutableStateOf(selected?.packageName ?: availableLaunchers.singleOrNull()?.packageName.orEmpty())
    }
    AlertDialog(
        onDismissRequest = dismiss,
        icon = { Icon(Icons.Outlined.Tune, null) },
        title = { Text("${details.platformName} in RetroArch") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                if (availableLaunchers.isNotEmpty()) {
                    Text("Open with", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    availableLaunchers.forEach { launcher ->
                        val label = if (launcher.packageName == STABLE_RETROARCH_PACKAGE) "RetroArch" else "RetroArch 64-bit nightly"
                        Row(
                            Modifier.fillMaxWidth().clip(MaterialTheme.shapes.small)
                                .selectable(packageName == launcher.packageName, role = Role.RadioButton) { packageName = launcher.packageName }
                                .padding(vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(selected = packageName == launcher.packageName, onClick = null)
                            Spacer(Modifier.width(12.dp))
                            Text(label)
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                }
                OutlinedTextField(
                    core, { core = it },
                    label = { Text("Core") },
                    supportingText = { Text("The core file RetroArch uses for this system. Usually leave it as is.") },
                    singleLine = true,
                )
            }
        },
        confirmButton = {
            TextButton(onClick = {
                preferences.edit()
                    .putString("core_${details.platformId}", core.trim())
                    .also { editor -> if (packageName.isNotBlank()) editor.putString(RETROARCH_PACKAGE_PREFERENCE, packageName) }
                    .apply()
                dismiss()
            }) { Text("Save") }
        },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } },
    )
}

internal enum class GameOperation { LAUNCH, REMOVE }

internal class GameOperationState {
    var active by mutableStateOf<GameOperation?>(null)
        private set

    val isActive: Boolean get() = active != null

    fun tryStart(operation: GameOperation): Boolean {
        if (isActive) return false
        active = operation
        return true
    }

    fun finish(operation: GameOperation) {
        if (active == operation) active = null
    }
}
