package com.sblock.cloudshelf.ui.collection

import org.junit.Assert.assertEquals
import org.junit.Test

class DownloadEstimateTest {
    @Test fun formatsTransferSpeedAndShortEta() {
        assertEquals(
            "1.7 MB/s · 9 min left",
            formatDownloadEstimate(DownloadEstimate(bytesPerSecond = 1_700_000, secondsRemaining = 501)),
        )
    }

    @Test fun formatsLongEta() {
        assertEquals(
            "850 KB/s · 1 hr 2 min left",
            formatDownloadEstimate(DownloadEstimate(bytesPerSecond = 850_000, secondsRemaining = 3_661)),
        )
    }
}
