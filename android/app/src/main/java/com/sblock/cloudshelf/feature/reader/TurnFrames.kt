package com.sblock.cloudshelf.feature.reader

import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.FrameMetrics
import android.view.Window
import com.sblock.cloudshelf.BuildConfig

/**
 * Times the frames of one page turn and logs a line for it, so a jittery turn can be traced to the stage
 * that was slow: the UI thread, handing the frame to the render thread, or the GPU. Debug builds only.
 * Read it with `adb logcat -s TurnFrames`.
 */
internal object TurnFrames {
    private const val TAG = "TurnFrames"
    private val thread by lazy { HandlerThread(TAG).apply { start() } }
    private val handler by lazy { Handler(thread.looper) }
    private var window: Window? = null
    private var label = ""
    private var startedAt = 0L
    private val total = ArrayList<Float>()
    private val ui = ArrayList<Float>()
    private val sync = ArrayList<Float>()
    private val gpu = ArrayList<Float>()

    private val listener = Window.OnFrameMetricsAvailableListener { _, metrics, _ ->
        fun ms(id: Int) = metrics.getMetric(id) / 1_000_000f
        synchronized(this) {
            total += ms(FrameMetrics.TOTAL_DURATION)
            ui += ms(FrameMetrics.INPUT_HANDLING_DURATION) + ms(FrameMetrics.ANIMATION_DURATION) +
                ms(FrameMetrics.LAYOUT_MEASURE_DURATION) + ms(FrameMetrics.DRAW_DURATION)
            sync += ms(FrameMetrics.SYNC_DURATION)
            gpu += ms(FrameMetrics.COMMAND_ISSUE_DURATION) + ms(FrameMetrics.SWAP_BUFFERS_DURATION)
        }
    }

    /** Starts timing a turn in [window]. [label] names the reader and how the turn began. */
    fun begin(window: Window?, label: String) {
        if (!BuildConfig.DEBUG || window == null) return
        end()
        synchronized(this) { total.clear(); ui.clear(); sync.clear(); gpu.clear() }
        this.window = window
        this.label = label
        startedAt = SystemClock.uptimeMillis()
        runCatching { window.addOnFrameMetricsAvailableListener(listener, handler) }
    }

    /** Ends the turn and logs it, with how it ended when that is news. Safe to call when no turn is being timed. */
    fun end(outcome: String? = null) {
        val timed = window ?: return
        window = null
        val elapsed = SystemClock.uptimeMillis() - startedAt
        val name = if (outcome == null) label else "$label, $outcome"
        // Metrics for the last frames arrive a little after they are drawn.
        handler.postDelayed({
            runCatching { timed.removeOnFrameMetricsAvailableListener(listener) }
            synchronized(this) {
                if (total.isEmpty()) {
                    Log.d(TAG, "$name: ${elapsed}ms, no frames")
                    return@postDelayed
                }
                val budget = 1000f / (timed.windowManager?.defaultDisplay?.refreshRate?.takeIf { it > 1f } ?: 60f)
                fun worst(values: List<Float>) = values.max()
                fun mean(values: List<Float>) = values.sum() / values.size
                Log.d(
                    TAG,
                    "$name: ${elapsed}ms frames=${total.size} budget=${"%.1f".format(budget)}ms late=${total.count { it > budget * 1.5f }} " +
                        "total mean=${"%.1f".format(mean(total))} worst=${"%.1f".format(worst(total))} | " +
                        "ui mean=${"%.1f".format(mean(ui))} worst=${"%.1f".format(worst(ui))} | " +
                        "sync worst=${"%.1f".format(worst(sync))} | gpu mean=${"%.1f".format(mean(gpu))} worst=${"%.1f".format(worst(gpu))} | " +
                        "frames=${total.joinToString(",") { "%.0f".format(it) }} | ui=${ui.joinToString(",") { "%.0f".format(it) }}",
                )
            }
        }, 120)
    }
}
