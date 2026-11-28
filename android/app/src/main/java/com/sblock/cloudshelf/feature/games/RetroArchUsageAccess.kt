package com.sblock.cloudshelf.feature.games

import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Process
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext

internal fun hasUsageAccess(context: Context): Boolean {
    val appOps = context.getSystemService(AppOpsManager::class.java)
    val mode = if (Build.VERSION.SDK_INT >= 29) {
        appOps.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), context.packageName)
    } else {
        @Suppress("DEPRECATION")
        appOps.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), context.packageName)
    }
    return mode == AppOpsManager.MODE_ALLOWED
}

/** Conservative check for a direct emulator launch after CloudShelf sealed the
 * prior session. Missing access or an invalid timestamp forces a fresh capture. */
internal fun packageResumedSince(context: Context, packageName: String, since: Long): Boolean {
    if (!hasUsageAccess(context) || since <= 0L) return true
    val now = System.currentTimeMillis()
    if (since > now) return true
    val events = context.getSystemService(android.app.usage.UsageStatsManager::class.java).queryEvents(since, now)
    val event = android.app.usage.UsageEvents.Event()
    while (events.hasNextEvent()) {
        events.getNextEvent(event)
        if (event.packageName == packageName && event.eventType == android.app.usage.UsageEvents.Event.ACTIVITY_RESUMED) return true
    }
    return false
}

/** Opens Android's one-time Usage Access screen, then continues the pending launch. */
@Composable
internal fun rememberRetroArchUsageAccessAction(
    onNotGranted: (String) -> Unit,
): ((() -> Unit) -> Unit) {
    val context = LocalContext.current
    val currentOnNotGranted by rememberUpdatedState(onNotGranted)
    var pending by remember { mutableStateOf<(() -> Unit)?>(null) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        val action = pending
        pending = null
        if (hasUsageAccess(context)) action?.invoke()
        else currentOnNotGranted("Allow usage access for CloudShelf to stop tracking when RetroArch closes or goes to the background.")
    }
    return remember(context, launcher) {
        { action ->
            if (hasUsageAccess(context)) {
                action()
            } else {
                pending = action
                val appSettings = Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS, Uri.parse("package:${context.packageName}"))
                launcher.launch(
                    appSettings.takeIf { it.resolveActivity(context.packageManager) != null }
                        ?: Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS),
                )
            }
        }
    }
}
