package com.sblock.cloudshelf.feature.sync

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.CallSplit
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.WindowInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.ui.artwork.ArtworkImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.io.File

/** After a confirmation dialog closes, wait for this window to regain focus so a focus-guarded write can start. */
private suspend fun awaitFocus(window: WindowInfo) {
    withTimeoutOrNull(3_000) { snapshotFlow { window.isWindowFocused }.first { it } }
}

private fun localSlot(slot: String) = slot.replaceFirst(Regex("^[a-f0-9]{16}-"), "")

/** One saved version: what it holds, the server choice when devices disagree, and a guided restore. */
@Composable
internal fun GameSaveVersionPage(
    item: MediaItem,
    row: SaveVersionRow,
    binding: JSONObject?,
    runner: SaveActionRunner,
    window: WindowInfo,
    ask: (SavePrompt) -> Unit,
    onRecover: () -> Unit,
) {
    val context = LocalContext.current
    val app = context.applicationContext as CloudShelfApplication
    val coordinator = app.gameSaveSync
    val version = remember(row.operation) { runCatching { GameSaveVersion(row.record) }.getOrNull() }
    if (version == null) {
        Column(Modifier.fillMaxSize().padding(16.dp)) { SaveNoticeBanner(SaveNotice("This version's record can't be read. It stays in history.", true)) {} }
        return
    }
    val dataFiles = remember(version) { version.files.filter { it.mapping.role != SaveRole.THUMBNAIL } }
    val approved = remember(binding) { binding?.getJSONArray("basenames")?.let { list -> (0 until list.length()).map(list::getString) }.orEmpty() }
    val approvedCards = remember(binding) { binding?.optJSONArray("memoryCards")?.let { list -> (0 until list.length()).map(list::getString) }.orEmpty() }
    fun defaultSlot(file: CapturedFile): String = when (file.mapping.role) {
        SaveRole.STATE -> localSlot(file.mapping.slot).let { if (it == "auto" || it == "manual") it else it.removePrefix("number-").takeIf { n -> n.all(Char::isDigit) && n.isNotEmpty() } ?: "auto" }
        SaveRole.RTC -> "rtc"
        else -> file.mapping.path.substringAfterLast('.')
    }
    var source by remember(version) { mutableStateOf(dataFiles.first()) }
    var basename by remember(approved) { mutableStateOf(approved.singleOrNull().orEmpty()) }
    var slot by remember(version) { mutableStateOf(defaultSlot(dataFiles.first())) }
    var includePreview by remember(version) { mutableStateOf(true) }
    var review by remember(version) { mutableStateOf<String?>(null) }
    var restored by remember(version) { mutableStateOf(false) }
    var downloaded by remember(version) { mutableStateOf(false) }
    var image by remember(version) { mutableStateOf<File?>(null) }
    var heads by remember(version) { mutableStateOf(emptyList<Long>()) }
    // Battery, card and clock files restore from any device; a state needs this phone's core and version.
    var local by remember(version) { mutableStateOf<SaveCompatibility?>(null) }
    var localChecked by remember(version) { mutableStateOf(false) }
    LaunchedEffect(version) { local = coordinator.localCompatibility(item); localChecked = true }
    val sourceCompatibility = version.identity.compatibility
    val ownDevice = remember { runCatching { app.progressSync.session().device }.getOrNull() }
    val madeOn = saveDeviceLabel(version.record.optString("device"), ownDevice)  // Imported saves may name no device.
    val localNow = local
    val stateAllowed = localNow?.let(sourceCompatibility::stateRestorableInto) == true
    val canRestore = source.mapping.role != SaveRole.STATE || stateAllowed
    val restoreNote: String? = when {
        source.mapping.role != SaveRole.STATE -> if (madeOn == "this phone") null else "Made on $madeOn. In-game saves move between devices; your current save is backed up first."
        !localChecked -> "Checking this phone's core…"
        localNow == null -> "To restore a save state, CloudShelf needs this phone's core. Choose the cores folder under Saves > Advanced."
        !stateAllowed -> "This state was made on $madeOn by ${saveCoreDescription(sourceCompatibility)}. States only load in the same core and version, so it can't be restored here. Choose its in-game save instead, if it has one."
        !sourceCompatibility.verifiedFor(localNow) -> "Made on $madeOn with ${saveCoreDescription(sourceCompatibility)}, the same core and version as this phone. A state from another device can still fail to load. Your current save is backed up first."
        else -> null
    }
    suspend fun loadPreview(): Unit = withContext(Dispatchers.IO) {
        val outbox = app.progressSync.session().outbox
        version.files.firstOrNull { it.mapping.role == SaveRole.THUMBNAIL && it.stateHash == source.hash }?.let { preview ->
            val bytes = outbox.savedBlob(preview.hash, preview.size) ?: return@withContext
            val directory = File(app.cacheDir, "verified-save-previews").apply { check(isDirectory || mkdirs()) }
            val path = File(directory, preview.hash)
            path.writeBytes(bytes); image = path
        }
    }
    suspend fun download() {
        coordinator.downloadVersion(item.id, version.record.getString("operation"))
        downloaded = true
        loadPreview()
    }
    LaunchedEffect(version) {
        withContext(Dispatchers.IO) {
            val outbox = app.progressSync.session().outbox
            heads = runCatching { outbox.heads(version.record) }.getOrDefault(emptyList())
            downloaded = runCatching { version.files.all { outbox.savedBlob(it.hash, it.size) != null } }.getOrDefault(false)
        }
        if (downloaded) runCatching { loadPreview() }
    }
    val busy = runner.busy
    val target = if (basename.isEmpty()) null else runCatching { standardRestoreTarget(basename, source.mapping.role, slot) }.getOrNull()
    fun chooseOnServer() = ask(SavePrompt(
        "Keep this version on the server?",
        "Your other devices get this version of ${row.slotTitle}. Saves on this phone don't change, and every version stays in history.",
        "Keep this version",
    ) {
        runner.run("The server now keeps this version. Saves on this phone didn't change.") {
            withContext(Dispatchers.IO) { app.progressSync.session().chooseGame(item.id, version.record.getString("operation"), heads) }
        }
    })

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // The picture: the save's own screenshot when there is one, never presented as more than it is.
        Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(24.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
            Column {
                Box(Modifier.fillMaxWidth().height(180.dp).clip(RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp)), contentAlignment = Alignment.Center) {
                    if (image != null) {
                        AsyncImage(image, "Screenshot saved with this version", Modifier.fillMaxSize(), contentScale = ContentScale.Fit, onError = { image = null })
                    } else if (item.coverUrl != null) {
                        ArtworkImage(item.coverUrl, "Game cover", Modifier.fillMaxSize(), contentScale = ContentScale.Fit)
                    } else {
                        SaveIconBadge(Icons.Outlined.SportsEsports, SaveTone.NEUTRAL, 72)
                    }
                }
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(formatSaveTime(context, row.timeMs), Modifier.weight(1f), style = MaterialTheme.typography.titleMedium)
                        SaveStatusPill(row.status)
                    }
                    Text(
                        if (image != null) "Screenshot from this save. Its time isn't verified." else "Game cover. This version has no screenshot" + if (downloaded) "." else " on this phone yet.",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    dataFiles.forEach { file ->
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Icon(if (file.mapping.role == SaveRole.STATE) Icons.Outlined.Image else Icons.Outlined.Save, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text(saveRoleLabel(file.mapping.role), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                            Text(formatSaveSize(file.size), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    if (downloaded) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Icon(Icons.Outlined.DownloadDone, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.tertiary)
                        Text("On this phone and checked", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.tertiary)
                    } else OutlinedButton(onClick = { runner.run("Downloaded and checked. Nothing in RetroArch was changed.") { download() } }, enabled = !busy, modifier = Modifier.fillMaxWidth()) {
                        Icon(Icons.Outlined.Download, null); Spacer(Modifier.width(8.dp)); Text("Download to this phone")
                    }
                }
            }
        }
        SaveNoticeBanner(runner.notice) { runner.notice = null }

        if (row.needsAttention) SaveSection {
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                SaveIconBadge(Icons.AutoMirrored.Outlined.CallSplit, SaveTone.WARN, 40)
                Column(Modifier.weight(1f)) {
                    Text("Two devices saved different versions", style = MaterialTheme.typography.titleMedium)
                    Text("Choose which one the server keeps for ${row.slotTitle}. Both stay in history.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            Button(onClick = ::chooseOnServer, enabled = !busy && heads.isNotEmpty(), modifier = Modifier.fillMaxWidth()) { Text("Keep this version") }
        }

        RestoreSection(
            item = item,
            dataFiles = dataFiles,
            canRestore = canRestore,
            restoreNote = restoreNote,
            bound = binding != null,
            approved = approved,
            approvedCards = approvedCards,
            source = source,
            hasPreview = version.files.any { it.mapping.role == SaveRole.THUMBNAIL && it.stateHash == source.hash },
            onSource = { source = it; slot = defaultSlot(it); image = null; if (downloaded) runner.run { loadPreview() } },
            basename = basename,
            onBasename = { basename = it },
            slot = slot,
            onSlot = { slot = it },
            includePreview = includePreview,
            onIncludePreview = { includePreview = it },
            target = target,
            review = review,
            restored = restored,
            busy = busy,
            onPrepare = {
                ask(closedPrompt("Restoring") {
                    runner.run {
                        if (!downloaded) download()
                        review = coordinator.prepareRestore(item, version.record.getString("operation"), source.mapping.path, basename, slot, includePreview, true)
                    }
                })
            },
            onApply = {
                val prepared = review ?: return@RestoreSection
                ask(closedPrompt("Restoring") {
                    runner.run("Restored. Open the game in RetroArch to load it.") {
                        awaitFocus(window)
                        coordinator.applyRestore(item, prepared, true) { window.isWindowFocused }
                        restored = true
                    }
                })
            },
            onRecover = onRecover,
        )

        SaveExpandable("Details", icon = Icons.Outlined.Info) {
            if (!row.needsAttention && heads.isNotEmpty()) {
                Text("Make this the version your other devices get. Saves on this phone don't change.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedButton(onClick = ::chooseOnServer, enabled = !busy) { Text("Keep this version on the server") }
                HorizontalDivider()
            }
            SaveDetailLine("Version", version.record.getString("operation"))
            row.revision?.let { SaveDetailLine("Server revision", it.toString()) }
            SaveDetailLine("Game file", version.identity.content)
            SaveDetailLine("Made on", madeOn)
            SaveDetailLine("Core", saveCoreDescription(sourceCompatibility))
            version.files.forEach { file -> SaveDetailLine("${saveRoleLabel(file.mapping.role)} · ${formatSaveSize(file.size)}", "${file.mapping.path}\nSHA-256 ${file.hash}") }
        }
    }
}

@Composable
private fun RestoreSection(
    item: MediaItem,
    dataFiles: List<CapturedFile>,
    canRestore: Boolean,
    restoreNote: String?,
    bound: Boolean,
    approved: List<String>,
    approvedCards: List<String>,
    source: CapturedFile,
    hasPreview: Boolean,
    onSource: (CapturedFile) -> Unit,
    basename: String,
    onBasename: (String) -> Unit,
    slot: String,
    onSlot: (String) -> Unit,
    includePreview: Boolean,
    onIncludePreview: (Boolean) -> Unit,
    target: SaveMapping?,
    review: String?,
    restored: Boolean,
    busy: Boolean,
    onPrepare: () -> Unit,
    onApply: () -> Unit,
    onRecover: () -> Unit,
) {
    SaveSection {
        Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
            SaveIconBadge(if (canRestore) Icons.Outlined.SettingsBackupRestore else Icons.Outlined.Lock, if (restored) SaveTone.GOOD else if (canRestore) SaveTone.ACTIVE else SaveTone.NEUTRAL, 40)
            Column(Modifier.weight(1f)) {
                SaveSectionTitle(when {
                    restored -> "Restored"
                    review != null -> "Ready to restore"
                    !canRestore -> "Can't restore this file"
                    else -> "Restore to this phone"
                })
                Text(
                    when {
                        restored -> "Open the game in RetroArch to load it. You can undo this from the Saves page."
                        review != null -> "Your current save has been backed up. Nothing changes until you tap Restore now."
                        else -> "Your current save is backed up first, and you can undo the restore later."
                    },
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        if (!bound) {
            Text("Turn on backups for this game first. Restores use the same folders.", style = MaterialTheme.typography.bodyMedium)
            return@SaveSection
        }
        when {
            restored -> OutlinedButton(onClick = onRecover, enabled = !busy, modifier = Modifier.fillMaxWidth()) {
                Icon(Icons.AutoMirrored.Outlined.Undo, null); Spacer(Modifier.width(8.dp)); Text("Undo restore")
            }
            review != null -> {
                target?.let { DestinationLine(it) }
                Button(onClick = onApply, enabled = !busy, modifier = Modifier.fillMaxWidth().height(48.dp)) { Text("Restore now") }
                TextButton(onClick = onRecover, enabled = !busy, modifier = Modifier.fillMaxWidth()) { Text("Cancel restore") }
                Text("Games stay locked until you restore or cancel.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            else -> {
                if (dataFiles.size > 1) {
                    ChoiceLabel("What to restore")
                    Text("Pick one file. A save state never brings back its old in-game save or memory card.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    dataFiles.forEach { file ->
                        RadioRow(source == file, "${saveRoleLabel(file.mapping.role)} · ${formatSaveSize(file.size)}", file.mapping.path.substringAfterLast('/'), !busy) { onSource(file) }
                    }
                }
                when {
                    approved.isEmpty() -> Text("Add a save file name under Advanced on the Saves page first.", style = MaterialTheme.typography.bodyMedium)
                    approved.size > 1 -> {
                        ChoiceLabel("Save file on this phone")
                        approved.forEach { name -> RadioRow(name == basename, name, null, !busy) { onBasename(name) } }
                    }
                }
                when (source.mapping.role) {
                    SaveRole.STATE -> {
                        ChoiceLabel("Put it in")
                        val numbered = slot != "auto" && slot != "manual"
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            FilterChip(slot == "auto", { onSlot("auto") }, { Text("Auto save") }, enabled = !busy)
                            FilterChip(slot == "manual", { onSlot("manual") }, { Text("Default slot") }, enabled = !busy)
                            FilterChip(numbered, { if (!numbered) onSlot("1") }, { Text("Numbered") }, enabled = !busy)
                        }
                        if (numbered) OutlinedTextField(
                            slot, { value -> onSlot(value.filter(Char::isDigit).take(3)) },
                            label = { Text("Slot number") }, singleLine = true, enabled = !busy,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            modifier = Modifier.width(160.dp),
                        )
                        if (hasPreview) Row(verticalAlignment = Alignment.CenterVertically) {
                            Text("Also restore its screenshot", Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                            Switch(includePreview, onIncludePreview, enabled = !busy)
                        }
                    }
                    SaveRole.MEMORY_CARD -> {
                        val choices = approvedCards.filter { basename.isNotEmpty() && it.startsWith("$basename.") }.map { it.removePrefix("$basename.") }
                        if (choices.isNotEmpty()) {
                            ChoiceLabel("Memory card")
                            choices.forEach { card -> RadioRow(slot == card, "$basename.$card", null, !busy) { onSlot(card) } }
                        }
                    }
                    else -> Unit
                }
                if (target != null) DestinationLine(target)
                else if (basename.isNotEmpty()) Text("Choose a valid slot.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                restoreNote?.let {
                    Text(it, style = MaterialTheme.typography.bodySmall,
                        color = if (canRestore) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.error)
                }
                Button(onClick = onPrepare, enabled = !busy && canRestore && target != null && item.isCached, modifier = Modifier.fillMaxWidth().height(48.dp)) { Text("Restore this version") }
                if (!item.isCached) Text("Download the game to restore saves.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun ChoiceLabel(text: String) {
    Text(text, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 4.dp))
}

@Composable
private fun RadioRow(selected: Boolean, title: String, subtitle: String?, enabled: Boolean, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).selectable(selected, enabled = enabled, role = Role.RadioButton, onClick = onClick).padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioButton(selected, onClick = null, enabled = enabled)
        Spacer(Modifier.width(8.dp))
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
            subtitle?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
    }
}

@Composable
private fun DestinationLine(target: SaveMapping) {
    Surface(shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.surfaceContainerHighest, modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Outlined.SubdirectoryArrowRight, null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
            Column {
                Text("Goes to", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(target.path, style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace))
            }
        }
    }
}

/** Undo a completed restore, or finish one that was interrupted. Shows exactly which files change first. */
@Composable
internal fun GameRecoveryPage(
    review: GameSaveCoordinator.RecoveryReview,
    runner: SaveActionRunner,
    window: WindowInfo,
    ask: (SavePrompt) -> Unit,
    onDone: () -> Unit,
) {
    val coordinator = (LocalContext.current.applicationContext as CloudShelfApplication).gameSaveSync
    val busy = runner.busy
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(24.dp), color = SaveTone.ACTIVE.container().copy(alpha = .55f)) {
            Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    SaveIconBadge(Icons.Outlined.History, SaveTone.ACTIVE, 52)
                    Text("Undo the restore for ${review.title}", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                }
                Text(
                    if (review.targets.isEmpty()) "The restore didn't change any files. This just unlocks your games."
                    else "CloudShelf puts back the files from before the restore. Your current files are kept first, so nothing is lost.",
                    style = MaterialTheme.typography.bodyMedium,
                )
                Button(
                    onClick = {
                        ask(closedPrompt("Undoing a restore") {
                            runner.run("Restore undone. Your earlier save is back.") {
                                awaitFocus(window)
                                coordinator.recover(review, true) { window.isWindowFocused }
                                onDone()
                            }
                        })
                    },
                    enabled = !busy,
                    modifier = Modifier.fillMaxWidth().height(48.dp),
                ) { Icon(Icons.AutoMirrored.Outlined.Undo, null); Spacer(Modifier.width(8.dp)); Text("Undo restore") }
            }
        }
        SaveNoticeBanner(runner.notice) { runner.notice = null }
        if (review.targets.isNotEmpty()) SaveSection {
            SaveSectionTitle("Files that change")
            review.targets.forEach { (path, before) ->
                RecoveryFileRow(
                    if (before != null) Icons.Outlined.SettingsBackupRestore else Icons.Outlined.NoteAdd,
                    path.substringAfterLast('/'),
                    if (before != null) "Goes back to the file from before the restore"
                    else "Made by the restore. Removed only if CloudShelf can prove it made it; otherwise kept.",
                )
            }
        }
        SaveExpandable("Details", icon = Icons.Outlined.Info) {
            review.targets.forEach { (path, before) -> SaveDetailLine(path, before?.let { "Earlier file SHA-256 $it" } ?: "Kept unless its creation is verified") }
            review.hashes.forEach { (path, hash) -> SaveDetailLine("Now: $path", "SHA-256 $hash") }
        }
    }
}

@Composable
private fun RecoveryFileRow(icon: ImageVector, name: String, detail: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Column(Modifier.weight(1f)) {
            Text(name, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
