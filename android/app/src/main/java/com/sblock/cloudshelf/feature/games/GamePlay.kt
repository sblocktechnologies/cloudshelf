package com.sblock.cloudshelf.feature.games

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.feature.activity.rememberTimerPermissionAction
import com.sblock.cloudshelf.feature.sync.SafSaveTree
import com.sblock.cloudshelf.widget.RecentlyOpenedStore
import kotlinx.coroutines.launch

/**
 * The one Play path for the game page and the shelf: the one-time RetroArch folder grant, the timer
 * and Usage Access checks, then the save-protected launch. Every caller gets the same save backups.
 */
@Composable
internal fun rememberGamePlay(onMessage: (String) -> Unit, state: GameOperationState = remember { GameOperationState() }): (MediaItem) -> Unit {
    val context = LocalContext.current
    val actions = remember { GameActions(context.applicationContext) }
    val gameSaveSync = (context.applicationContext as CloudShelfApplication).gameSaveSync
    val scope = rememberCoroutineScope()
    val withTimerPermission = rememberTimerPermissionAction()
    val withRetroArchUsageAccess = rememberRetroArchUsageAccessAction(onMessage)
    var awaitingFolder by remember { mutableStateOf<MediaItem?>(null) }
    fun beginLaunch(item: MediaItem) {
        if (!state.tryStart(GameOperation.LAUNCH)) return
        scope.launch {
            try {
                actions.launch(item)
                    .onSuccess { RecentlyOpenedStore.record(context, item) }
                    .onFailure { onMessage(it.message ?: "Could not launch game") }
            } finally {
                state.finish(GameOperation.LAUNCH)
            }
        }
    }
    fun play(item: MediaItem) = withTimerPermission {
        if ((item.details as? MediaDetails.Game)?.launchType == "retroarch") withRetroArchUsageAccess { beginLaunch(item) }
        else beginLaunch(item)
    }
    val folderPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        val item = awaitingFolder
        awaitingFolder = null
        if (uri != null && item != null) try {
            SafSaveTree.persistRetroArchRoot(context, uri)
            play(item)
        } catch (error: Exception) {
            onMessage(error.message ?: "RetroArch folder access was not saved.")
        }
    }
    return { item ->
        if ((item.details as? MediaDetails.Game)?.launchType == "retroarch" && gameSaveSync.needsRetroArchFolder(item.id)) {
            // One-time Android grant. Every later game is backed up on Play without setup.
            onMessage("Choose the RetroArch folder once. CloudShelf then backs up every game's saves when you play.")
            awaitingFolder = item
            folderPicker.launch(SafSaveTree.retroArchPickerStart)
        } else play(item)
    }
}
