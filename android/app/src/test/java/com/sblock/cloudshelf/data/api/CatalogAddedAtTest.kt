package com.sblock.cloudshelf.data.api

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CatalogAddedAtTest {
    @Test fun addedAtIsParsedAsEpochMillis() {
        assertEquals(1_761_200_000_000, catalogAddedAt(JSONObject("""{"addedAt":"2025-10-23T06:13:20Z","mtime":5}""")))
    }

    @Test fun olderServersFallBackToPrimaryFileModificationTime() {
        assertEquals(1_700_000_000_000, catalogAddedAt(JSONObject("""{"mtime":1700000000}""")))
        assertEquals(1_700_000_000_000, catalogAddedAt(JSONObject("""{"addedAt":"not a time","mtime":1700000000}""")))
    }

    @Test fun unknownWhenNeitherIsPresent() {
        assertNull(catalogAddedAt(JSONObject("""{"mtime":0}""")))
        assertNull(catalogAddedAt(JSONObject("{}")))
    }
}
