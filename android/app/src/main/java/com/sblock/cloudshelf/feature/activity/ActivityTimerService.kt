package com.sblock.cloudshelf.feature.activity

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.MainActivity
import com.sblock.cloudshelf.R
import com.sblock.cloudshelf.data.ActivityKind
import com.sblock.cloudshelf.data.ActivitySource
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

class ActivityTimerService : Service() {
    private val preferences by lazy { getSharedPreferences(PREFERENCES, MODE_PRIVATE) }
    private val handler = Handler(Looper.getMainLooper())
    private var timer: TimerState? = null
    private var foregroundMonitor: ForegroundAppMonitor? = null
    private var usageCheckedAt = 0L
    private var backgroundStopPending = false
    private var tickCount = 0
    private val ticker = object : Runnable {
        override fun run() {
            timer = timer?.let(::currentState)
            current.value = timer
            if (shouldStopForBackground()) {
                stopAfterBackgroundBackup()
                return
            }
            if (++tickCount % 15 == 0) timer?.let(::persist)
            if ((timer?.elapsedSeconds ?: 0) >= 86_400) {
                stopTimer()
                return
            }
            timer?.let { getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(it)) }
            handler.postDelayed(this, 1_000)
        }
    }

    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Activity timer", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Tracks time spent with a CloudShelf item"
                setShowBadge(false)
            },
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> startTimer(intent)
            ACTION_PAUSE -> pauseTimer()
            ACTION_RESUME -> resumeTimer()
            ACTION_STOP -> stopTimer()
            ACTION_RESTORE_AFTER_BOOT -> restoreTimer(pausedAfterRestart = true)
            ACTION_RESTORE, null -> restoreTimer()
        }
        return START_STICKY
    }

    private fun startTimer(intent: Intent) {
        if (timer != null || preferences.getBoolean(KEY_ACTIVE, false)) {
            restoreTimer()
            return
        }
        val itemId = intent.getStringExtra(EXTRA_ITEM_ID).orEmpty()
        val title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        val kind = intent.getStringExtra(EXTRA_KIND)?.let(ActivityKind::fromWire) ?: ActivityKind.PLAY
        val monitoredPackage = intent.getStringExtra(EXTRA_MONITORED_PACKAGE)?.takeIf(String::isNotBlank)
        if (itemId.isBlank() || title.isBlank()) { stopSelf(); return }
        val now = System.currentTimeMillis()
        timer = TimerState(itemId, title, kind, now, now, 0, paused = false, monitoredPackage)
        persist(timer!!)
        beginForeground(timer!!)
    }

    private fun restoreTimer(pausedAfterRestart: Boolean = false) {
        val restored = readTimer() ?: run { stopSelf(); return }
        timer = if (pausedAfterRestart) restored.copy(paused = true, segmentStartedAt = System.currentTimeMillis()) else currentState(restored)
        persist(timer!!)
        beginForeground(timer!!)
    }

    private fun beginForeground(value: TimerState) {
        current.value = value
        foregroundMonitor = value.monitoredPackage?.let(::ForegroundAppMonitor)
        usageCheckedAt = (value.startedAt - USAGE_EVENT_LOOKBACK_MILLIS).coerceAtLeast(0)
        val notice = notification(value)
        if (Build.VERSION.SDK_INT >= 34) startForeground(NOTIFICATION_ID, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(NOTIFICATION_ID, notice)
        tickCount = 0
        handler.removeCallbacks(ticker)
        handler.postDelayed(ticker, 1_000)
    }

    private fun pauseTimer() {
        val value = timer ?: readTimer() ?: return
        if (value.paused) return
        val updated = currentState(value).copy(paused = true, segmentStartedAt = System.currentTimeMillis())
        timer = updated
        persist(updated)
        current.value = updated
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(updated))
    }

    private fun resumeTimer() {
        val value = timer ?: readTimer() ?: return
        if (!value.paused) return
        val updated = value.copy(paused = false, segmentStartedAt = System.currentTimeMillis())
        timer = updated
        persist(updated)
        current.value = updated
        getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(updated))
    }

    private fun stopTimer() {
        val value = timer ?: readTimer()
        if (value != null) {
            val ended = currentState(value)
            if (ended.elapsedSeconds >= 60) {
                val app = application as CloudShelfApplication
                app.applicationScope.launch {
                    app.activityRepository.record(
                        ended.itemId, ended.kind, ended.startedAt, System.currentTimeMillis(),
                        ended.elapsedSeconds.coerceAtMost(86_400), ActivitySource.TIMER,
                    )
                }
            }
        }
        preferences.edit().clear().apply()
        timer = null
        foregroundMonitor = null
        usageCheckedAt = 0L
        backgroundStopPending = false
        current.value = null
        handler.removeCallbacks(ticker)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun currentState(value: TimerState): TimerState {
        if (value.paused) return value
        val now = System.currentTimeMillis()
        val added = ((now - value.segmentStartedAt).coerceAtLeast(0) / 1000)
        return value.copy(elapsedSeconds = (value.elapsedSeconds + added).coerceAtMost(86_400), segmentStartedAt = now)
    }

    private fun shouldStopForBackground(): Boolean {
        val monitor = foregroundMonitor ?: return false
        val now = System.currentTimeMillis()
        val from = usageCheckedAt.coerceAtMost(now)
        val events = runCatching {
            getSystemService(UsageStatsManager::class.java).queryEvents(from, now)
        }.getOrNull() ?: return false
        val event = UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(event)
            monitor.accept(event.packageName.orEmpty(), event.eventType, event.timeStamp)
        }
        usageCheckedAt = now
        return monitor.shouldStop(now)
    }

    private fun stopAfterBackgroundBackup() {
        if (backgroundStopPending) return
        val itemId = timer?.itemId ?: run { stopTimer(); return }
        backgroundStopPending = true
        val app = application as CloudShelfApplication
        app.applicationScope.launch {
            runCatching { app.gameSaveSync.captureBackgrounded(itemId) }
                .onFailure { Log.e(TAG, "Could not retain backgrounded game state", it) }
            // Keep this foreground service alive until the stable source copy is
            // durable. Stopping first would let Android kill the process halfway.
            handler.post(::stopTimer)
        }
    }

    private fun persist(value: TimerState) {
        preferences.edit().putBoolean(KEY_ACTIVE, true).putString(KEY_ITEM, value.itemId).putString(KEY_TITLE, value.title)
            .putString(KEY_KIND, value.kind.wire).putLong(KEY_STARTED, value.startedAt).putLong(KEY_SEGMENT, value.segmentStartedAt)
            .putLong(KEY_ELAPSED, value.elapsedSeconds).putBoolean(KEY_PAUSED, value.paused)
            .putString(KEY_MONITORED_PACKAGE, value.monitoredPackage).apply()
    }

    private fun readTimer(): TimerState? {
        if (!preferences.getBoolean(KEY_ACTIVE, false)) return null
        val itemId = preferences.getString(KEY_ITEM, null) ?: return null
        val title = preferences.getString(KEY_TITLE, null) ?: return null
        return TimerState(itemId, title, ActivityKind.fromWire(preferences.getString(KEY_KIND, "play").orEmpty()),
            preferences.getLong(KEY_STARTED, System.currentTimeMillis()), preferences.getLong(KEY_SEGMENT, System.currentTimeMillis()),
            preferences.getLong(KEY_ELAPSED, 0), preferences.getBoolean(KEY_PAUSED, false),
            preferences.getString(KEY_MONITORED_PACKAGE, null))
    }

    private fun notification(value: TimerState): Notification {
        val content = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val pauseAction = if (value.paused) ACTION_RESUME else ACTION_PAUSE
        val pauseLabel = if (value.paused) "Resume" else "Pause"
        val pause = PendingIntent.getService(this, 1, Intent(this, ActivityTimerService::class.java).setAction(pauseAction), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val stop = PendingIntent.getService(this, 2, Intent(this, ActivityTimerService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.app_icon_monochrome)
            .setContentTitle(value.title)
            .setContentText("${if (value.paused) "Paused" else "Tracking"} · ${formatDuration(value.elapsedSeconds)}")
            .setContentIntent(content).setOnlyAlertOnce(true).setOngoing(true).setSilent(true)
            .addAction(0, pauseLabel, pause).addAction(0, "Stop", stop).build()
    }

    override fun onDestroy() {
        handler.removeCallbacks(ticker)
        timer?.let { persist(currentState(it)) }
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    data class TimerState(
        val itemId: String,
        val title: String,
        val kind: ActivityKind,
        val startedAt: Long,
        val segmentStartedAt: Long,
        val elapsedSeconds: Long,
        val paused: Boolean,
        val monitoredPackage: String? = null,
    )

    companion object {
        private const val TAG = "ActivityTimerService"
        private const val CHANNEL = "cloudshelf-activity-timer"
        private const val NOTIFICATION_ID = 7412
        private const val PREFERENCES = "activity_timer"
        private const val KEY_ACTIVE = "active"
        private const val KEY_ITEM = "item"
        private const val KEY_TITLE = "title"
        private const val KEY_KIND = "kind"
        private const val KEY_STARTED = "started"
        private const val KEY_SEGMENT = "segment"
        private const val KEY_ELAPSED = "elapsed"
        private const val KEY_PAUSED = "paused"
        private const val KEY_MONITORED_PACKAGE = "monitored_package"
        private const val EXTRA_ITEM_ID = "item_id"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_KIND = "kind"
        private const val EXTRA_MONITORED_PACKAGE = "monitored_package"
        private const val USAGE_EVENT_LOOKBACK_MILLIS = 10_000L
        private const val ACTION_START = "com.sblock.cloudshelf.activity.START"
        private const val ACTION_RESTORE = "com.sblock.cloudshelf.activity.RESTORE"
        private const val ACTION_RESTORE_AFTER_BOOT = "com.sblock.cloudshelf.activity.RESTORE_AFTER_BOOT"
        private const val ACTION_PAUSE = "com.sblock.cloudshelf.activity.PAUSE"
        private const val ACTION_RESUME = "com.sblock.cloudshelf.activity.RESUME"
        private const val ACTION_STOP = "com.sblock.cloudshelf.activity.STOP"
        private val current = MutableStateFlow<TimerState?>(null)
        val state: StateFlow<TimerState?> = current

        fun start(context: Context, itemId: String, title: String, kind: ActivityKind, monitoredPackage: String? = null) {
            ContextCompat.startForegroundService(context, Intent(context, ActivityTimerService::class.java).setAction(ACTION_START)
                .putExtra(EXTRA_ITEM_ID, itemId).putExtra(EXTRA_TITLE, title).putExtra(EXTRA_KIND, kind.wire)
                .putExtra(EXTRA_MONITORED_PACKAGE, monitoredPackage))
        }
        fun restore(context: Context) {
            if (context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getBoolean(KEY_ACTIVE, false)) {
                ContextCompat.startForegroundService(context, Intent(context, ActivityTimerService::class.java).setAction(ACTION_RESTORE))
            }
        }
        fun restoreAfterBoot(context: Context) {
            if (context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getBoolean(KEY_ACTIVE, false)) {
                ContextCompat.startForegroundService(context, Intent(context, ActivityTimerService::class.java).setAction(ACTION_RESTORE_AFTER_BOOT))
            }
        }
        fun pause(context: Context) = context.startService(Intent(context, ActivityTimerService::class.java).setAction(ACTION_PAUSE))
        fun resume(context: Context) = context.startService(Intent(context, ActivityTimerService::class.java).setAction(ACTION_RESUME))
        fun stop(context: Context) = context.startService(Intent(context, ActivityTimerService::class.java).setAction(ACTION_STOP))
    }
}

internal fun formatDuration(seconds: Long): String {
    val hours = seconds / 3600
    val minutes = (seconds % 3600) / 60
    return if (hours > 0) "${hours}h ${minutes.toString().padStart(2, '0')}m" else "${minutes}m"
}
