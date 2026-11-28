package com.sblock.cloudshelf.feature.sync

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class GameSaveVersionTest {
    private val state = sha256("state".toByteArray())
    private fun ref(path: String, role: String, hash: String = state) = JSONObject().put("mapping", path).put("role", role).put("sha256", hash).put("size", 5)
    private fun record(files: JSONArray) = JSONObject().put("version", 1).put("kind", "game").put("content", sha256("package".toByteArray())).put("slot", "source-auto")
        .put("compatibility", SaveCompatibility("gba", "disc", "package", "unknown", "core", "unknown", "unknown", "unknown").json()).put("files", files)
    @Test fun stateAndItsPreviewCanBeMappedOnlyToAnExplicitLocalSlot() {
        val source = GameSaveVersion(record(JSONArray().put(ref("states/source.state99", "state"))
            .put(ref("states/source.state99.png", "thumbnail", sha256("image".toByteArray())).put("stateSha256", state))))
        val target = standardRestoreTarget("approved local", SaveRole.STATE, "auto")
        val selected = source.select("states/source.state99", target, true)
        assertEquals("states/approved local.state.auto", selected.first().mapping.path)
        assertEquals(target.path, selected.last().mapping.statePath)
        assertEquals(state, selected.last().stateHash)
        assertFalse(source.identity.compatibility.verifiedFor(source.identity.compatibility))
    }
    @Test fun escapesAmbiguousMappingsAndOrphanPreviewsAreRejected() {
        assertThrows(IllegalArgumentException::class.java) { GameSaveVersion(record(JSONArray().put(ref("../save", "state")))) }
        assertThrows(IllegalArgumentException::class.java) { GameSaveVersion(record(JSONArray().put(ref("states/save", "state")).put(ref("states/SAVE", "state")))) }
        assertThrows(IllegalArgumentException::class.java) { GameSaveVersion(record(JSONArray().put(ref("states/save", "thumbnail").put("stateSha256", state)))) }
    }
    @Test fun batteryAndCardFormatsCannotBeRenamedToAnotherSuffix() {
        val source = GameSaveVersion(record(JSONArray().put(ref("saves/source.sav", "battery"))))
        assertThrows(IllegalArgumentException::class.java) { source.select("saves/source.sav", standardRestoreTarget("local", SaveRole.BATTERY, "srm"), false) }
        assertEquals("saves/local.sav", source.select("saves/source.sav", standardRestoreTarget("local", SaveRole.BATTERY, "sav"), false).single().mapping.path)
    }
    @Test fun explicitNumberedTargetsRemainDistinctAndDoNotUseNumericMaximums() {
        assertNotEquals(standardRestoreTarget("local", SaveRole.STATE, "1"), standardRestoreTarget("local", SaveRole.STATE, "01"))
        assertEquals("states/local.state999999999999", standardRestoreTarget("local", SaveRole.STATE, "999999999999").path)
        assertThrows(IllegalArgumentException::class.java) { standardRestoreTarget("../local", SaveRole.STATE, "auto") }
    }
    @Test fun explicitCardBanksHaveDistinctSlotsAndCannotTargetSettings() {
        val first = standardRestoreTarget("shared", SaveRole.MEMORY_CARD, "0.mcr")
        val second = standardRestoreTarget("shared", SaveRole.MEMORY_CARD, "1.mcr")
        assertEquals("saves/shared.0.mcr", first.path)
        assertNotEquals(first.slot, second.slot)
        assertThrows(IllegalArgumentException::class.java) { standardRestoreTarget("retroarch", SaveRole.MEMORY_CARD, "cfg") }
        assertThrows(IllegalArgumentException::class.java) { standardRestoreTarget("shared", SaveRole.MEMORY_CARD, "../0.mcr") }
    }
    @Test fun elfObservationRejectsUnknownEndianMachineAndClass() {
        val bytes = ByteArray(64).apply { this[0] = 0x7f; this[1] = 69; this[2] = 76; this[3] = 70; this[4] = 2; this[5] = 1; this[6] = 1; this[16] = 3; this[18] = 183.toByte() }
        assertEquals("arm64-v8a", elfArchitecture(bytes))
        bytes[5] = 2; assertNull(elfArchitecture(bytes))
        bytes[5] = 1; bytes[4] = 1; assertNull(elfArchitecture(bytes))
        bytes[18] = 0; assertNull(elfArchitecture(bytes))
    }
}
