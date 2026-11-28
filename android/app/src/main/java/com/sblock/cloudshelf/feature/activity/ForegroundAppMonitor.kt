package com.sblock.cloudshelf.feature.activity

/** Package-level foreground state derived from ordered Android usage events. */
internal class ForegroundAppMonitor(
    private val targetPackage: String,
    private val graceMillis: Long = 3_000L,
) {
    private var observedTarget = false
    private var targetForeground = false
    private var backgroundSince: Long? = null

    fun accept(packageName: String, eventType: Int, timestamp: Long) {
        when {
            packageName == targetPackage && eventType == ACTIVITY_RESUMED -> {
                observedTarget = true
                targetForeground = true
                backgroundSince = null
            }
            packageName == targetPackage && eventType == ACTIVITY_PAUSED -> markBackground(timestamp)
            observedTarget && packageName != targetPackage && eventType == ACTIVITY_RESUMED -> markBackground(timestamp)
        }
    }

    fun shouldStop(now: Long): Boolean {
        val since = backgroundSince ?: return false
        return observedTarget && !targetForeground && now - since >= graceMillis
    }

    private fun markBackground(timestamp: Long) {
        if (!observedTarget) return
        targetForeground = false
        if (backgroundSince == null) backgroundSince = timestamp
    }

    companion object {
        // Values are stable across the supported Android versions. MOVE_TO_FOREGROUND
        // and MOVE_TO_BACKGROUND were renamed to ACTIVITY_RESUMED and ACTIVITY_PAUSED.
        const val ACTIVITY_RESUMED = 1
        const val ACTIVITY_PAUSED = 2
        const val ACTIVITY_STOPPED = 23
    }
}
