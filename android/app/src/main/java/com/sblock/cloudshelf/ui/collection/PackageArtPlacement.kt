package com.sblock.cloudshelf.ui.collection

import com.sblock.cloudshelf.core.model.PackagePanel
import kotlin.math.abs

/** Full-source contain transform. Equal X/Y scale, no crop, no source byte changes. */
internal fun fittedArtworkPanel(sourceRatio: Float, targetRatio: Float): PackagePanel {
    require(sourceRatio.isFinite() && sourceRatio > 0f && targetRatio.isFinite() && targetRatio > 0f)
    return if (sourceRatio > targetRatio) {
        val inset = (1f - targetRatio / sourceRatio) / 2f
        PackagePanel(top = inset, bottom = 1f - inset)
    } else {
        val inset = (1f - sourceRatio / targetRatio) / 2f
        PackagePanel(left = inset, right = 1f - inset)
    }
}

/** Center-crop transform. It preserves X/Y scale while filling the declared face. */
internal fun croppedArtworkSource(sourceRatio: Float, targetRatio: Float): PackagePanel {
    require(sourceRatio.isFinite() && sourceRatio > 0f && targetRatio.isFinite() && targetRatio > 0f)
    return if (sourceRatio > targetRatio) {
        val inset = (1f - targetRatio / sourceRatio) / 2f
        PackagePanel(left = inset, right = 1f - inset)
    } else {
        val inset = (1f - sourceRatio / targetRatio) / 2f
        PackagePanel(top = inset, bottom = 1f - inset)
    }
}

/** Review signal for artwork that needs either explicit contain or crop handling. */
internal fun artworkGeometryConflict(sourceRatio: Float, targetRatio: Float): Boolean =
    abs(sourceRatio / targetRatio - 1f) > .02f

internal const val GeneratedLabelBackground: Int = 0xFF172629.toInt()
internal const val GeneratedLabelForeground: Int = 0xFFFFFFFF.toInt()
