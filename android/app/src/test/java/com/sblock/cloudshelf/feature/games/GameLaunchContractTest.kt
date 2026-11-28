package com.sblock.cloudshelf.feature.games

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class GameLaunchContractTest {
    @Test fun dolphinUsesOfficialExportedMainActivity() {
        val launcher = gameLauncherContract("dolphin")
        assertEquals("Dolphin", launcher.displayName)
        assertEquals("org.dolphinemu.dolphinemu", launcher.packageName)
        assertEquals("org.dolphinemu.dolphinemu.ui.main.MainActivity", launcher.activityName)
        assertEquals("android.intent.action.VIEW", launcher.action)
        assertEquals(true, launcher.requiresContentUri)
    }

    @Test fun playLaunchUsesOfficialExportedActivity() {
        val launcher = gameLauncherContract("play")

        assertEquals("Play!", launcher.displayName)
        assertEquals("com.virtualapplications.play", launcher.packageName)
        assertEquals("com.virtualapplications.play.MainActivity", launcher.activityName)
        assertEquals("android.intent.action.VIEW", launcher.action)
        assertEquals(true, launcher.requiresContentUri)
        assertEquals("Play!", gameLauncherDisplayName("play"))
    }

    @Test fun retroArchLaunchDefaultPreservesPriorNightlyPackage() {
        val launcher = gameLauncherContract("retroarch")

        assertEquals("RetroArch", launcher.displayName)
        assertEquals(NIGHTLY_RETROARCH_PACKAGE, launcher.packageName)
        assertEquals("com.retroarch.browser.retroactivity.RetroActivityFuture", launcher.activityName)
        assertEquals("android.intent.action.VIEW", launcher.action)
        assertEquals(false, launcher.requiresContentUri)
    }

    @Test fun configuredRetroArchIsNeverSilentlyRedirected() {
        assertEquals(
            STABLE_RETROARCH_PACKAGE,
            selectedRetroArchContract(STABLE_RETROARCH_PACKAGE) { true }.packageName,
        )
        val error = assertThrows(IllegalStateException::class.java) {
            selectedRetroArchContract(STABLE_RETROARCH_PACKAGE) {
                it.packageName == NIGHTLY_RETROARCH_PACKAGE
            }
        }
        assertEquals("The configured RetroArch app is not available: $STABLE_RETROARCH_PACKAGE", error.message)
    }

    @Test fun unconfiguredSelectionRequiresResolvableExplicitActivity() {
        assertEquals(
            STABLE_RETROARCH_PACKAGE,
            selectedRetroArchContract(null) { it.packageName == STABLE_RETROARCH_PACKAGE }.packageName,
        )
        assertEquals(
            NIGHTLY_RETROARCH_PACKAGE,
            selectedRetroArchContract(null) { it.packageName == NIGHTLY_RETROARCH_PACKAGE }.packageName,
        )
        assertEquals(
            NIGHTLY_RETROARCH_PACKAGE,
            selectedRetroArchContract(null) { true }.packageName,
        )
    }

    @Test fun missingRetroArchActivityIsRejected() {
        val error = assertThrows(IllegalStateException::class.java) {
            selectedRetroArchContract(null) { false }
        }
        assertEquals("RetroArch is not installed (stable or 64-bit nightly)", error.message)
    }

    @Test fun unknownLauncherIsRejected() {
        assertThrows(IllegalStateException::class.java) { gameLauncherContract("unknown") }
    }
}
