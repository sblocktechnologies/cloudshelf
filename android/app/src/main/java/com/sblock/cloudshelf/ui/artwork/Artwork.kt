package com.sblock.cloudshelf.ui.artwork

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.core.graphics.drawable.toBitmap
import coil.Coil
import coil.ImageLoader
import coil.request.SuccessResult
import com.sblock.cloudshelf.data.api.artworkRequest
import kotlin.math.max
import kotlin.math.min

/** Used by both flat images and projected packages, with no second bitmap cache. */
@Composable
internal fun rememberArtworkBitmap(
    url: String?,
    maxDimension: Int = 1024,
    imageLoader: ImageLoader = Coil.imageLoader(LocalContext.current),
): Bitmap? {
    val context = LocalContext.current
    val retryGeneration by rememberUpdatedState(LocalArtworkRetryGeneration.current)
    var bitmap by remember(url, maxDimension, imageLoader) { mutableStateOf<Bitmap?>(null) }
    LaunchedEffect(url, maxDimension, imageLoader) {
        if (url == null) return@LaunchedEffect
        // Collect serially: an event does not cancel an in-flight load. Only a
        // missing/failed image retries; successful images stay on screen.
        snapshotFlow { retryGeneration }.collect {
            if (bitmap == null) {
                val result = imageLoader.execute(artworkRequest(context, url, maxDimension))
                if (result is SuccessResult) {
                    val drawable = result.drawable
                    val width = drawable.intrinsicWidth.coerceAtLeast(1)
                    val height = drawable.intrinsicHeight.coerceAtLeast(1)
                    val scale = min(1f, maxDimension.toFloat() / max(width, height))
                    bitmap = drawable.toBitmap(
                        (width * scale).toInt().coerceAtLeast(1),
                        (height * scale).toInt().coerceAtLeast(1),
                    )
                }
            }
        }
    }
    return bitmap
}

@Composable
internal fun ArtworkImage(
    url: String?,
    contentDescription: String?,
    modifier: Modifier = Modifier,
    contentScale: ContentScale = ContentScale.Fit,
    alpha: Float = 1f,
) {
    val bitmap = rememberArtworkBitmap(url)
    if (bitmap == null) Box(modifier)
    else Image(bitmap.asImageBitmap(), contentDescription, modifier, contentScale = contentScale, alpha = alpha)
}
