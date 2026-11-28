package com.sblock.cloudshelf.feature.sync

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class GameSaveUiTest {
    private fun record(slot: String, role: String = "state") = JSONObject().put("operation", "op").put("slot", slot)
        .put("files", JSONArray().put(JSONObject().put("role", role).put("mapping", "states/Game.state.auto")))

    @Test fun slotsReadAsPlayerWords() {
        assertEquals("Auto save state", saveSlotLabel("0123456789abcdef-auto"))
        assertEquals("Save state", saveSlotLabel("0123456789abcdef-manual"))
        assertEquals("Save state 3", saveSlotLabel("0123456789abcdef-number-3"))
        assertEquals("In-game save", saveSlotLabel("0123456789abcdef-battery-srm"))
        assertEquals("Clock data", saveSlotLabel("rtc"))
        assertEquals("Memory card", saveSlotLabel("0123456789abcdef-battery-srm", listOf("memory-card")))
    }

    @Test fun statusKeepsThePanelsPrecedence() {
        fun status(row: JSONObject, sync: Boolean = true) = SaveVersionRow(row, sync).status
        assertEquals(SaveStatus.NEEDS_CHOICE, status(JSONObject().put("record", record("auto")).put("needsAttention", true).put("local", false)))
        assertEquals(SaveStatus.ON_SERVER, status(JSONObject().put("record", record("auto")).put("revision", 4).put("created", "2026-10-20T10:00:00.5Z")))
        val ack = JSONObject().put("revision", 7).put("created", "2026-10-20T10:00:00Z")
        assertEquals(SaveStatus.BACKED_UP, status(JSONObject().put("record", record("auto")).put("local", true).put("ack", ack)))
        assertEquals(SaveStatus.ON_PHONE, status(JSONObject().put("record", record("auto")).put("local", true), sync = false))
        assertEquals(SaveStatus.WAITING, status(JSONObject().put("record", record("auto")).put("local", true)))
    }

    @Test fun timesComeFromTheServerThenTheQueue() {
        val ack = JSONObject().put("revision", 7).put("created", "2026-10-20T10:00:00Z")
        assertEquals(1_792_490_400_000L, SaveVersionRow(JSONObject().put("record", record("auto")).put("local", true).put("ack", ack).put("queuedAt", 5L), true).timeMs)
        assertEquals(5L, SaveVersionRow(JSONObject().put("record", record("auto")).put("local", true).put("queuedAt", 5L), true).timeMs)
        assertNull(SaveVersionRow(JSONObject().put("record", record("auto")).put("local", true), true).timeMs)
        assertEquals(7L, SaveVersionRow(JSONObject().put("record", record("auto")).put("local", true).put("ack", ack), true).revision)
    }

    @Test fun sizesAreShort() {
        assertEquals("13 B", formatSaveSize(13))
        assertEquals("128 KB", formatSaveSize(131_072))
        assertEquals("8.0 MB", formatSaveSize(8L shl 20))
    }
}
