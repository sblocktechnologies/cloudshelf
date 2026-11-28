package com.sblock.cloudshelf.feature.music

/** Conditional range requests must keep the catalog edition used by Continue.
 * Local sources do not receive HTTP headers. Unknown identities stay unpinned. */
internal fun audioSourceRevisionHeader(scheme: String?, hash: String?): String? =
    hash?.lowercase(java.util.Locale.ROOT)?.takeIf { scheme?.lowercase(java.util.Locale.ROOT) in setOf("http", "https") && it.matches(Regex("[a-f0-9]{64}")) }
        ?.let { "\"sha256-$it\"" }
