package com.sblock.cloudshelf.feature.comics.reader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ByteBudgetCacheTest {
    @Test fun `least recently used value is evicted within byte budget`() {
        val disposed = mutableListOf<String>()
        val cache = ByteBudgetCache<String, String>(5, { it.length.toLong() }, disposed::add)
        cache.put("a", "aaa").close()
        cache.put("b", "bb").close()
        cache.acquire("a")?.close()
        cache.put("c", "cc").close()

        assertNull(cache.acquire("b"))
        assertEquals(listOf("bb"), disposed)
        assertEquals(5, cache.sizeBytes)
    }

    @Test fun `evicted leased value is disposed only when lease closes`() {
        val disposed = mutableListOf<String>()
        val cache = ByteBudgetCache<String, String>(3, { it.length.toLong() }, disposed::add)
        val visible = cache.put("visible", "abc")
        cache.clear()
        assertEquals(emptyList<String>(), disposed)
        assertEquals(3, cache.sizeBytes)
        visible.close()
        assertEquals(listOf("abc"), disposed)
        assertEquals(0, cache.sizeBytes)
    }

    @Test fun `reservation fails while leased resident bytes consume budget`() {
        val cache = ByteBudgetCache<String, String>(6, { it.length.toLong() }, {})
        val visible = cache.put("visible", "abcd")
        assertEquals(false, cache.reserve(3))
        visible.close()
        assertEquals(true, cache.reserve(3))
    }

    @Test fun `memory trim disposes every unleased value`() {
        val disposed = mutableListOf<String>()
        val cache = ByteBudgetCache<String, String>(8, { it.length.toLong() }, disposed::add)
        cache.put("a", "aa").close()
        cache.put("b", "bbb").close()
        cache.trimTo(0)
        assertEquals(setOf("aa", "bbb"), disposed.toSet())
        assertEquals(0, cache.sizeBytes)
    }
}
