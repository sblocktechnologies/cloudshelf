package com.sblock.cloudshelf.feature.sync

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.view.accessibility.AccessibilityNodeInfo
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.CoreReadAccessProbeActivity
import com.sblock.cloudshelf.core.model.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

@RunWith(AndroidJUnit4::class)
class CoreReadAccessAndroidTest {
    @Test fun actualPickerGrantReadsAnotherUidCoreAndRevocationFailsClosed() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val fixture = "com.sblock.cloudshelf.debug.test"
        val data = context.packageManager.getApplicationInfo(fixture, 0).dataDir
        val core = "$data/cores/fixture_libretro_android.so"
        val item = MediaItem(id = "core-test", libraryId = "games", kind = MediaKind.GAME, title = "Synthetic game", summary = null, description = null, artwork = emptyMap(), sortTitle = "Synthetic game",
            details = MediaDetails.Game("gba", "GBA", "retroarch", "rom", "fixture_libretro_android.so"),
            files = listOf(MediaFile("rom", "rom", 0, "fixture.gba", "fixture.gba", "application/octet-stream", 1, "a".repeat(64), "https://fixture.invalid")))
        val launch = Intent().setComponent(ComponentName(fixture, "not-launched")).putExtra("LIBRETRO", core)
        context.getSharedPreferences("core-read-access", Context.MODE_PRIVATE).edit().remove(fixture).commit()
        assertEquals("unknown", installedCoreIdentity(context, item, launch).coreBuild)
        val automation = InstrumentationRegistry.getInstrumentation().uiAutomation
        automation.serviceInfo = automation.serviceInfo.apply { flags = flags or AccessibilityServiceInfo.FLAG_REPORT_VIEW_IDS }
        var grant: Uri? = null
        try {
            ActivityScenario.launch(CoreReadAccessProbeActivity::class.java).use { scenario ->
                scenario.onActivity { it.choose(fixture) }
                // API 26 DocumentsUI accepts EXTRA_INITIAL_URI for the exact cores root.
                var lastScreen = ""
                val deadline = System.currentTimeMillis() + 20000
                while (System.currentTimeMillis() < deadline) {
                    val root = automation.rootInActiveWindow
                    val nodes = mutableListOf<AccessibilityNodeInfo>()
                    fun visit(node: AccessibilityNodeInfo?) { if (node == null) return; nodes += node; for (i in 0 until node.childCount) visit(node.getChild(i)) }
                    visit(root)
                    lastScreen = nodes.joinToString(" | ") { "${it.text}:${it.viewIdResourceName}:enabled=${it.isEnabled}:click=${it.isClickable}" }
                    val button = nodes.firstOrNull { it.isEnabled && it.text?.toString()?.uppercase() in setOf("SELECT", "USE THIS FOLDER", "ALLOW") }
                    val target = button ?: nodes.firstOrNull { it.text?.toString() == "CloudShelf core test" }
                        ?: nodes.firstOrNull { it.contentDescription?.toString() in setOf("Show roots", "Open navigation drawer") }
                    if (target != null) {
                        var clickable: AccessibilityNodeInfo = target
                        while (!clickable.isClickable) clickable = clickable.parent ?: break
                        clickable.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                    }
                    scenario.onActivity { activity ->
                        activity.failure?.let { fail(it) }
                        grant = activity.selected
                    }
                    if (grant != null) break
                    Thread.sleep(250)
                }
                assertNotNull("System picker did not return the fixture cores grant: $lastScreen", grant)
                assertFalse("Direct access to the other APK's core must remain unavailable", File(core).canRead())
                val persisted = context.contentResolver.persistedUriPermissions.single { it.uri == grant }
                assertTrue(persisted.isReadPermission)
                assertFalse("Only read permission may be persisted", persisted.isWritePermission)
                val identity = installedCoreIdentity(context, item, launch)
                assertTrue("Actual provider bytes must produce complete identity: $identity", identity.verifiedFor(identity))
                assertEquals("x86_64", identity.architecture)
                assertTrue(identity.coreVersion.matches(Regex("binary-sha256:[a-f0-9]{64}")))
                val wrong = Intent(launch).putExtra("LIBRETRO", "/data/user/0/another.package/cores/fixture_libretro_android.so")
                assertEquals("unknown", installedCoreIdentity(context, item, wrong).coreBuild)
                context.contentResolver.releasePersistableUriPermission(grant!!, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                assertEquals("unknown", installedCoreIdentity(context, item, launch).coreBuild)
            }
        } finally {
            grant?.let { uri -> runCatching { context.contentResolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) } }
            context.getSharedPreferences("core-read-access", Context.MODE_PRIVATE).edit().remove(fixture).commit()
        }
    }
}
