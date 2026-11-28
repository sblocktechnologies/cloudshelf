package com.sblock.cloudshelf.feature.games

import com.sblock.cloudshelf.core.model.MediaFile
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test

class GameLaunchValidationTest {
    @Test fun launchPreparationReturnsUsefulFailure() = runBlocking {
        val result = prepareGameLaunch(timeoutMs = 1_000) {
            error("Core selection failed")
        }

        assertEquals("Core selection failed", result.exceptionOrNull()?.message)
    }

    @Test fun descriptorLaunchChecksPrimaryAndEverySibling() = runBlocking {
        val checked = mutableListOf<String>()
        val cue = gameFile("cue", "game.cue", "content://games/game.cue")
        val bin = gameFile("bin", "game.bin", "content://games/game.bin")

        requireReadableGameFiles(listOf(cue, bin)) { uri -> checked += uri; true }

        assertEquals(listOf("content://games/game.cue", "content://games/game.bin"), checked)
    }

    @Test fun unreadableDescriptorSiblingNamesTheMissingFile() = runBlocking {
        val cue = gameFile("cue", "game.cue", "content://games/game.cue")
        val bin = gameFile("bin", "game.bin", "content://games/game.bin")

        val error = runCatching {
            requireReadableGameFiles(listOf(cue, bin)) { it.endsWith(".cue") }
        }.exceptionOrNull()

        assertEquals(
            "The downloaded file game.bin is unavailable. Check the storage folder, or remove and download the game again.",
            error?.message,
        )
    }

    @Test fun completeDescriptorGroupPreservesCatalogOrderAndUris() = runBlocking {
        val files = listOf(
            gameFile("cue", "game.cue", "content://games/game.cue"),
            gameFile("bin", "game.bin", "content://games/game.bin"),
        )

        assertEquals(
            listOf(
                LocalLaunchFile("cue", "game.cue", "content://games/game.cue"),
                LocalLaunchFile("bin", "game.bin", "content://games/game.bin"),
            ),
            requireReadableGameFiles(files) { true },
        )
    }

    @Test fun blankSiblingUriIsAnIncompleteDownload() = runBlocking {
        val error = runCatching {
            requireReadableGameFiles(
                listOf(
                    gameFile("cue", "game.cue", "content://games/game.cue"),
                    gameFile("bin", "game.bin", null),
                ),
            ) { true }
        }.exceptionOrNull()

        assertEquals("The game download is incomplete (game.bin is missing). Remove and download it again.", error?.message)
    }

    private fun gameFile(id: String, name: String, localUri: String?) = MediaFile(
        id = id,
        role = if (id == "cue") "primary" else "data",
        order = if (id == "cue") 0 else 1,
        relativePath = name,
        name = name,
        mediaType = "application/octet-stream",
        size = 1,
        sha256 = "hash",
        contentUrl = "/files/$name",
        localUri = localUri,
    )
}
