package com.sblock.cloudshelf.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.util.AtomicFile
import android.view.View
import android.widget.RemoteViews
import androidx.core.graphics.drawable.toBitmap
import coil.Coil
import coil.ImageLoader
import coil.request.SuccessResult
import coil.size.Precision
import coil.size.Scale
import com.sblock.cloudshelf.CloudShelfApplication
import com.sblock.cloudshelf.MainActivity
import com.sblock.cloudshelf.R
import com.sblock.cloudshelf.data.api.artworkRequest
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.security.MessageDigest

internal const val EXTRA_WIDGET_ITEM_ID = "com.sblock.cloudshelf.widget.ITEM_ID"

abstract class BaseRecentlyOpenedWidgetProvider : AppWidgetProvider() {
    protected abstract val variant: RecentWidgetVariant

    override fun onUpdate(context: Context, manager: AppWidgetManager, appWidgetIds: IntArray) {
        val pending = goAsync()
        scope.launch {
            try {
                // App-widget broadcasts have a short system deadline. Slow cover requests must not
                // keep the broadcast pending long enough to show an application-not-responding dialog.
                withTimeoutOrNull(7_500) {
                    RecentWidgetRenderer.render(context.applicationContext, manager, appWidgetIds, variant)
                }
            } finally {
                pending.finish()
            }
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        manager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: android.os.Bundle,
    ) {
        onUpdate(context, manager, intArrayOf(appWidgetId))
    }

    private companion object {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    }
}

class RecentlyOpenedWidgetProvider : BaseRecentlyOpenedWidgetProvider() {
    override val variant = RecentWidgetVariant.COMPACT

    companion object {
        fun requestUpdate(context: Context) = RecentWidgetRenderer.requestAllUpdates(context)
    }
}

class RecentlyOpenedLargeWidgetProvider : BaseRecentlyOpenedWidgetProvider() {
    override val variant = RecentWidgetVariant.LARGE
}

class RecentlyOpenedTallWidgetProvider : BaseRecentlyOpenedWidgetProvider() {
    override val variant = RecentWidgetVariant.TALL
}

enum class RecentWidgetVariant(
    val layoutId: Int,
    val emptyId: Int,
    val openId: Int,
    val imageIds: IntArray,
    val clickIds: IntArray,
    val titleIds: IntArray,
    /** Grid variants draw covers as tilted books and keep empty slots in place. */
    val grid: Boolean,
) {
    COMPACT(
        R.layout.widget_recently_opened,
        R.id.recent_empty_message,
        R.id.open_cloudshelf,
        intArrayOf(R.id.recent_item_1, R.id.recent_item_2, R.id.recent_item_3, R.id.recent_item_4, R.id.recent_item_5),
        intArrayOf(R.id.recent_item_1, R.id.recent_item_2, R.id.recent_item_3, R.id.recent_item_4, R.id.recent_item_5),
        intArrayOf(),
        false,
    ),
    LARGE(
        R.layout.widget_recently_opened_large,
        R.id.large_recent_empty_message,
        R.id.large_open_cloudshelf,
        intArrayOf(R.id.large_recent_image_1, R.id.large_recent_image_2, R.id.large_recent_image_3, R.id.large_recent_image_4, R.id.large_recent_image_5),
        intArrayOf(R.id.large_recent_image_1, R.id.large_recent_image_2, R.id.large_recent_image_3, R.id.large_recent_image_4, R.id.large_recent_image_5),
        intArrayOf(),
        true,
    ),
    TALL(
        R.layout.widget_recently_opened_tall,
        R.id.tall_recent_empty_message,
        R.id.tall_open_cloudshelf,
        TALL_IMAGE_IDS,
        TALL_IMAGE_IDS,
        intArrayOf(),
        true,
    ),
}

private val TALL_IMAGE_IDS = intArrayOf(
    R.id.tall_recent_image_1, R.id.tall_recent_image_2, R.id.tall_recent_image_3, R.id.tall_recent_image_4,
    R.id.tall_recent_image_5, R.id.tall_recent_image_6, R.id.tall_recent_image_7, R.id.tall_recent_image_8,
    R.id.tall_recent_image_9, R.id.tall_recent_image_10, R.id.tall_recent_image_11,
)

private object RecentWidgetRenderer {
    private val providers = listOf(
        RecentlyOpenedWidgetProvider::class.java,
        RecentlyOpenedLargeWidgetProvider::class.java,
        RecentlyOpenedTallWidgetProvider::class.java,
    )

    fun requestAllUpdates(context: Context) {
        val manager = AppWidgetManager.getInstance(context)
        providers.forEach { provider ->
            val ids = manager.getAppWidgetIds(ComponentName(context, provider))
            if (ids.isNotEmpty()) {
                context.sendBroadcast(
                    Intent(context, provider)
                        .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids),
                )
            }
        }
    }

