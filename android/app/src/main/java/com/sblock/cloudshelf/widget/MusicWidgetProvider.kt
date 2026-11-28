package com.sblock.cloudshelf.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.drawable.BitmapDrawable
import android.view.KeyEvent
import android.view.View
import android.widget.RemoteViews
import androidx.media3.common.MediaItem
import coil.imageLoader
import coil.request.ImageRequest
import com.sblock.cloudshelf.MainActivity
import com.sblock.cloudshelf.R
import com.sblock.cloudshelf.feature.music.MusicPlayerService

/**
 * A transport widget: the current track's cover, title, artist, and previous, play or pause, and
 * next. The buttons send media button events to the music service, the same path a headset
 * uses, so they work whether the app is open or not. The service pushes updates on every change.
 */
class MusicWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        render(context, appWidgetManager, appWidgetIds, lastItem, lastPlaying)
    }

    companion object {
        @Volatile private var lastItem: MediaItem? = null
        @Volatile private var lastPlaying: Boolean = false
        @Volatile private var lastArtwork: Pair<String, Bitmap>? = null

        /** Called by the service on every transport change. Cheap when no widget is placed. */
        fun update(context: Context, item: MediaItem?, playing: Boolean) {
            lastItem = item
            lastPlaying = playing
            val manager = AppWidgetManager.getInstance(context) ?: return
            val ids = manager.getAppWidgetIds(ComponentName(context, MusicWidgetProvider::class.java))
            if (ids.isEmpty()) return
            render(context, manager, ids, item, playing)
        }

        private fun render(context: Context, manager: AppWidgetManager, ids: IntArray, item: MediaItem?, playing: Boolean) {
            val views = RemoteViews(context.packageName, R.layout.widget_music)
            views.setOnClickPendingIntent(R.id.music_widget_root, openApp(context))
            views.setViewVisibility(R.id.music_widget_empty, if (item == null) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.music_widget_body, if (item == null) View.GONE else View.VISIBLE)
            if (item != null) {
                views.setTextViewText(R.id.music_widget_title, item.mediaMetadata.title ?: "")
                views.setTextViewText(R.id.music_widget_artist, item.mediaMetadata.artist ?: "")
                views.setImageViewResource(R.id.music_widget_play, if (playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
                views.setContentDescription(R.id.music_widget_play, if (playing) "Pause" else "Play")
                views.setOnClickPendingIntent(R.id.music_widget_previous, mediaButton(context, KeyEvent.KEYCODE_MEDIA_PREVIOUS))
                views.setOnClickPendingIntent(R.id.music_widget_play, mediaButton(context, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE))
                views.setOnClickPendingIntent(R.id.music_widget_next, mediaButton(context, KeyEvent.KEYCODE_MEDIA_NEXT))
                val artworkUrl = item.mediaMetadata.artworkUri?.toString()
                val cached = lastArtwork?.takeIf { it.first == artworkUrl }?.second
                if (cached != null) views.setImageViewBitmap(R.id.music_widget_art, cached)
                else views.setImageViewResource(R.id.music_widget_art, R.drawable.ic_widget_disc)
                manager.updateAppWidget(ids, views)
                if (cached == null && artworkUrl != null) loadArtwork(context, manager, ids, artworkUrl, views)
            } else {
                manager.updateAppWidget(ids, views)
            }
        }

        private fun loadArtwork(context: Context, manager: AppWidgetManager, ids: IntArray, url: String, views: RemoteViews) {
            val request = ImageRequest.Builder(context)
                .data(url)
                .size(256)
                .allowHardware(false)
                .target(onSuccess = { drawable ->
                    val bitmap = (drawable as? BitmapDrawable)?.bitmap ?: return@target
                    lastArtwork = url to bitmap
                    // Only publish if this is still the current track's artwork.
                    if (lastItem?.mediaMetadata?.artworkUri?.toString() == url) {
                        views.setImageViewBitmap(R.id.music_widget_art, bitmap)
                        manager.updateAppWidget(ids, views)
                    }
                })
                .build()
            context.imageLoader.enqueue(request)
        }

        private fun mediaButton(context: Context, keyCode: Int): PendingIntent {
            val intent = Intent(Intent.ACTION_MEDIA_BUTTON)
                .setComponent(ComponentName(context, MusicPlayerService::class.java))
                .putExtra(Intent.EXTRA_KEY_EVENT, KeyEvent(KeyEvent.ACTION_DOWN, keyCode))
            return PendingIntent.getForegroundService(context, keyCode, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }

        private fun openApp(context: Context): PendingIntent = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
