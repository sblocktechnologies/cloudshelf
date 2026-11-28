package com.sblock.cloudshelf.feature.activity

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Restores only a timer the user explicitly started before the device restart. */
class ActivityTimerBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == Intent.ACTION_BOOT_COMPLETED) ActivityTimerService.restoreAfterBoot(context)
    }
}
