package com.sblock.cloudshelf.ui.collection

import android.os.SystemClock
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaItem
import java.util.Locale
import kotlin.math.ceil
import kotlin.math.roundToLong

internal data class DownloadEstimate(val bytesPerSecond: Long, val secondsRemaining: Long)

@Composable
internal fun rememberDownloadEstimate(item: MediaItem): DownloadEstimate? {
    val totalBytes = remember(item.id, item.files) { item.files.sumOf { it.size }.coerceAtLeast(1L) }
    var previousBytes by remember(item.id) { mutableLongStateOf(0L) }
    var previousTime by remember(item.id) { mutableLongStateOf(0L) }
    var smoothedSpeed by remember(item.id) { mutableStateOf(0.0) }
    var estimate by remember(item.id) { mutableStateOf<DownloadEstimate?>(null) }

    LaunchedEffect(item.downloadState, item.downloadProgress, totalBytes) {
        if (item.downloadState != DownloadState.DOWNLOADING) {
            previousBytes = 0L
            previousTime = 0L
            smoothedSpeed = 0.0
            estimate = null
            return@LaunchedEffect
        }
        val now = SystemClock.elapsedRealtime()
        val bytes = (item.downloadProgress.coerceIn(0f, 1f) * totalBytes).toLong()
        if (previousTime == 0L || bytes < previousBytes) {
            previousBytes = bytes
            previousTime = now
            estimate = null
            return@LaunchedEffect
        }
        val elapsedMillis = now - previousTime
        val addedBytes = bytes - previousBytes
        if (elapsedMillis >= 750L && addedBytes > 0L) {
            val currentSpeed = addedBytes * 1_000.0 / elapsedMillis
            smoothedSpeed = if (smoothedSpeed == 0.0) currentSpeed else smoothedSpeed * 0.75 + currentSpeed * 0.25
            val remaining = (totalBytes - bytes).coerceAtLeast(0L)
            estimate = DownloadEstimate(
                bytesPerSecond = smoothedSpeed.roundToLong().coerceAtLeast(1L),
                secondsRemaining = (remaining / smoothedSpeed).roundToLong().coerceAtLeast(0L),
            )
            previousBytes = bytes
            previousTime = now
        }
    }
    return estimate
}

internal fun formatDownloadEstimate(estimate: DownloadEstimate): String {
    val speed = if (estimate.bytesPerSecond >= 1_000_000L) {
        String.format(Locale.ROOT, "%.1f MB/s", estimate.bytesPerSecond / 1_000_000.0)
    } else {
        "${(estimate.bytesPerSecond / 1_000L).coerceAtLeast(1L)} KB/s"
    }
    val remaining = when {
        estimate.secondsRemaining < 60L -> "${estimate.secondsRemaining.coerceAtLeast(1L)} sec left"
        estimate.secondsRemaining < 3_600L -> "${ceil(estimate.secondsRemaining / 60.0).toLong()} min left"
        else -> {
            val hours = estimate.secondsRemaining / 3_600L
            val minutes = ceil((estimate.secondsRemaining % 3_600L) / 60.0).toLong()
            if (minutes == 0L) "$hours hr left" else "$hours hr $minutes min left"
        }
    }
    return "$speed · $remaining"
}
