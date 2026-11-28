package com.sblock.cloudshelf.feature.sync

import android.app.Activity
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.CallSplit
import androidx.compose.material.icons.automirrored.outlined.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.Undo
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

/** Everything the saves screen and the game page card show, read in one pass. */
internal data class SaveOverview(
    val binding: JSONObject?,
    val rows: List<SaveVersionRow>,
    val pendingTitle: String?,
    val gate: GameSaveCoordinator.RestoreGate,
    val syncEnabled: Boolean,
) {
    val conflicts = rows.filter { it.needsAttention }.map { it.slot }.distinct().size
    val latest = rows.mapNotNull { it.timeMs }.maxOrNull()
    val autoCapture = binding?.optBoolean("autoCapture", true) == true
}

internal suspend fun loadSaveOverview(app: CloudShelfApplication, item: MediaItem, replay: Boolean): SaveOverview {
    val coordinator = app.gameSaveSync
    if (replay) coordinator.replayCaptured()
    return withContext(Dispatchers.IO) {
        val enabled = app.progressSync.enabled()
        SaveOverview(
            binding = coordinator.binding(item.id),
            rows = coordinator.versions(item.id).map { SaveVersionRow(it, enabled) },
            pendingTitle = coordinator.pendingContent(),
            gate = coordinator.restoreGate(item.id),
            syncEnabled = enabled,
        )
    }
}

/** Runs one save action at a time and reports the outcome. Every action refreshes the screen afterwards. */
internal class SaveActionRunner(private val scope: CoroutineScope, private val refresh: suspend () -> Unit) {
    var busy by mutableStateOf(false)
        private set
    var notice by mutableStateOf<SaveNotice?>(null)

    fun run(success: String? = null, action: suspend () -> Unit) {
        if (busy) return
        busy = true
        notice = null
        scope.launch {
            try {
                action()
                refresh()
                success?.let { notice = SaveNotice(it, false) }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                notice = SaveNotice(error.message ?: "Save access needs attention.", true)
                runCatching { refresh() }
            } finally {
                busy = false
            }
        }
    }
}

private data class SaveHero(val icon: ImageVector, val tone: SaveTone, val title: String, val body: String)

private fun summary(overview: SaveOverview?, item: MediaItem, folderReady: Boolean): SaveHero = when {
    overview == null -> SaveHero(Icons.Outlined.Cloud, SaveTone.NEUTRAL, "Saves", "Checking backups…")
    overview.gate == GameSaveCoordinator.RestoreGate.INTERRUPTED -> SaveHero(Icons.Outlined.Warning, SaveTone.WARN, "Finish the restore", "A restore isn't finished. Games won't open until you finish or undo it. Nothing has been lost.")
    overview.pendingTitle != null -> SaveHero(Icons.Outlined.HourglassTop, SaveTone.WARN, "Waiting for RetroArch to close", "CloudShelf backs up ${overview.pendingTitle} once you confirm RetroArch closed normally.")
    overview.binding == null && !item.isCached -> SaveHero(Icons.Outlined.CloudOff, SaveTone.NEUTRAL, "Download to back up saves", "Saves are backed up once the game is on this phone." + if (overview.rows.isNotEmpty()) " Your saved versions are still here." else "")
    overview.binding == null && !folderReady -> SaveHero(Icons.Outlined.FolderOpen, SaveTone.ACTIVE, "Back up your saves", "Choose the RetroArch folder once. CloudShelf then finds this game's saves and backs them up every time you play.")
    overview.binding == null -> SaveHero(Icons.Outlined.CloudUpload, SaveTone.ACTIVE, "Ready to back up", "Backups start the next time you press Play. You can also start now.")
    !overview.autoCapture -> SaveHero(Icons.Outlined.PauseCircle, SaveTone.NEUTRAL, "Backups are paused", "Your saved versions are kept, but new saves aren't backed up.")
    overview.conflicts > 0 -> SaveHero(Icons.AutoMirrored.Outlined.CallSplit, SaveTone.WARN, "A save needs your choice", "Two devices saved different versions. Pick which one the server keeps.")
    else -> SaveHero(Icons.Outlined.CloudDone, SaveTone.GOOD, "Backups are on", "Saves are backed up when you start a game and when you leave RetroArch. Every version is kept.")
}

