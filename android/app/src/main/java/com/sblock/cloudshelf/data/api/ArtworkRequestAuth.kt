package com.sblock.cloudshelf.data.api

import java.net.URI

/** Returns a bearer header only when an artwork URL belongs to the configured CloudShelf origin. */
internal fun artworkAuthorizationHeader(baseUrl: String, token: String?, artworkUrl: String): String? {
    if (token.isNullOrBlank()) return null
    return runCatching {
        val base = URI(baseUrl)
        val artwork = base.resolve(artworkUrl)
        val sameOrigin = base.scheme.equals(artwork.scheme, ignoreCase = true) &&
            base.host.equals(artwork.host, ignoreCase = true) &&
            effectivePort(base) == effectivePort(artwork) &&
            base.scheme.lowercase() in setOf("http", "https")
        if (sameOrigin) "Bearer $token" else null
    }.getOrNull()
}

private fun effectivePort(uri: URI): Int = when {
    uri.port >= 0 -> uri.port
    uri.scheme.equals("https", ignoreCase = true) -> 443
    else -> 80
}
