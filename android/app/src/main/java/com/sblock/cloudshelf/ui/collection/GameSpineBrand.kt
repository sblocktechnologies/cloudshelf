package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import com.sblock.cloudshelf.R
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.core.model.MediaItem

/** Bundled marks need no network request and do not change package geometry. */
internal enum class GameSpineSystem(val logoResource: Int?) {
    GAMECUBE(R.drawable.spine_brand_gc),
    GAME_BOY(R.drawable.spine_brand_gb),
    GAME_BOY_COLOR(R.drawable.spine_brand_gbc),
    GAME_BOY_ADVANCE(R.drawable.spine_brand_gba),
    NINTENDO_DS(R.drawable.spine_brand_nds),
    PLAYSTATION(R.drawable.spine_brand_psx),
    PLAYSTATION_2(R.drawable.spine_brand_ps2),
    SUPER_NINTENDO(R.drawable.spine_brand_snes),
    SUPER_FAMICOM(null),
}

internal fun gameSpineSystem(platformId: String?): GameSpineSystem? = when (platformId?.lowercase()) {
    "gc", "gamecube" -> GameSpineSystem.GAMECUBE
    "gb" -> GameSpineSystem.GAME_BOY
    "gbc" -> GameSpineSystem.GAME_BOY_COLOR
    "gba" -> GameSpineSystem.GAME_BOY_ADVANCE
    "nds", "ds" -> GameSpineSystem.NINTENDO_DS
    "psx", "ps1" -> GameSpineSystem.PLAYSTATION
    "ps2" -> GameSpineSystem.PLAYSTATION_2
    "snes" -> GameSpineSystem.SUPER_NINTENDO
    "sfc" -> GameSpineSystem.SUPER_FAMICOM
    else -> null
}

internal data class GameSpineBrand(
    val system: GameSpineSystem,
    val logo: Bitmap?,
    val region: String? = null,
)

@Composable
internal fun rememberGameSpineBrand(item: MediaItem, spec: PhysicalPackageSpec): GameSpineBrand? {
    val resources = LocalContext.current.resources
    val system = gameSpineSystem((item.details as? MediaDetails.Game)?.platformId)
    return remember(resources, system, spec.record.region) {
        system?.let { GameSpineBrand(it, it.logoResource?.let { id -> BitmapFactory.decodeResource(resources, id) }, spec.record.region) }
    }
}