/** The game page entry: one tappable card that says how this game's saves are doing. */
@Composable
internal fun GameSavesCard(item: MediaItem) {
    val context = LocalContext.current
    val app = context.applicationContext as CloudShelfApplication
    val changes by app.progressSync.changes.collectAsStateWithLifecycle()
    var open by rememberSaveable(item.id) { mutableStateOf(false) }
    var overview by remember(item.id) { mutableStateOf<SaveOverview?>(null) }
    LaunchedEffect(item.id, item.isCached, changes, open) {
        if (!open) overview = runCatching { loadSaveOverview(app, item, replay = false) }.getOrNull() ?: overview
    }
    val hero = summary(overview, item, SafSaveTree.rememberedRetroArchRoot(context) != null)
    val subtitle = overview?.let { value ->
        when {
            value.binding != null && value.autoCapture && value.conflicts == 0 && value.gate != GameSaveCoordinator.RestoreGate.INTERRUPTED && value.pendingTitle == null ->
                listOfNotNull(
                    "${value.rows.size} ${if (value.rows.size == 1) "version" else "versions"}",
                    value.latest?.let { "last ${formatSaveTime(context, it)}" },
                    "upload off".takeIf { !value.syncEnabled },
                ).joinToString(" · ")
            value.binding == null && item.isCached && value.gate == GameSaveCoordinator.RestoreGate.CLEAR && value.pendingTitle == null -> "Backed up automatically when you play"
            else -> hero.body
        }
    } ?: hero.body
    Surface(
        onClick = { open = true },
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
        modifier = Modifier.fillMaxWidth().testTag("game-saves-card"),
    ) {
        Row(Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            SaveIconBadge(hero.icon, hero.tone, 40)
            Column(Modifier.weight(1f)) {
                Text(if (hero.title == "Backups are on" || overview == null) "Saves" else hero.title, style = MaterialTheme.typography.titleMedium)
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, "Open saves", tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
    if (open) GameSavesScreen(item) { open = false }
}

private sealed interface SavePage {
    data object Overview : SavePage
    data class Version(val row: SaveVersionRow) : SavePage
    data class Recovery(val review: GameSaveCoordinator.RecoveryReview) : SavePage
}

/**
 * Full-screen saves for one game. Pages share one window, so the restore and recovery focus guards
 * watch the same window the player confirmed in.
 */
@Composable
internal fun GameSavesScreen(item: MediaItem, close: () -> Unit) {
    val context = LocalContext.current
    val app = context.applicationContext as CloudShelfApplication
    val coordinator = app.gameSaveSync
    val scope = rememberCoroutineScope()
    var overview by remember(item.id) { mutableStateOf<SaveOverview?>(null) }
    var page by remember { mutableStateOf<SavePage>(SavePage.Overview) }
    var prompt by remember { mutableStateOf<SavePrompt?>(null) }
    var retroArchRoot by remember(item.id) { mutableStateOf(SafSaveTree.rememberedRetroArchRoot(context)) }
    var states by remember(item.id) { mutableStateOf<Uri?>(null) }
    var saves by remember(item.id) { mutableStateOf<Uri?>(null) }
    var names by remember(item.id) { mutableStateOf(coordinator.suggestedBasenames(item).joinToString("\n")) }
    var cards by remember(item.id) { mutableStateOf("") }
    var corePackage by rememberSaveable(item.id) { mutableStateOf<String?>(null) }
    suspend fun refresh() {
        val value = loadSaveOverview(app, item, replay = true)
        overview = value
        value.binding?.let { b ->
            states = Uri.parse(b.getString("states")); saves = Uri.parse(b.getString("saves"))
            names = b.getJSONArray("basenames").let { a -> (0 until a.length()).joinToString("\n") { a.getString(it) } }
            cards = b.optJSONArray("memoryCards")?.let { a -> (0 until a.length()).joinToString("\n") { a.getString(it) } }.orEmpty()
        }
    }
    val runner = remember { SaveActionRunner(scope) { refresh() } }
    LaunchedEffect(item.id) { runner.run { } }
    fun useRetroArchRoot(uri: Uri) {
        SafSaveTree.persistUserSelection(context, uri)
        val core = (item.details as? MediaDetails.Game)?.suggestedCore
        val folders = SafSaveTree.coreFolders(context, uri, core)
        retroArchRoot = uri
        states = folders.first
        saves = folders.second
        runner.notice = SaveNotice("RetroArch folder found. Backups can start.", false)
    }
    LaunchedEffect(item.id, retroArchRoot, overview?.binding) {
        if (overview != null && overview?.binding == null) retroArchRoot?.let { root -> runCatching { useRetroArchRoot(root) }; runner.notice = null }
    }
    val retroArchPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) try { useRetroArchRoot(uri) } catch (error: Exception) { runner.notice = SaveNotice(error.message ?: "RetroArch folder access was not saved.", true) }
    }
    val statePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) try { SafSaveTree.persistUserSelection(context, uri); states = uri } catch (error: Exception) { runner.notice = SaveNotice(error.message.orEmpty(), true) }
    }
    val savePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) try { SafSaveTree.persistUserSelection(context, uri); saves = uri } catch (error: Exception) { runner.notice = SaveNotice(error.message.orEmpty(), true) }
    }
    val corePicker = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val packageName = corePackage
        corePackage = null
        if (result.resultCode == Activity.RESULT_OK && packageName != null) {
            val uri = result.data?.data
            if (uri != null) try {
                CoreReadAccess.rememberSelection(context, packageName, uri)
                runner.notice = SaveNotice("Cores folder saved. CloudShelf checks the installed core at each backup and restore. Older saves stay unverified.", false)
            } catch (error: Exception) { runner.notice = SaveNotice(error.message.orEmpty(), true) }
        }
    }
    fun approvedNames() = names.lines().map(String::trim).filter(String::isNotEmpty)
    fun approvedCards() = cards.lines().map(String::trim).filter(String::isNotEmpty)
    fun bind(success: String) {
        val s = states ?: return
        val b = saves ?: return
        prompt = closedPrompt("Backing up") { runner.run(success) { coordinator.bind(item, s, b, approvedNames(), true, approvedCards()) } }
    }
    fun back() {
        if (runner.busy) return
        if (page == SavePage.Overview) close() else { runner.notice = null; page = SavePage.Overview }
    }
    Dialog(onDismissRequest = ::back, properties = DialogProperties(usePlatformDefaultWidth = false, dismissOnClickOutside = false, decorFitsSystemWindows = false)) {
        BackHandler(enabled = true, onBack = ::back)
        // A dialog window stays out of the camera cutout by default, which leaves a strip of the game page showing.
        val dialogWindow = (androidx.compose.ui.platform.LocalView.current.parent as? androidx.compose.ui.window.DialogWindowProvider)?.window
        SideEffect {
            dialogWindow?.let { w ->
                w.setDimAmount(0f)
                androidx.core.view.WindowCompat.setDecorFitsSystemWindows(w, false)
                w.setLayout(android.view.ViewGroup.LayoutParams.MATCH_PARENT, android.view.ViewGroup.LayoutParams.MATCH_PARENT)
                w.addFlags(android.view.WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or android.view.WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS)
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.P) {
                    w.attributes = w.attributes.apply { layoutInDisplayCutoutMode = android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES }
                }
            }
        }
        val window = androidx.compose.ui.platform.LocalWindowInfo.current
        Surface(Modifier.fillMaxSize().testTag("game-saves-screen"), color = MaterialTheme.colorScheme.background) {
            Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
                SaveTopBar(item, page, runner.busy, ::back)
                if (runner.busy) LinearProgressIndicator(Modifier.fillMaxWidth()) else Spacer(Modifier.height(4.dp))
                AnimatedContent(page, transitionSpec = { fadeIn() togetherWith fadeOut() }, label = "saves-page", modifier = Modifier.weight(1f)) { current ->
                    when (current) {
                        SavePage.Overview -> SavesOverview(
                            item = item,
                            overview = overview,
                            runner = runner,
                            folderReady = states != null && saves != null,
                            states = states,
                            saves = saves,
                            names = names,
                            onNames = { names = it },
                            cards = cards,
                            onCards = { cards = it },
                            onChooseRetroArch = { retroArchPicker.launch(retroArchRoot ?: SafSaveTree.retroArchPickerStart) },
                            onChooseStates = { statePicker.launch(states) },
                            onChooseSaves = { savePicker.launch(saves) },
                            onChooseCores = {
                                runner.run {
                                    val (packageName, intent) = coordinator.coreReadPicker(item)
                                    corePackage = packageName
                                    corePicker.launch(intent)
                                }
                            },
                            onBind = ::bind,
                            onConfirmClosed = { prompt = closedPrompt("Backing up") { runner.run("Thanks. Backups can continue.") { coordinator.confirmClosed(true) } } },
                            onCapture = { prompt = closedPrompt("Backing up") { runner.run("Backed up. Every slot was saved as a new version if it changed.") { coordinator.capture(item, true) } } },
                            onPause = {
                                prompt = SavePrompt("Pause backups?", "New saves for ${item.title} won't be backed up until you resume. Every saved version is kept.", "Pause backups") {
                                    runner.run("Backups paused. Your saved versions are kept.") { coordinator.disable(item.id) }
                                }
                            },
                            onTurnOnSync = { runner.run("Cloud sync is on.") { app.progressSync.setEnabled(true) } },
                            onRecover = { runner.run { page = SavePage.Recovery(coordinator.reviewRecovery(item.id)) } },
                            onVersion = { runner.notice = null; page = SavePage.Version(it) },
                        )
                        is SavePage.Version -> GameSaveVersionPage(item, current.row, overview?.binding, runner, window, ask = { prompt = it }, onRecover = {
                            runner.run { page = SavePage.Recovery(coordinator.reviewRecovery(item.id)) }
                        })
                        is SavePage.Recovery -> GameRecoveryPage(current.review, runner, window, ask = { prompt = it }, onDone = {
                            page = SavePage.Overview
                        })
                    }
                }
            }
        }
        prompt?.let { SavePromptDialog(it) { prompt = null } }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SaveTopBar(item: MediaItem, page: SavePage, busy: Boolean, back: () -> Unit) {
    TopAppBar(
        windowInsets = WindowInsets(0),
        navigationIcon = {
            IconButton(onClick = back, enabled = !busy) {
                if (page == SavePage.Overview) Icon(Icons.Outlined.Close, "Close") else Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back to saves")
            }
        },
        title = {
            Column {
                Text(
                    when (page) {
                        SavePage.Overview -> "Saves"
                        is SavePage.Version -> page.row.slotTitle
                        is SavePage.Recovery -> "Undo restore"
                    },
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
                Text(item.title, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        },
        colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background),
    )
}

@Composable
private fun SavesOverview(
    item: MediaItem,
    overview: SaveOverview?,
    runner: SaveActionRunner,
    folderReady: Boolean,
    states: Uri?,
    saves: Uri?,
    names: String,
    onNames: (String) -> Unit,
    cards: String,
    onCards: (String) -> Unit,
    onChooseRetroArch: () -> Unit,
    onChooseStates: () -> Unit,
    onChooseSaves: () -> Unit,
    onChooseCores: () -> Unit,
    onBind: (String) -> Unit,
    onConfirmClosed: () -> Unit,
    onCapture: () -> Unit,
    onPause: () -> Unit,
    onTurnOnSync: () -> Unit,
    onRecover: () -> Unit,
    onVersion: (SaveVersionRow) -> Unit,
) {
    val context = LocalContext.current
    val busy = runner.busy
    val hero = summary(overview, item, folderReady)
    val groups = remember(overview) { overview?.rows.orEmpty().groupBy { it.slot }.toList() }
    var expanded by remember { mutableStateOf(emptySet<String>()) }
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 32.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item(key = "hero") {
            Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(24.dp), color = hero.tone.container().copy(alpha = .55f)) {
                Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        SaveIconBadge(hero.icon, hero.tone, 52)
                        Column(Modifier.weight(1f)) {
                            Text(hero.title, style = MaterialTheme.typography.titleLarge)
                            if (overview?.binding != null && overview.rows.isNotEmpty()) Text(
                                "${overview.rows.size} ${if (overview.rows.size == 1) "version" else "versions"}" + (overview.latest?.let { " · last ${formatSaveTime(context, it)}" } ?: ""),
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    Text(hero.body, style = MaterialTheme.typography.bodyMedium)
                    if (overview != null) HeroAction(item, overview, folderReady, busy, onChooseRetroArch, onBind, onConfirmClosed, onCapture, onRecover)
                }
            }
        }
        item(key = "notice") { SaveNoticeBanner(runner.notice) { runner.notice = null } }
        if (overview?.gate == GameSaveCoordinator.RestoreGate.UNDO_AVAILABLE) item(key = "undo") {
            SaveSection {
                Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                    SaveIconBadge(Icons.Outlined.History, SaveTone.ACTIVE, 40)
                    Column(Modifier.weight(1f)) {
                        Text("You restored an older save", style = MaterialTheme.typography.titleMedium)
                        Text("You can undo it any time. Your newer save was kept.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                OutlinedButton(onClick = onRecover, enabled = !busy && overview?.pendingTitle == null, modifier = Modifier.fillMaxWidth()) {
                    Icon(Icons.AutoMirrored.Outlined.Undo, null); Spacer(Modifier.width(8.dp)); Text("Undo restore")
                }
            }
        }
        if (overview != null && !overview.syncEnabled) item(key = "sync") {
            SaveSection {
                Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.CloudOff, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("Cloud sync is off. Backups stay on this phone until you turn it on.", Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                    TextButton(onClick = onTurnOnSync, enabled = !busy) { Text("Turn on") }
                }
            }
        }
        item(key = "versions-title") {
            Row(Modifier.fillMaxWidth().padding(top = 8.dp, start = 4.dp, end = 4.dp), verticalAlignment = Alignment.Bottom) {
                SaveSectionTitle("Saved versions", Modifier.weight(1f))
                overview?.let { Text("${it.rows.size}", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        }
        if (overview != null && groups.isEmpty()) item(key = "empty") {
            SaveSection {
                Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                    SaveIconBadge(Icons.Outlined.SportsEsports, SaveTone.NEUTRAL, 40)
                    Text("No saves yet. Play the game and CloudShelf keeps each save when you leave RetroArch.", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        items(groups, key = { "slot-${it.first}" }) { (slot, rows) ->
            val open = slot in expanded
            val shown = if (open) rows else rows.take(3)
            Surface(Modifier.fillMaxWidth(), shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
                Column(Modifier.padding(vertical = 8.dp)) {
                    Row(Modifier.padding(start = 16.dp, end = 16.dp, top = 6.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(rows.first().slotTitle, style = MaterialTheme.typography.titleSmall)
                            rows.first().fileName?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis) }
                        }
                        if (rows.any { it.needsAttention }) SaveStatusPill(SaveStatus.NEEDS_CHOICE)
                    }
                    shown.forEach { row ->
                        Row(
                            Modifier.fillMaxWidth().clickable(enabled = !busy, onClickLabel = "Open version") { onVersion(row) }.padding(horizontal = 16.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Icon(if (SaveRole.STATE.wire in row.roles) Icons.Outlined.Image else Icons.Outlined.Save, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                            Text(formatSaveTime(context, row.timeMs), Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                            SaveStatusPill(row.status)
                            Icon(Icons.AutoMirrored.Outlined.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    if (rows.size > 3) TextButton(
                        onClick = { expanded = if (open) expanded - slot else expanded + slot },
                        modifier = Modifier.padding(horizontal = 8.dp),
                    ) { Text(if (open) "Show fewer" else "Show ${rows.size - 3} older") }
                }
            }
        }
        item(key = "how") {
            Spacer(Modifier.height(8.dp))
            SaveExpandable("How backups work", icon = Icons.Outlined.Info) {
                HowItWorksLine(Icons.Outlined.Inventory2, "Every version is kept. CloudShelf never deletes old saves.")
                HowItWorksLine(Icons.Outlined.Schedule, "Saves are backed up right before a game starts and when you leave RetroArch.")
                HowItWorksLine(Icons.Outlined.Lock, "RetroArch's files and settings are never changed by a backup. Play uses RetroArch's own auto-load and never restores from the server.")
                HowItWorksLine(Icons.Outlined.VerifiedUser, "A version can only be restored when CloudShelf knows which game file and core made it. A restore always backs up your current save first and can be undone.")
            }
        }
        item(key = "advanced") {
            SaveExpandable("Advanced", "Folders, file names, and core check", Icons.Outlined.Tune) {
                AdvancedRow(Icons.Outlined.FolderOpen, "RetroArch folder", if (folderReady) "Chosen" else "Not chosen", "Choose", !busy, onChooseRetroArch)
                AdvancedRow(Icons.Outlined.Folder, "Save states folder", if (states != null) "Chosen" else "Not chosen", "Choose", !busy, onChooseStates)
                AdvancedRow(Icons.Outlined.Folder, "In-game saves folder", if (saves != null) "Chosen" else "Not chosen", "Choose", !busy, onChooseSaves)
                OutlinedTextField(names, onNames, enabled = !busy, label = { Text("Save file names") }, supportingText = { Text("One per line, without the extension. Usually the game's file name.") }, minLines = 2, modifier = Modifier.fillMaxWidth())
                OutlinedTextField(cards, onCards, enabled = !busy, label = { Text("Memory card files (optional)") }, supportingText = { Text("Exact file names, one per line. Each must start with a save file name and end in srm, sav, mcr, mcd, mc, mpk, or ps2. A shared card is backed up whole.") }, minLines = 1, modifier = Modifier.fillMaxWidth())
                val binding = overview?.binding
                val edited = binding != null && (
                    states.toString() != binding.getString("states") || saves.toString() != binding.getString("saves") ||
                        names.lines().map(String::trim).filter(String::isNotEmpty) != binding.getJSONArray("basenames").strings() ||
                        cards.lines().map(String::trim).filter(String::isNotEmpty) != binding.optJSONArray("memoryCards").strings()
                    )
                if (edited) Button(
                    onClick = { onBind("Changes saved and a fresh backup taken.") },
                    enabled = !busy && states != null && saves != null && item.isCached && overview?.pendingTitle == null,
                    modifier = Modifier.fillMaxWidth(),
                ) { Text("Save changes") }
                HorizontalDivider()
                AdvancedRow(Icons.Outlined.Memory, "Check installed core", "Lets restores confirm the core matches. Read-only.", "Choose cores folder", !busy && item.isCached, onChooseCores)
                if (binding != null && overview?.autoCapture == true) {
                    HorizontalDivider()
                    TextButton(onClick = onPause, enabled = !busy && overview?.pendingTitle == null, colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) {
                        Icon(Icons.Outlined.PauseCircle, null); Spacer(Modifier.width(8.dp)); Text("Pause backups for this game")
                    }
                }
            }
        }
    }
}

@Composable
private fun HeroAction(
    item: MediaItem,
    overview: SaveOverview,
    folderReady: Boolean,
    busy: Boolean,
    onChooseRetroArch: () -> Unit,
    onBind: (String) -> Unit,
    onConfirmClosed: () -> Unit,
    onCapture: () -> Unit,
    onRecover: () -> Unit,
) {
    val modifier = Modifier.fillMaxWidth().height(48.dp)
    when {
        overview.gate == GameSaveCoordinator.RestoreGate.INTERRUPTED ->
            Button(onClick = onRecover, enabled = !busy && overview.pendingTitle == null, modifier = modifier) { Text("Review and finish") }
        overview.pendingTitle != null ->
            Button(onClick = onConfirmClosed, enabled = !busy, modifier = modifier) { Text("RetroArch is closed") }
        overview.binding == null && !item.isCached -> Unit
        overview.binding == null && !folderReady ->
            Button(onClick = onChooseRetroArch, enabled = !busy, modifier = modifier) { Icon(Icons.Outlined.FolderOpen, null); Spacer(Modifier.width(8.dp)); Text("Choose RetroArch folder") }
        overview.binding == null ->
            Button(onClick = { onBind("Backups are on. Your current saves were backed up.") }, enabled = !busy, modifier = modifier) { Text("Turn on backups") }
        !overview.autoCapture ->
            Button(onClick = { onBind("Backups resumed. Your current saves were backed up.") }, enabled = !busy && item.isCached, modifier = modifier) { Text("Resume backups") }
        else -> Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            FilledTonalButton(onClick = onCapture, enabled = !busy && item.isCached, modifier = modifier) { Icon(Icons.Outlined.Backup, null); Spacer(Modifier.width(8.dp)); Text("Back up now") }
            if (!item.isCached) Text("Download the game to back up now.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun HowItWorksLine(icon: ImageVector, text: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(icon, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
private fun AdvancedRow(icon: ImageVector, title: String, value: String, action: String, enabled: Boolean, onClick: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(icon, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Text(value, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        TextButton(onClick = onClick, enabled = enabled) { Text(action) }
    }
}
