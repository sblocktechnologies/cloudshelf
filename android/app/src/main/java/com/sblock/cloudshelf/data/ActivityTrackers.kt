package com.sblock.cloudshelf.data

import android.os.SystemClock
import com.sblock.cloudshelf.CloudShelfApplication
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlin.math.min

/** Counts visible use in bounded interaction windows so an abandoned reader does not add hours. */
class ActiveUseTracker(
    private val app: CloudShelfApplication,
    private val itemId: String,
    private val kind: ActivityKind,
    private val scope: CoroutineScope = app.applicationScope,
    private val inactivityMillis: Long = 10 * 60 * 1000L,
) {
    private var startedWall = 0L
    private var segmentStartElapsed = 0L
    private var segmentDeadlineElapsed = 0L
    private var accumulatedMillis = 0L
    private var running = false

    fun start() {
        if (running || itemId.isBlank()) return
        val elapsed = SystemClock.elapsedRealtime()
        startedWall = System.currentTimeMillis()
        segmentStartElapsed = elapsed
        segmentDeadlineElapsed = elapsed + inactivityMillis
        accumulatedMillis = 0L
        running = true
    }

    fun touch() {
        if (!running) return
        val now = SystemClock.elapsedRealtime()
        if (now <= segmentDeadlineElapsed) {
            segmentDeadlineElapsed = now + inactivityMillis
        } else {
            accumulatedMillis += (segmentDeadlineElapsed - segmentStartElapsed).coerceAtLeast(0)
            segmentStartElapsed = now
            segmentDeadlineElapsed = now + inactivityMillis
        }
    }

    fun stop() {
        if (!running) return
        val nowElapsed = SystemClock.elapsedRealtime()
        val endedWall = System.currentTimeMillis()
        accumulatedMillis += (min(nowElapsed, segmentDeadlineElapsed) - segmentStartElapsed).coerceAtLeast(0)
        val seconds = accumulatedMillis / 1000
        running = false
        if (seconds >= 60) scope.launch {
            app.activityRepository.record(itemId, kind, startedWall, endedWall, seconds, ActivitySource.AUTOMATIC)
        }
    }
}

/** Converts exact Media3 isPlaying intervals into durable item sessions. */
class PlaybackActivityTracker(
    private val app: CloudShelfApplication,
    private val kind: ActivityKind,
    private val scope: CoroutineScope = app.applicationScope,
) {
    private var itemId: String? = null
    private var startedWall = 0L
    private var startedElapsed = 0L

    fun playing(id: String?) {
        if (id.isNullOrBlank()) {
            stopped()
            return
        }
        if (itemId == id) return
        stopped()
        itemId = id
        startedWall = System.currentTimeMillis()
        startedElapsed = SystemClock.elapsedRealtime()
    }

    fun stopped() {
        val id = itemId ?: return
        val endedWall = System.currentTimeMillis()
        val seconds = (SystemClock.elapsedRealtime() - startedElapsed).coerceAtLeast(0) / 1000
        itemId = null
        if (seconds >= 60) scope.launch {
            app.activityRepository.record(id, kind, startedWall, endedWall, seconds, ActivitySource.AUTOMATIC)
        }
    }
}
