package com.sblock.cloudshelf.feature.activity

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ForegroundAppMonitorTest {
    private val target = "com.retroarch.aarch64"

    @Test
    fun ignoresBackgroundEventsUntilTargetWasSeen() {
        val monitor = ForegroundAppMonitor(target, graceMillis = 3_000)

        monitor.accept("com.android.launcher", ForegroundAppMonitor.ACTIVITY_RESUMED, 1_000)

        assertFalse(monitor.shouldStop(10_000))
    }

    @Test
    fun stopsAfterTargetLeavesForegroundForGracePeriod() {
        val monitor = ForegroundAppMonitor(target, graceMillis = 3_000)
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_RESUMED, 1_000)
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_PAUSED, 5_000)

        assertFalse(monitor.shouldStop(7_999))
        assertTrue(monitor.shouldStop(8_000))
    }

    @Test
    fun samePackageActivityTransitionKeepsTimerRunning() {
        val monitor = ForegroundAppMonitor(target, graceMillis = 3_000)
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_RESUMED, 1_000)
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_PAUSED, 5_000)
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_RESUMED, 5_100)
        // Android can report the old activity stopping after the new one resumed.
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_STOPPED, 5_200)

        assertFalse(monitor.shouldStop(20_000))
    }

    @Test
    fun anotherForegroundAppStopsAfterGracePeriod() {
        val monitor = ForegroundAppMonitor(target, graceMillis = 3_000)
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_RESUMED, 1_000)
        monitor.accept("com.sec.android.app.launcher", ForegroundAppMonitor.ACTIVITY_RESUMED, 6_000)

        assertFalse(monitor.shouldStop(8_999))
        assertTrue(monitor.shouldStop(9_000))
    }

    @Test
    fun targetReturningDuringGraceCancelsStop() {
        val monitor = ForegroundAppMonitor(target, graceMillis = 3_000)
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_RESUMED, 1_000)
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_PAUSED, 5_000)
        monitor.accept(target, ForegroundAppMonitor.ACTIVITY_RESUMED, 7_000)

        assertFalse(monitor.shouldStop(20_000))
    }
}
