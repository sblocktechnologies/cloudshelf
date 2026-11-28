package com.sblock.cloudshelf.data.api

import android.content.Context
import coil.ImageLoader
import coil.request.CachePolicy
import coil.request.ImageRequest
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** One loader/cache. Only explicitly versioned artwork opts into persistent caching. */
internal fun ImageLoader.Builder.artworkCacheDefaults(): ImageLoader.Builder =
    respectCacheHeaders(false).diskCachePolicy(CachePolicy.DISABLED)

internal fun isVersionedArtwork(url: String?): Boolean {
    val parsed = url?.toHttpUrlOrNull() ?: return false
    val revision = parsed.queryParameter("artworkRevision") ?: return false
    return revision.matches(Regex("[a-f0-9]{32}")) && parsed.encodedPath.matches(
        Regex("/api/v1/(items/[^/]+/(assets/[^/]+/[0-9]+|pages/0)|notebooks/[^/]+/cover)"),
    )
}

/** The full server URL includes the image revision and is Coil's shared cache key. */
internal fun artworkRequest(context: Context, url: String, maxDimension: Int = 1024): ImageRequest =
    ImageRequest.Builder(context)
        .data(url)
        .size(maxDimension)
        .allowHardware(false)
        .memoryCachePolicy(CachePolicy.ENABLED)
        // Older servers and non-artwork URLs must not become permanently stale.
        .diskCachePolicy(if (isVersionedArtwork(url)) CachePolicy.ENABLED else CachePolicy.DISABLED)
        .build()
