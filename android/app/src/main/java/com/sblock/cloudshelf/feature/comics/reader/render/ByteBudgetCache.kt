package com.sblock.cloudshelf.feature.comics.reader.render

/** Access-ordered cache that defers disposal until all leases on an evicted value close. */
class ByteBudgetCache<K : Any, V : Any>(
    val maxBytes: Long,
    private val sizeOf: (V) -> Long,
    private val dispose: (V) -> Unit,
) {
    private data class Entry<V>(val value: V, val size: Long, var leases: Int = 0, var evicted: Boolean = false)
    private val values = LinkedHashMap<K, Entry<V>>(16, .75f, true)
    var sizeBytes: Long = 0
        private set

    init { require(maxBytes > 0) }

    @Synchronized fun acquire(key: K): Lease<V>? = values[key]?.let { entry ->
        entry.leases++
        Lease(entry.value) { release(entry) }
    }

    @Synchronized fun reserve(bytes: Long): Boolean {
        if (bytes !in 1..maxBytes) return false
        trimTo((maxBytes - bytes).coerceAtLeast(0))
        return sizeBytes + bytes <= maxBytes
    }

    @Synchronized fun put(key: K, value: V): Lease<V> {
        val size = sizeOf(value)
        require(size in 1..maxBytes) { "Value exceeds cache budget" }
        values.remove(key)?.let(::evict)
        require(sizeBytes + size <= maxBytes || reserve(size)) { "Resident values leave no room in cache budget" }
        val entry = Entry(value, size, leases = 1)
        values[key] = entry
        sizeBytes += size
        return Lease(value) { release(entry) }
    }

    @Synchronized fun trimTo(targetBytes: Long) {
        val iterator = values.entries.iterator()
        while (sizeBytes > targetBytes.coerceAtLeast(0) && iterator.hasNext()) {
            val entry = iterator.next().value
            iterator.remove()
            evict(entry)
        }
    }

    @Synchronized fun clear() = trimTo(0)

    @Synchronized private fun evict(entry: Entry<V>) {
        if (entry.evicted) return
        entry.evicted = true
        if (entry.leases == 0) disposeResident(entry)
    }

    @Synchronized private fun release(entry: Entry<V>) {
        check(entry.leases > 0) { "Lease already closed" }
        entry.leases--
        if (entry.evicted && entry.leases == 0) disposeResident(entry)
    }

    private fun disposeResident(entry: Entry<V>) {
        sizeBytes -= entry.size
        dispose(entry.value)
    }
}

class Lease<V : Any> private constructor(private val shared: Shared<V>) : AutoCloseable {
    val value: V get() = shared.value
    private var closed = false

    internal constructor(value: V, release: () -> Unit) : this(Shared(value, release))

    fun retain(): Lease<V> {
        shared.retain()
        return Lease(shared)
    }

    @Synchronized override fun close() {
        if (!closed) {
            closed = true
            shared.release()
        }
    }

    private class Shared<V : Any>(val value: V, private val onReleased: () -> Unit) {
        private var references = 1
        @Synchronized fun retain() { check(references > 0); references++ }
        @Synchronized fun release() { if (--references == 0) onReleased() }
    }
}
