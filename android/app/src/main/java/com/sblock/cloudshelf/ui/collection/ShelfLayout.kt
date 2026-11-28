package com.sblock.cloudshelf.ui.collection

import androidx.compose.ui.unit.dp
import androidx.compose.runtime.staticCompositionLocalOf
import com.sblock.cloudshelf.core.model.MediaItem

internal val LocalShelfDpPerMm = staticCompositionLocalOf { ShelfLayout.dpPerMm }

/** Preview density selected from same-art comparisons. Viewport width never stretches the objects. */
internal object ShelfLayout {
    const val dpPerMm = 1f
    val referenceHeight = (210f * dpPerMm).dp
    val gap = 2.dp
    val foot = 12.dp
    val lift = 7.dp
    val headroom = 12.dp
    fun stageHeight(items: List<MediaItem>, scale: Float = dpPerMm) =
        ((items.maxOfOrNull { physicalPackageSpec(it).record.heightMm } ?: 210f) * scale).dp + foot + headroom
}

internal object SpineMotion {
    const val widthDamping = .82f
    const val widthStiffness = 720f
    const val revealDamping = .78f
    const val revealStiffness = 680f
    const val liftDamping = .74f
    const val liftStiffness = 760f
}
