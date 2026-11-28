package com.sblock.cloudshelf.feature.activity

import com.sblock.cloudshelf.data.local.ActivitySessionEntity
import java.time.LocalDate
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Test

class ActivityAnalyticsTest {
    private val zone = ZoneId.of("UTC")

    @Test fun weekStartsMondayAndEndsExclusively() {
        val range = activityRange(ActivityPeriod.WEEK, LocalDate.of(2026, 9, 17), zone)
        assertEquals("2026-09-14T00:00:00Z", range.start.toString())
        assertEquals("2026-09-21T00:00:00Z", range.endExclusive.toString())
    }

    @Test fun sessionAcrossMidnightIsSplitProportionally() {
        val start = LocalDate.of(2026, 9, 19).atTime(23, 30).atZone(zone).toInstant().toEpochMilli()
        val session = session(start, start + 60 * 60 * 1000, 3600)
        val friday = sliceSessions(listOf(session), activityRange(ActivityPeriod.DAY, LocalDate.of(2026, 9, 19), zone))
        val saturday = sliceSessions(listOf(session), activityRange(ActivityPeriod.DAY, LocalDate.of(2026, 9, 20), zone))
        assertEquals(1800, friday.single().seconds)
        assertEquals(1800, saturday.single().seconds)
    }

    @Test fun streakUsesTodayOrMostRecentYesterday() {
        fun at(date: LocalDate) = date.atTime(20, 0).atZone(zone).toInstant().toEpochMilli()
        val today = LocalDate.of(2026, 9, 20)
        assertEquals(3, activityStreak(listOf(session(at(today), at(today) + 60_000, 60), session(at(today.minusDays(1)), at(today.minusDays(1)) + 60_000, 60), session(at(today.minusDays(2)), at(today.minusDays(2)) + 60_000, 60)), zone, today))
        assertEquals(2, activityStreak(listOf(session(at(today.minusDays(1)), at(today.minusDays(1)) + 60_000, 60), session(at(today.minusDays(2)), at(today.minusDays(2)) + 60_000, 60)), zone, today))
    }

    private fun session(start: Long, end: Long, seconds: Long) = ActivitySessionEntity(
        id = "session-$start", itemId = "item", itemTitle = "Title", itemCoverUrl = null, kind = "read",
        startedAt = start, endedAt = end, timezoneOffsetMinutes = 0, activeSeconds = seconds, source = "manual",
        deviceId = "device", note = "", createdAt = start, updatedAt = end, deletedAt = null, revision = 1, dirty = false,
    )
}
