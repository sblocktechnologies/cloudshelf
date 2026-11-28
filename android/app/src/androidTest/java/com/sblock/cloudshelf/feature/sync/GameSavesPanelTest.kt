package com.sblock.cloudshelf.feature.sync

import android.content.Context
import android.graphics.Bitmap
import com.sblock.cloudshelf.ui.theme.CloudShelfTheme
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.sblock.cloudshelf.core.model.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

@RunWith(AndroidJUnit4::class)
class GameSavesPanelTest {
    @get:Rule val compose = createComposeRule()
    @Test fun captureNeedsRetroArchAccessAndACompleteDownload() {
        val item = MediaItem("save-panel-fixture", "games", MediaKind.GAME, "Disposable game", "Disposable game", null, null, emptyMap(), emptyList(), MediaDetails.Game("gba", "Game Boy Advance", "retroarch", "rom", "mgba_libretro_android.so"))
        compose.setContent { CloudShelfTheme { GameSavesCard(item) } }
        compose.onNodeWithTag("game-saves-card").performClick()
        compose.waitUntil(10_000) { compose.onAllNodesWithText("Download to back up saves").fetchSemanticsNodes().isNotEmpty() }
        // Nothing can bind or capture until the game is downloaded.
        compose.onAllNodesWithText("Turn on backups").assertCountEquals(0)
        compose.onAllNodesWithText("Back up now").assertCountEquals(0)
        compose.onNodeWithText("Advanced").performScrollTo().performClick()
        compose.onNodeWithText("Choose cores folder").performScrollTo().assertIsNotEnabled()
        compose.waitForIdle()
        val context = ApplicationProvider.getApplicationContext<Context>()
        InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot().useBitmap { bitmap ->
            File(context.cacheDir, "game-saves-panel.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
        compose.onNodeWithContentDescription("Close").performClick()
        compose.onNodeWithTag("game-saves-screen").assertDoesNotExist()
    }
    @Test fun unknownVersionCannotAuthorizeRestoreOrAnUnreviewedHeadChoice() {
        val item = MediaItem("restore-panel-fixture", "games", MediaKind.GAME, "Disposable game", "Disposable game", null, null, emptyMap(), emptyList(), MediaDetails.Game("gba", "Game Boy Advance", "retroarch", "rom", "mgba_libretro_android.so"))
        val record = org.json.JSONObject().put("version", 1).put("operation", "fixture-operation").put("itemId", item.id).put("kind", "game").put("slot", "number-99").put("content", sha256("fixture-package".toByteArray()))
            .put("compatibility", SaveCompatibility("gba", "unverified-import", "unknown", "unknown", "unknown", "unknown", "unknown", "unknown").json())
            .put("files", org.json.JSONArray().put(org.json.JSONObject().put("role", "state").put("mapping", "states/fixture.state99").put("sha256", sha256("fixture-state".toByteArray())).put("size", 13)))
        val row = SaveVersionRow(org.json.JSONObject().put("record", record).put("local", true).put("needsAttention", true), true)
        compose.setContent {
            CloudShelfTheme {
                val scope = androidx.compose.runtime.rememberCoroutineScope()
                val runner = androidx.compose.runtime.remember { SaveActionRunner(scope) {} }
                GameSaveVersionPage(item, row, null, runner, androidx.compose.ui.platform.LocalWindowInfo.current, ask = {}, onRecover = {})
            }
        }
        // No cached server heads, so the conflict choice stays off.
        compose.onNodeWithText("Keep this version").performScrollTo().assertIsNotEnabled()
        compose.onNodeWithText("Can't restore this file").performScrollTo().assertIsDisplayed()
        compose.onAllNodesWithText("Restore this version").assertCountEquals(0)
        compose.onAllNodesWithText("Restore now").assertCountEquals(0)
        compose.onNodeWithText("Download to this phone").performScrollTo().assertIsEnabled()
        compose.onRoot().performTouchInput { swipeUp() }
        compose.waitForIdle()
        val context = ApplicationProvider.getApplicationContext<Context>()
        InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot().useBitmap { bitmap ->
            File(context.cacheDir, "game-save-version.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
    }
    private fun Bitmap.useBitmap(action: (Bitmap) -> Unit) { try { action(this) } finally { recycle() } }
}
