package com.sblock.cloudshelf.feature.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class CrossDeviceRestoreTest {
    private val phone = SaveCompatibility("gba", "gba/Game.gba", "com.retroarch.aarch64", "apk-set-sha256:" + "a".repeat(64),
        "mgba_libretro_android.so", "binary-sha256:" + "b".repeat(64), "libretro-versions:0.11-212-7a12d6d", "arm64-v8a")
    private val mac = SaveCompatibility("gba", "gba/Game.gba", "com.libretro.dist.RetroArch", "executable-sha256:" + "c".repeat(64),
        "mgba_libretro.dylib", "binary-sha256:" + "d".repeat(64), "libretro-versions:0.11-212-7a12d6d", "arm64-macos")

    @Test fun `version label lists every version string in byte order`() {
        val binary = "\u0000GBA\u0000mGBA\u00000.11-212-7a12d6d\u0000%d.%d\u00001.63\u000044.1\u000000.00\u0000".toByteArray(Charsets.US_ASCII)
        assertEquals("libretro-versions:0.11-212-7a12d6d,1.63,44.1", libretroVersionLabel(binary))
        assertEquals("unknown", libretroVersionLabel("no versions here".toByteArray()))
        val long = (1..40).joinToString("\u0000") { "1.$it-build" }.toByteArray(Charsets.US_ASCII)
        assertTrue(libretroVersionLabel(long).matches(Regex("libretro-versions:sha256-[a-f0-9]{64}")))
    }

    /** Set CLOUDSHELF_CORE_PAIR=/path/x_libretro_android.so:/path/x_libretro.dylib to compare real builds. */
    @Test fun `real Android and Mac builds share a label`() {
        val pair = System.getenv("CLOUDSHELF_CORE_PAIR") ?: return
        val labels = pair.split(':').map { libretroVersionLabel(java.io.File(it).readBytes()) }
        println("core labels: $labels")
        assertEquals(labels[0], labels[1])
        assertTrue(labels[0] != "unknown")
    }

    @Test fun `core names drop the platform suffix`() {
        assertEquals("mgba", normalizedCoreName("mgba_libretro_android.so"))
        assertEquals("mgba", normalizedCoreName("mgba_libretro.dylib"))
        assertEquals("snes9x", normalizedCoreName("/data/user/0/com.retroarch/cores/snes9x_libretro_android.so"))
        assertNull(normalizedCoreName("unknown"))
    }

    @Test fun `states cross devices only with the same core and version`() {
        assertTrue(mac.stateRestorableInto(phone))
        assertTrue(phone.stateRestorableInto(mac))
        assertFalse(mac.verifiedFor(phone))
        assertFalse(mac.copy(coreBuild = "libretro-versions:0.11-180-1234567").stateRestorableInto(phone))
        assertFalse(mac.copy(core = "vba_next_libretro.dylib").stateRestorableInto(phone))
        assertFalse(mac.copy(platform = "gbc").stateRestorableInto(phone))
        assertFalse(mac.copy(coreBuild = "unknown").stateRestorableInto(phone))
        assertFalse(SaveCompatibility("gba", "unverified-import", "unknown", "unknown", "unknown", "unknown", "unknown", "unknown").stateRestorableInto(phone))
    }

    @Test fun `older records with a hash in coreBuild still restore into the same build`() {
        val older = phone.copy(coreBuild = "b".repeat(64))
        assertTrue(older.stateRestorableInto(phone))
        assertFalse(older.copy(coreVersion = "binary-sha256:" + "e".repeat(64)).stateRestorableInto(phone))
    }

    @Test fun `battery card and clock files restore from any device`() {
        val unverified = SaveCompatibility("gba", "unverified-import", "unknown", "unknown", "unknown", "unknown", "unknown", "unknown")
        requireCrossDeviceRestorable(unverified, phone, listOf(SaveRole.BATTERY))
        requireCrossDeviceRestorable(mac.copy(coreBuild = "unknown"), phone, listOf(SaveRole.MEMORY_CARD, SaveRole.RTC))
        requireCrossDeviceRestorable(mac, phone, listOf(SaveRole.STATE, SaveRole.THUMBNAIL))
        val error = assertThrows(IllegalArgumentException::class.java) {
            requireCrossDeviceRestorable(mac.copy(coreBuild = "libretro-versions:0.10.3"), phone, listOf(SaveRole.STATE))
        }
        assertTrue(error.message!!.contains("mgba version 0.10.3"))
        assertThrows(IllegalArgumentException::class.java) { requireCrossDeviceRestorable(unverified, phone, listOf(SaveRole.THUMBNAIL)) }
    }
}
