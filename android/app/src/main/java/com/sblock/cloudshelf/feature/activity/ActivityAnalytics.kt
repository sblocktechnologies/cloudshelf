package com.sblock.cloudshelf.feature.activity

import com.sblock.cloudshelf.data.ActivityKind
import com.sblock.cloudshelf.data.local.ActivitySessionEntity
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.temporal.TemporalAdjusters

enum class ActivityPeriod(val label: String) { DAY("Day"), WEEK("Week"), MONTH("Month"), YEAR("Year") }

data class ActivityRange(val start: Instant, val endExclusive: Instant, val label: String)
data class ActivitySlice(val session: ActivitySessionEntity, val seconds: Long)
data class ActivityBucket(val label: String, val date: LocalDate, val byKind: Map<ActivityKind, Long>) {
    val seconds: Long get() = byKind.values.sum()
}

fun activityRange(period: ActivityPeriod, anchor: LocalDate, zone: ZoneId = ZoneId.systemDefault()): ActivityRange {
    val startDate = when (period) {
        ActivityPeriod.DAY -> anchor
        ActivityPeriod.WEEK -> anchor.with(TemporalAdjusters.previousOrSame(DayOfWeek.MONDAY))
        ActivityPeriod.MONTH -> anchor.withDayOfMonth(1)
        ActivityPeriod.YEAR -> anchor.withDayOfYear(1)
    }
    val endDate = when (period) {
        ActivityPeriod.DAY -> startDate.plusDays(1)
        ActivityPeriod.WEEK -> startDate.plusDays(7)
        ActivityPeriod.MONTH -> startDate.plusMonths(1)
        ActivityPeriod.YEAR -> startDate.plusYears(1)
    }
    val label = when (period) {
        ActivityPeriod.DAY -> startDate.format(java.time.format.DateTimeFormatter.ofPattern("EEE, MMM d"))
        ActivityPeriod.WEEK -> "${startDate.format(java.time.format.DateTimeFormatter.ofPattern("MMM d"))} to ${endDate.minusDays(1).format(java.time.format.DateTimeFormatter.ofPattern("MMM d"))}"
        ActivityPeriod.MONTH -> startDate.format(java.time.format.DateTimeFormatter.ofPattern("MMMM yyyy"))
        ActivityPeriod.YEAR -> startDate.year.toString()
    }
    return ActivityRange(startDate.atStartOfDay(zone).toInstant(), endDate.atStartOfDay(zone).toInstant(), label)
}

fun shiftAnchor(period: ActivityPeriod, anchor: LocalDate, delta: Long): LocalDate = when (period) {
    ActivityPeriod.DAY -> anchor.plusDays(delta)
    ActivityPeriod.WEEK -> anchor.plusWeeks(delta)
    ActivityPeriod.MONTH -> anchor.plusMonths(delta)
    ActivityPeriod.YEAR -> anchor.plusYears(delta)
}

fun sliceSessions(sessions: List<ActivitySessionEntity>, range: ActivityRange): List<ActivitySlice> = sessions.mapNotNull { session ->
    if (session.deletedAt != null) return@mapNotNull null
    val start = Instant.ofEpochMilli(session.startedAt)
    val end = Instant.ofEpochMilli(session.endedAt)
    val overlapStart = maxOf(start, range.start)
    val overlapEnd = minOf(end, range.endExclusive)
    if (!overlapEnd.isAfter(overlapStart)) return@mapNotNull null
    val wallMillis = (session.endedAt - session.startedAt).coerceAtLeast(1)
    val overlapMillis = overlapEnd.toEpochMilli() - overlapStart.toEpochMilli()
    val allocated = ((session.activeSeconds.toDouble() * overlapMillis / wallMillis).toLong()).coerceAtLeast(1)
    ActivitySlice(session, allocated.coerceAtMost(session.activeSeconds))
}

fun activityBuckets(
    sessions: List<ActivitySessionEntity>,
    period: ActivityPeriod,
    anchor: LocalDate,
    zone: ZoneId = ZoneId.systemDefault(),
): List<ActivityBucket> {
    val range = activityRange(period, anchor, zone)
    val startDate = range.start.atZone(zone).toLocalDate()
    val dates = when (period) {
        ActivityPeriod.DAY -> (0L until 6L).map { startDate.atStartOfDay(zone).plusHours(it * 4) }
        ActivityPeriod.WEEK -> (0L until 7L).map { startDate.plusDays(it).atStartOfDay(zone) }
        ActivityPeriod.MONTH -> (0L until java.time.temporal.ChronoUnit.DAYS.between(startDate, range.endExclusive.atZone(zone).toLocalDate())).map { startDate.plusDays(it).atStartOfDay(zone) }
        ActivityPeriod.YEAR -> (0L until 12L).map { startDate.plusMonths(it).atStartOfDay(zone) }
    }
    return dates.mapIndexed { index, bucketStart ->
        val bucketEnd: ZonedDateTime = when (period) {
            ActivityPeriod.DAY -> bucketStart.plusHours(4)
            ActivityPeriod.WEEK, ActivityPeriod.MONTH -> bucketStart.plusDays(1)
            ActivityPeriod.YEAR -> bucketStart.plusMonths(1)
        }
        val bucketRange = ActivityRange(bucketStart.toInstant(), bucketEnd.toInstant(), "")
        val byKind = sliceSessions(sessions, bucketRange).groupBy { ActivityKind.fromWire(it.session.kind) }
            .mapValues { (_, values) -> values.sumOf { it.seconds } }
        val label = when (period) {
            ActivityPeriod.DAY -> bucketStart.format(java.time.format.DateTimeFormatter.ofPattern("ha")).lowercase()
            ActivityPeriod.WEEK -> bucketStart.format(java.time.format.DateTimeFormatter.ofPattern("E")).take(1)
            ActivityPeriod.MONTH -> if (index % 5 == 0) bucketStart.dayOfMonth.toString() else ""
            ActivityPeriod.YEAR -> bucketStart.format(java.time.format.DateTimeFormatter.ofPattern("MMM"))
        }
        ActivityBucket(label, bucketStart.toLocalDate(), byKind)
    }
}

fun activityStreak(sessions: List<ActivitySessionEntity>, zone: ZoneId = ZoneId.systemDefault(), today: LocalDate = LocalDate.now(zone)): Int {
    val activeDays = sessions.asSequence().filter { it.deletedAt == null && it.activeSeconds >= 60 }
        .map { Instant.ofEpochMilli(it.startedAt).atZone(zone).toLocalDate() }.toSet()
    var cursor = if (today in activeDays) today else today.minusDays(1)
    var streak = 0
    while (cursor in activeDays) { streak++; cursor = cursor.minusDays(1) }
    return streak
}

fun formatActivityDuration(seconds: Long): String {
    val safe = seconds.coerceAtLeast(0)
    val hours = safe / 3600
    val minutes = (safe % 3600) / 60
    return when {
        hours > 0 -> "${hours}h ${minutes.toString().padStart(2, '0')}m"
        minutes > 0 -> "${minutes}m"
        else -> "<1m"
    }
}
