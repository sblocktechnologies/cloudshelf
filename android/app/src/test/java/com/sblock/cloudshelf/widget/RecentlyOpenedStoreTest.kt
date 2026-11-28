package com.sblock.cloudshelf.widget

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class RecentlyOpenedStoreTest {
    @Test fun newestItemMovesToFrontWithoutDuplicates() {
        val existing = listOf(
            RecentlyOpenedItem("a", "A", null, 10),
            RecentlyOpenedItem("b", "B", null, 9),
        )

        val result = updateRecentlyOpened(existing, RecentlyOpenedItem("b", "B again", "cover", 11))

        assertEquals(listOf("b", "a"), result.map { it.id })
        assertEquals("B again", result.first().title)
        assertEquals("cover", result.first().coverUrl)
    }

    @Test fun transientMissingArtworkDoesNotDiscardKnownCover() {
        val existing = listOf(RecentlyOpenedItem("a", "A", "cover", 10))

        val result = updateRecentlyOpened(existing, RecentlyOpenedItem("a", "A again", null, 11))

        assertEquals("cover", result.single().coverUrl)
    }

    @Test fun listKeepsOnlyFiftyNewestItems() {
        val result = (1L..53L).fold(emptyList<RecentlyOpenedItem>()) { current, number ->
            updateRecentlyOpened(current, RecentlyOpenedItem(number.toString(), "Item $number", null, number))
        }

        assertEquals(50, result.size)
        assertEquals((53L downTo 4L).map { it.toString() }, result.map { it.id })
        assertEquals(5, RecentlyOpenedStore.WIDGET_LIMIT)
    }

    @Test fun serializedEntriesRoundTripAndMalformedDataIsSafe() {
        val items = listOf(
            RecentlyOpenedItem("one", "One", "https://example.test/one.jpg", 2),
            RecentlyOpenedItem("two", "Two", null, 1),
        )

        assertEquals(items, decodeRecentlyOpened(encodeRecentlyOpened(items)))
        assertEquals(emptyList<RecentlyOpenedItem>(), decodeRecentlyOpened("not-json"))
        assertNull(decodeRecentlyOpened(encodeRecentlyOpened(items))[1].coverUrl)
    }
}
