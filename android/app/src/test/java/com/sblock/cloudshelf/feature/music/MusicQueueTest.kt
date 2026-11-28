package com.sblock.cloudshelf.feature.music

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MusicQueueTest {
    private val album = listOf("t1", "t2", "t3")

    @Test fun tappingTheCurrentTrackToggles() {
        assertEquals(PlayAction.Toggle, decidePlayAction(album, "t2", album, "t2"))
    }

    @Test fun tappingAnotherQueuedTrackOfTheSameCollectionJumps() {
        assertEquals(PlayAction.SeekTo(2), decidePlayAction(album, "t2", album, "t3"))
        assertEquals(PlayAction.SeekTo(0), decidePlayAction(listOf("t3", "t1", "t2"), "t2", album, "t3"))
    }

    @Test fun tappingATrackOfAnotherCollectionReplacesTheQueueAtThatTrack() {
        assertEquals(PlayAction.Replace(1), decidePlayAction(album, "t2", listOf("x1", "x2"), "x2"))
        assertEquals(PlayAction.Replace(0), decidePlayAction(emptyList(), null, album, "t1"))
    }

    @Test fun aPartialOrExtendedQueueIsNotTheSameCollection() {
        assertEquals(PlayAction.Replace(0), decidePlayAction(album + "x9", "t2", album, "t1"))
        assertEquals(PlayAction.Replace(2), decidePlayAction(listOf("t1", "t2"), "t2", album, "t3"))
    }

    @Test fun collectionPlayResumesWhenAlreadyQueuedOtherwiseStartsAtTheTop() {
        assertEquals(PlayAction.Toggle, decidePlayAction(album, "t3", album, null))
        assertEquals(PlayAction.Replace(0), decidePlayAction(listOf("x1"), "x1", album, null))
        assertEquals(PlayAction.Replace(0), decidePlayAction(album, null, album, null))
    }

    @Test fun queueSnapshotRoundTripsAndRejectsJunk() {
        val snapshot = QueueSnapshot(listOf("a", "b"), 1, 42_000, true, 2, 1_700_000_000_000)

        assertEquals(snapshot, decodeQueueSnapshot(encodeQueueSnapshot(snapshot)))
        assertNull(decodeQueueSnapshot("not json"))
        assertNull(decodeQueueSnapshot(null))
        assertNull(decodeQueueSnapshot("""{"tracks":[],"index":0}"""))
        assertEquals(0, decodeQueueSnapshot("""{"tracks":["a"],"index":7,"positionMs":-5}""")!!.index)
        assertEquals(0L, decodeQueueSnapshot("""{"tracks":["a"],"index":7,"positionMs":-5}""")!!.positionMs)
    }

    @Test fun aQueuePausedPastTheIdleTimeoutIsStale() {
        val now = 10 * IDLE_QUEUE_TIMEOUT_MS
        assertEquals(true, QueueSnapshot(listOf("a"), 0, 0, false, 0, now - 60_000).isFresh(now))
        assertEquals(false, QueueSnapshot(listOf("a"), 0, 0, false, 0, now - IDLE_QUEUE_TIMEOUT_MS).isFresh(now))
        // Snapshots saved before playedAtMs existed are treated as stale.
        assertEquals(false, decodeQueueSnapshot("""{"tracks":["a"],"index":0}""")!!.isFresh(now))
    }

    @Test fun playbackTimeFormatsMinutesAndHours() {
        assertEquals("0:00", formatPlaybackTime(0))
        assertEquals("3:07", formatPlaybackTime(187_400))
        assertEquals("1:02:03", formatPlaybackTime(3_723_000))
        assertEquals("0:00", formatPlaybackTime(-10))
    }
}
