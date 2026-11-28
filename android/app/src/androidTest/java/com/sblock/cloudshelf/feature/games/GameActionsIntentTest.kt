package com.sblock.cloudshelf.feature.games

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class GameActionsIntentTest {
    @Test fun dolphinIntentUsesExportedMainActivityAndReadOnlyContentGrant() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val uri = Uri.parse("content://com.sblock.cloudshelf.test.games/verified/gc/game.ciso")
        val intent = dolphinLaunchIntent(context.contentResolver, "game.ciso", uri)
        assertEquals(Intent.ACTION_VIEW, intent.action)
        assertEquals(uri, intent.data)
        assertEquals("org.dolphinemu.dolphinemu.ui.main.MainActivity", intent.component?.className)
        assertEquals(uri, intent.clipData?.getItemAt(0)?.uri)
        assertEquals(1, intent.clipData?.itemCount)
        assertTrue(intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
        assertEquals(0, intent.flags and Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        assertThrows(IllegalArgumentException::class.java) {
            dolphinLaunchIntent(context.contentResolver, "game.ciso", Uri.parse("file:///games/game.ciso"))
        }
    }

    @Test fun playIntentCarriesContentUriClipAndReadGrant() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val uri = Uri.parse("content://com.sblock.cloudshelf.test.games/verified/ps2/game.iso")

        val intent = playLaunchIntent(context.contentResolver, "game.iso", uri)

        assertEquals(Intent.ACTION_VIEW, intent.action)
        assertEquals(uri, intent.data)
        assertEquals("com.virtualapplications.play", intent.component?.packageName)
        assertEquals("com.virtualapplications.play.MainActivity", intent.component?.className)
        assertTrue(intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
        assertNotNull(intent.clipData)
        assertEquals(uri, intent.clipData?.getItemAt(0)?.uri)
    }

    @Test fun playIntentRejectsNonContentUris() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        assertThrows(IllegalArgumentException::class.java) {
            playLaunchIntent(context.contentResolver, "game.iso", Uri.parse("file:///games/game.iso"))
        }
    }

    @Test fun retroArchDescriptorIntentKeepsCueAsRomAndTaskGrantsOnlyGroupFiles() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val cue = Uri.parse("content://com.sblock.cloudshelf.test.games/tree/root/document/games%2Fgame.cue")
        val bin = Uri.parse("content://com.sblock.cloudshelf.test.games/tree/root/document/games%2Fgame.bin")
        val launcher = selectedRetroArchContract(STABLE_RETROARCH_PACKAGE) { true }

        val intent = retroArchLaunchIntent(
            context.contentResolver,
            "game.cue",
            cue,
            listOf(bin),
            "pcsx_rearmed_libretro_android.so",
            launcher,
        )

        assertEquals(Intent.ACTION_VIEW, intent.action)
        assertEquals("com.retroarch", intent.component?.packageName)
        assertEquals("com.retroarch.browser.retroactivity.RetroActivityFuture", intent.component?.className)
        assertEquals(cue.toString(), intent.getStringExtra("ROM"))
        assertEquals(
            "/data/user/0/com.retroarch/cores/pcsx_rearmed_libretro_android.so",
            intent.getStringExtra("LIBRETRO"),
        )
        assertEquals(
            "/storage/emulated/0/Android/data/com.retroarch/files/retroarch.cfg",
            intent.getStringExtra("CONFIGFILE"),
        )
        assertTrue(intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
        assertEquals(0, intent.flags and Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
        assertEquals(2, intent.clipData?.itemCount)
        assertEquals(cue, intent.clipData?.getItemAt(0)?.uri)
        assertEquals(bin, intent.clipData?.getItemAt(1)?.uri)
        assertNull(intent.data)
    }

    @Test fun retroArchNonDescriptorIntentDoesNotInventSibling() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val gba = Uri.parse("content://com.sblock.cloudshelf.test.games/document/games%2Fgame.gba")
        val launcher = selectedRetroArchContract(NIGHTLY_RETROARCH_PACKAGE) { true }

        val intent = retroArchLaunchIntent(
            context.contentResolver,
            "game.gba",
            gba,
            emptyList(),
            "mgba_libretro_android.so",
            launcher,
        )

        assertEquals("com.retroarch.aarch64", intent.component?.packageName)
        assertEquals(gba.toString(), intent.getStringExtra("ROM"))
        assertEquals(1, intent.clipData?.itemCount)
        assertEquals(gba, intent.clipData?.getItemAt(0)?.uri)
        assertEquals(
            "/data/user/0/com.retroarch.aarch64/cores/mgba_libretro_android.so",
            intent.getStringExtra("LIBRETRO"),
        )
    }
    @Test fun primaryStorageCueUsesLocalPathButRetainsScopedDocumentGrants() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val cue = Uri.parse("content://com.android.externalstorage.documents/tree/primary%3AGames/document/primary%3AGames%2Fgame.cue")
        val bin = Uri.parse("content://com.android.externalstorage.documents/tree/primary%3AGames/document/primary%3AGames%2Fgame.bin")
        val path = retroArchCuePath("game.cue", cue)
        assertTrue(path!!.endsWith("/Games/game.cue"))
        // Intent construction uses a fixture authority, not an ungranted system provider.
        val grantedCue = cue.buildUpon().authority("com.sblock.cloudshelf.test.games").build()
        val grantedBin = bin.buildUpon().authority("com.sblock.cloudshelf.test.games").build()
        val intent = retroArchLaunchIntent(context.contentResolver, "game.cue", grantedCue, listOf(grantedBin), "core.so",
            selectedRetroArchContract(NIGHTLY_RETROARCH_PACKAGE) { true }, romPath = path)
        assertEquals(path, intent.getStringExtra("ROM"))
        assertEquals(grantedCue, intent.clipData?.getItemAt(0)?.uri)
        assertEquals(grantedBin, intent.clipData?.getItemAt(1)?.uri)
        assertTrue(intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
    }

    @Test fun cueConversionRejectsUntrustedUrisAndEncodedTraversal() {
        listOf(
            "content://other.provider/document/primary%3Agame.cue",
            "file:///storage/emulated/0/game.cue",
            "content://com.android.externalstorage.documents/document/ABCD-1234%3Agame.cue",
            "content://com.android.externalstorage.documents/document/primary%3AGames%2F..%2Fgame.cue",
            "content://com.android.externalstorage.documents/document/primary%3Agame.cue?other=value",
            "content://com.android.externalstorage.documents/document/primary%3Agame.cue#fragment",
            "content://com.android.externalstorage.documents/document/primary%3Agame.cue/extra",
            "content://com.android.externalstorage.documents/tree/primary%3AElsewhere/document/primary%3AGames%2Fgame.cue",
            "content://com.android.externalstorage.documents/tree/ABCD-1234%3A/document/primary%3AGames%2Fgame.cue",
        ).forEach { assertNull(retroArchCuePath("game.cue", Uri.parse(it))) }
        assertNull(retroArchCuePath("game.gba", Uri.parse("content://com.android.externalstorage.documents/document/primary%3Agame.gba")))
    }

}
