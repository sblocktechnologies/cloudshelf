package com.sblock.cloudshelf.feature.games

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class RetroArchCuePathTest {
    @Test fun primaryCueKeepsItsDescriptorAndRelativeDirectory() {
        assertEquals("/storage/emulated/0/Documents/Game/game.cue",
            primaryStorageCuePath("primary:Documents/Game/game.cue", "game.cue", "/storage/emulated/0"))
    }

    @Test fun unsupportedVolumesAndNonCueNamesDoNotUseLocalPaths() {
        listOf("ABCD-1234:Game/game.cue", "secondary:game.cue", "primary:game.bin", "primary:other.cue").forEach {
            assertNull(primaryStorageCuePath(it, "game.cue", "/storage/emulated/0"))
        }
        assertNull(primaryStorageCuePath("primary:game.bin", "game.bin", "/storage/emulated/0"))
    }

    @Test fun traversalEmptySegmentsAndControlCharactersAreRejected() {
        listOf("../game.cue", "Games/../game.cue", "./game.cue", "/game.cue", "Games//game.cue", "Games\\game.cue", "Games/\u0000/game.cue").forEach {
            assertNull(primaryStorageCuePath("primary:$it", "game.cue", "/storage/emulated/0"))
        }
    }

    @Test fun overlongUtf8PathsFailBeforeStartingRetroArch() {
        assertThrows(IllegalStateException::class.java) {
            primaryStorageCuePath("primary:${"あ".repeat(90)}/game.cue", "game.cue", "/storage/emulated/0")
        }
    }
}