    suspend fun render(
        context: Context,
        manager: AppWidgetManager,
        widgetIds: IntArray,
        variant: RecentWidgetVariant,
    ) {
        val recent = RecentlyOpenedStore.read(context).take(variant.imageIds.size)
        pruneCachedCovers(context, recent.map { it.id }.toSet(), variant)
        val placeholders = recent.mapIndexed { index, item ->
            readCachedCover(context, item.id, variant) ?: WidgetCoverRenderer.titleCard(item.title).let { source ->
                if (variant.grid) WidgetCoverRenderer.render(source, index) else source
            }
        }
        // Publish a complete widget immediately. Media slots use a title card while a real
        // cover is being read from cache or fetched, never the CloudShelf launcher icon.
        withContext(Dispatchers.Main) {
            widgetIds.forEach { widgetId ->
                val views = RemoteViews(context.packageName, variant.layoutId)
                views.setOnClickPendingIntent(variant.openId, appPendingIntent(context))
                views.setViewVisibility(variant.emptyId, if (recent.isEmpty()) View.VISIBLE else View.GONE)
                variant.imageIds.indices.forEach { index ->
                    val item = recent.getOrNull(index)
                    val imageId = variant.imageIds[index]
                    val clickId = variant.clickIds[index]
                    views.setViewVisibility(
                        clickId,
                        if (item != null) View.VISIBLE
                        else if (variant.grid) View.INVISIBLE
                        else View.GONE,
                    )
                    if (item != null) {
                        views.setImageViewBitmap(imageId, placeholders[index])
                        variant.titleIds.getOrNull(index)?.let { views.setTextViewText(it, item.title) }
                        views.setContentDescription(clickId, "Open ${item.title}")
                        views.setOnClickPendingIntent(clickId, itemPendingIntent(context, item.id))
                    }
                }
                manager.updateAppWidget(widgetId, views)
            }
        }

        val imageLoader = Coil.imageLoader(context)
        coroutineScope {
            recent.mapIndexed { index, item ->
                async {
                    val currentUrl = currentCoverUrl(context, item) ?: return@async
                    val cover = withTimeoutOrNull(6_000) {
                        loadArtwork(context, imageLoader, currentUrl, variant)
                    } ?: return@async
                    val displayed = if (variant.grid) WidgetCoverRenderer.render(cover, index) else cover
                    writeCachedCover(context, item.id, variant, displayed)
                    withContext(Dispatchers.Main) {
                        widgetIds.forEach { widgetId ->
                            RemoteViews(context.packageName, variant.layoutId).also { partial ->
                                partial.setImageViewBitmap(variant.imageIds[index], displayed)
                                manager.partiallyUpdateAppWidget(widgetId, partial)
                            }
                        }
                    }
                }
            }.awaitAll()
        }
    }

    private suspend fun loadArtwork(
        context: Context,
        imageLoader: ImageLoader,
        url: String,
        variant: RecentWidgetVariant,
    ) = try {
        val width = if (variant.grid) WidgetCoverRenderer.WIDTH else 160
        val height = if (variant.grid) WidgetCoverRenderer.HEIGHT else 220
        val request = artworkRequest(context, url, maxOf(width, height)).newBuilder()
            .size(width, height)
            .precision(Precision.EXACT)
            .scale(Scale.FIT)
            .allowHardware(false)
            .build()
        (imageLoader.execute(request) as? SuccessResult)?.drawable?.toBitmap()
    } catch (_: Throwable) {
        null
    }

    private suspend fun currentCoverUrl(context: Context, item: RecentlyOpenedItem): String? {
        val current = (context.applicationContext as CloudShelfApplication).database.catalogDao().item(item.id)
            ?.artwork?.filter { it.role == "cover" }?.minByOrNull { it.ordinal }?.url
        return current ?: item.coverUrl
    }

    private fun coverFile(context: Context, itemId: String, variant: RecentWidgetVariant): File {
        val key = MessageDigest.getInstance("SHA-256")
            .digest(itemId.toByteArray())
            .joinToString("") { "%02x".format(it) }
        return File(context.filesDir, "widget-covers/${variant.name.lowercase()}/$key.png")
    }

    private fun pruneCachedCovers(context: Context, itemIds: Set<String>, variant: RecentWidgetVariant) {
        val retained = itemIds.map { coverFile(context, it, variant).name }.toSet()
        File(context.filesDir, "widget-covers/${variant.name.lowercase()}").listFiles()?.forEach { file ->
            if (file.name !in retained) file.delete()
        }
    }

    private fun readCachedCover(context: Context, itemId: String, variant: RecentWidgetVariant): Bitmap? =
        coverFile(context, itemId, variant).takeIf(File::isFile)?.let { file ->
            runCatching { BitmapFactory.decodeFile(file.absolutePath) }.getOrNull()
        }

    private fun writeCachedCover(context: Context, itemId: String, variant: RecentWidgetVariant, bitmap: Bitmap) {
        val file = coverFile(context, itemId, variant)
        file.parentFile?.mkdirs()
        val atomic = AtomicFile(file)
        val output = atomic.startWrite()
        try {
            check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, output))
            atomic.finishWrite(output)
        } catch (failure: Throwable) {
            atomic.failWrite(output)
        }
    }

    private fun appPendingIntent(context: Context): PendingIntent = PendingIntent.getActivity(
        context,
        1,
        Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun itemPendingIntent(context: Context, itemId: String): PendingIntent = PendingIntent.getActivity(
        context,
        itemId.hashCode(),
        Intent(context, MainActivity::class.java)
            .setData(Uri.parse("cloudshelf://recent/${Uri.encode(itemId)}"))
            .putExtra(EXTRA_WIDGET_ITEM_ID, itemId)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )
}
