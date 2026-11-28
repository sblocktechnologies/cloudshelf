package com.sblock.cloudshelf.feature.activity

import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.os.Process
import android.os.SystemClock
import android.provider.Settings
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.sblock.cloudshelf.MainActivity
import com.sblock.cloudshelf.data.ActivityKind
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ActivityTimerServiceAndroidTest {
    private fun waitUntil(timeoutMillis: Long = 12_000, condition: () -> Boolean): Boolean {
        val deadline = SystemClock.elapsedRealtime() + timeoutMillis
        while (SystemClock.elapsedRealtime() < deadline) {
            if (condition()) return true
            SystemClock.sleep(100)
        }
        return condition()
    }

    @Test fun foregroundTargetThenSettingsStopsTimerAfterGracePeriod() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val appOps = context.getSystemService(AppOpsManager::class.java)
        // A real-device test: it needs Usage Access granted by hand, so it skips where that isn't so.
        org.junit.Assume.assumeTrue(
            "Usage Access must be granted for the real-device foreground test",
            appOps.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), context.packageName) == AppOpsManager.MODE_ALLOWED,
        )
        ActivityTimerService.stop(context)
        assertTrue(waitUntil { ActivityTimerService.state.value == null })
        ActivityScenario.launch(MainActivity::class.java).use {
            try {
                ActivityTimerService.start(
                    context,
                    "disposable-foreground-monitor-fixture",
                    "Disposable timer fixture",
                    ActivityKind.PLAY,
                    context.packageName,
                )
                assertTrue(waitUntil { ActivityTimerService.state.value?.title == "Disposable timer fixture" })
                SystemClock.sleep(1_500)
                context.startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                assertTrue(
                    "The timer remained active after the monitored activity left the foreground",
                    waitUntil { ActivityTimerService.state.value == null },
                )
            } finally {
                ActivityTimerService.stop(context)
            }
        }
    }
}
