package com.sblock.cloudshelf.feature.video

/** Media3 preserves the item's key for every open, including later Range loads.
 * Subtitle requests have no video key and retain their separate source identity. */
internal fun videoSourceRevisionHeader(scheme: String?, key: String?): String? {
    if (scheme !in setOf("http", "https") || key == null) return null
    require(key.startsWith("video-sha256:")) { "A selected video revision is required." }
    val hash = key.removePrefix("video-sha256:")
    require(hash.matches(Regex("[a-f0-9]{64}"))) { "The selected video revision is invalid." }
    return "\"sha256-$hash\""
}
