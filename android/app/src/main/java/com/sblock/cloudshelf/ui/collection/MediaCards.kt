package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredHeight
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoStories
import androidx.compose.material.icons.outlined.SportsEsports
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import com.sblock.cloudshelf.core.model.DownloadState
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.detail.ProjectedPackageArtwork

private val CardShape = RoundedCornerShape(10.dp)

enum class ShelfCardDensity { COMPACT, REGULAR }

/** Dense object-led card used by home shelves and related-item rails. */
@Composable
fun MediaShelfCard(
    item: MediaItem,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    density: ShelfCardDensity = ShelfCardDensity.COMPACT,
    showTitle: Boolean = true,
    selected: Boolean? = null,
    onFocused: (() -> Unit)? = null,
) {
    FocusTarget(item, onClick, modifier, selected, onFocused) {
        val stageHeight = if (density == ShelfCardDensity.COMPACT) 104.dp else 144.dp
        val variation = 0f
        val rotation = 0f
        val selectionScale by animateFloatAsState(if (selected == true) 1.065f else 1f, tween(160), label = "shelf cover selection")
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.fillMaxWidth().height(stageHeight), contentAlignment = Alignment.BottomCenter) {
                val widthFraction = (.94f + variation).coerceIn(.88f, 1f)
                MediaPackageArtwork(
                    item,
                    Modifier.fillMaxWidth(widthFraction).aspectRatio(coverRatio(item)).graphicsLayer {
                        rotationZ = rotation
                        scaleX = selectionScale
                        scaleY = selectionScale
                        transformOrigin = TransformOrigin(.5f, 1f)
                    },
                )
            }
            if (showTitle) {
                Text(
                    shelfTitle(item),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    fontWeight = FontWeight.SemiBold,
                    style = if (density == ShelfCardDensity.COMPACT) MaterialTheme.typography.labelMedium else MaterialTheme.typography.bodyMedium,
                )
                if (item.kind == MediaKind.MUSIC) Text(
                    item.summary.orEmpty(),
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    style = MaterialTheme.typography.labelSmall,
                )
            }
        }
    }
}

/** Regular metadata card for cover grids. */
@Composable
fun MediaCard(
    item: MediaItem,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    showKind: Boolean = false,
    selected: Boolean? = null,
    onFocused: (() -> Unit)? = null,
) {
    FocusTarget(item, onClick, modifier, selected, onFocused, outlineSelected = true) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            MediaPackageArtwork(item, Modifier.fillMaxWidth().aspectRatio(coverRatio(item)), showKind)
            Text(shelfTitle(item), maxLines = 2, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium)
            subtitle(item)?.takeIf { it.isNotBlank() }?.let {
                Text(it, maxLines = 1, overflow = TextOverflow.Ellipsis, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelMedium)
            }
        }
    }
}

@Composable
private fun FocusTarget(
    item: MediaItem,
    onClick: () -> Unit,
    modifier: Modifier,
    shelfSelected: Boolean? = null,
    onFocused: (() -> Unit)? = null,
    outlineSelected: Boolean = false,
    content: @Composable () -> Unit,
) {
    var focused by remember { mutableStateOf(false) }
    // Gold marks the selected object; a selected cover in a grid wears the same edge as focus.
    val marked = focused || (shelfSelected == true && outlineSelected)
    val scale by animateFloatAsState(if (focused) 1.025f else 1f, tween(160), label = "archive object focus")
    val edge by animateColorAsState(if (marked) MaterialTheme.colorScheme.primary else Color.Transparent, tween(160), label = "archive object edge")
    val selectedAction = if (shelfSelected == true) shelfSelectedActionDescription(item) else null
    Box(
        modifier
            .zIndex(if (shelfSelected == true) 1f else 0f)
            .scale(scale)
            .shadow(if (focused) 12.dp else 3.dp, CardShape, ambientColor = Color.Black, spotColor = Color.Black)
            .border(if (marked) 2.dp else 0.dp, edge, CardShape)
            .padding(3.dp)
            .onFocusChanged {
                focused = it.isFocused
                if (it.isFocused) onFocused?.invoke()
            }
            .then(if (onFocused != null) Modifier.gamepadConfirm(onClick) else Modifier)
            .clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics {
                contentDescription = if (selectedAction != null) "${cardDescription(item)}, selected, $selectedAction" else cardDescription(item)
                role = Role.Button
                shelfSelected?.let { this.selected = it }
                onClick { onClick(); true }
            },
    ) { content() }
}

/** Shared uncropped case rendering with a restrained physical edge and page-block illusion. */
@Composable
fun CaseArtwork(item: MediaItem, modifier: Modifier = Modifier, showKind: Boolean = false) =
    MediaPackageArtwork(item, modifier, showKind)

@Composable
fun MediaPackageArtwork(item: MediaItem, modifier: Modifier = Modifier, showKind: Boolean = false, showStatus: Boolean = true) {
    Box(modifier) {
        ProjectedPackageArtwork(
            item = item,
            rotationX = 0f,
            rotationY = 0f,
            textureMaxDimension = 768,
            modifier = Modifier.fillMaxSize(),
            flatFace = com.sblock.cloudshelf.ui.detail.PackageFaceRole.FRONT,
        )
        if (showKind) CollectionBadge(kindLabel(item), Modifier.align(Alignment.BottomStart), MaterialTheme.colorScheme.surface.copy(alpha = .92f), MaterialTheme.colorScheme.onSurface)
        if (showStatus && (item.downloadState == DownloadState.DOWNLOADING || item.downloadState == DownloadState.VERIFYING)) {
            Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(4.dp).background(Color.Black.copy(.55f))
                .semantics { progressBarRangeInfo = ProgressBarRangeInfo(item.downloadProgress.coerceIn(0f, 1f), 0f..1f) }) {
                Box(Modifier.fillMaxWidth(item.downloadProgress.coerceIn(0f, 1f)).height(4.dp).background(MaterialTheme.colorScheme.secondary))
            }
        }
    }
}

@Composable
fun ShelfPlank(modifier: Modifier = Modifier) {
    val topColor = MaterialTheme.colorScheme.surfaceContainerHighest
    val faceColor = MaterialTheme.colorScheme.surfaceVariant
    val lowerColor = MaterialTheme.colorScheme.surfaceContainerHigh
    val outlineColor = MaterialTheme.colorScheme.outline
    val brandReflection = MaterialTheme.colorScheme.primary
    Canvas(
        modifier
            .height(14.dp)
            .shadow(12.dp, RoundedCornerShape(bottomStart = 3.dp, bottomEnd = 3.dp), ambientColor = Color.Black, spotColor = Color.Black),
    ) {
        val top = 5.dp.toPx()
        val lowerEdge = 1.5.dp.toPx()
        val inset = 3.dp.toPx()
        val topPlane = Path().apply {
            moveTo(0f, top)
            lineTo(size.width, top)
            lineTo(size.width - inset, 0f)
            lineTo(inset, 0f)
            close()
        }
        drawPath(
            topPlane,
            Brush.verticalGradient(listOf(Color.White.copy(.64f), topColor, faceColor), 0f, top),
        )
        drawRect(
            Brush.verticalGradient(listOf(faceColor, lowerColor, lowerColor.copy(.86f)), top, size.height),
            Offset(0f, top),
            Size(size.width, size.height - top),
        )
        drawLine(outlineColor.copy(.52f), Offset(inset, .3.dp.toPx()), Offset(size.width - inset, .3.dp.toPx()), .8.dp.toPx())
        drawLine(Color.White.copy(.55f), Offset(inset, 1.1.dp.toPx()), Offset(size.width - inset, 1.1.dp.toPx()), .5.dp.toPx())
        drawLine(brandReflection.copy(.22f), Offset(0f, top), Offset(size.width, top), .6.dp.toPx())
        drawRect(outlineColor.copy(.42f), Offset(0f, size.height - lowerEdge), Size(size.width, lowerEdge))
        listOf(.16f, .50f, .84f).forEach { position ->
            val center = Offset(size.width * position, top + (size.height - top - lowerEdge) * .55f)
            drawCircle(outlineColor.copy(.42f), .8.dp.toPx(), center)
            drawCircle(Color.White.copy(.36f), .28.dp.toPx(), center - Offset(.18.dp.toPx(), .18.dp.toPx()))
        }
        drawLine(outlineColor.copy(.38f), Offset(.5.dp.toPx(), top), Offset(.5.dp.toPx(), size.height), .6.dp.toPx())
        drawLine(outlineColor.copy(.38f), Offset(size.width - .5.dp.toPx(), top), Offset(size.width - .5.dp.toPx(), size.height), .6.dp.toPx())
    }
}

/** Dense vertical spine used in shelf rows without pretending that cover art is supplied spine art. */
@Composable
fun MediaSpineCard(item: MediaItem, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Box(
        modifier.clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = cardDescription(item); role = Role.Button; onClick { onClick(); true } },
    ) { SpineFace(item, Modifier.fillMaxSize()) }
}

/** A spine that springs open into the real cover, then exposes its selected action. */
@Composable
fun InteractiveSpineCard(
    item: MediaItem,
    revealed: Boolean,
    collapsedWidth: Dp,
    height: Dp,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    revealedActionDescription: String = shelfSelectedActionDescription(item),
    revealedScale: Float = 1f,
) {
    val expandedWidth = height * coverRatio(item)
    // The layout width must match the visible spine. A 48 dp layout minimum made
    // narrow cases look as if they were standing several centimeters apart.
    val objectWidth by animateDpAsState(
        targetValue = if (revealed) expandedWidth else collapsedWidth,
        animationSpec = spring(dampingRatio = SpineMotion.widthDamping, stiffness = SpineMotion.widthStiffness),
        label = "spine width",
    )
    val reveal by animateFloatAsState(
        targetValue = if (revealed) 1f else 0f,
        animationSpec = spring(dampingRatio = SpineMotion.revealDamping, stiffness = SpineMotion.revealStiffness),
        label = "spine reveal",
    )
    val lift by animateDpAsState(
        targetValue = if (revealed) ShelfLayout.lift else 0.dp,
        animationSpec = spring(dampingRatio = SpineMotion.liftDamping, stiffness = SpineMotion.liftStiffness),
        label = "spine lift",
    )
    val emphasis by animateFloatAsState(
        targetValue = if (revealed) revealedScale else 1f,
        animationSpec = spring(dampingRatio = SpineMotion.revealDamping, stiffness = SpineMotion.revealStiffness),
        label = "spine selected scale",
    )
    // Reserve the exact visual width of the emphasized object so its growth
    // moves neighboring spines aside instead of drawing over them.
    val layoutWidth = objectWidth * emphasis
    val description = cardDescription(item) + if (revealed) ", cover revealed, $revealedActionDescription" else ", activate to reveal cover"
    // A plain click, never a double-click detector: a double tap is two taps, so it selects and then
    // starts the item, and a single tap is not held back waiting for a second one.
    Box(
        modifier.width(layoutWidth).height(height + ShelfLayout.foot).zIndex(if (revealed) 2f else 0f)
            .clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics {
                contentDescription = description
                role = Role.Button
                selected = revealed
                onClick { onClick(); true }
            },
    ) {
        Box(
            Modifier.align(Alignment.TopCenter).width(objectWidth).height(height).offset(y = -lift).graphicsLayer {
                scaleX = emphasis
                scaleY = emphasis
                transformOrigin = TransformOrigin(.5f, 1f)
            },
            contentAlignment = Alignment.BottomCenter,
        ) {
            Box(
                Modifier.align(Alignment.BottomCenter).offset(y = 1.dp).fillMaxWidth(.88f).height(2.dp)
                    .shadow(6.dp, RoundedCornerShape(50), ambientColor = Color.Black, spotColor = Color.Black)
                    .background(Color.Black.copy(.78f), RoundedCornerShape(50)),
            )
            SpineFace(
                item,
                Modifier.width(collapsedWidth).fillMaxHeight().graphicsLayer {
                    rotationY = -180f * reveal
                    cameraDistance = 18f * density
                    transformOrigin = TransformOrigin(0f, .5f)
                    shadowElevation = 7.dp.toPx()
                    alpha = if (reveal <= .5f) 1f else 0f
                },
            )
            val coverHeight = expandedWidth / coverRatio(item)
            MediaPackageArtwork(
                item,
                // Cancel requiredWidth's centered overflow while the slot expands. The
                // visible front stays inside the leading edge, including the first shelf item.
                Modifier.offset(x = (expandedWidth - objectWidth) / 2).requiredWidth(expandedWidth).requiredHeight(coverHeight).graphicsLayer {
                    rotationY = 180f * (1f - reveal)
                    cameraDistance = 18f * density
                    transformOrigin = TransformOrigin(0f, .5f)
                    shadowElevation = 15.dp.toPx()
                    alpha = if (reveal >= .5f) 1f else 0f
                },
                showStatus = false,
            )
        }
        val statusColor = when {
            item.downloadState == DownloadState.ERROR -> MaterialTheme.colorScheme.error
            item.downloadState in setOf(DownloadState.QUEUED, DownloadState.DOWNLOADING, DownloadState.VERIFYING) -> MaterialTheme.colorScheme.secondary
            else -> null
        }
        if (statusColor != null) {
            Box(
                Modifier.align(Alignment.BottomCenter).padding(bottom = 2.dp).size(5.dp)
                    .background(statusColor, RoundedCornerShape(50))
                    .border(1.dp, MaterialTheme.colorScheme.background, RoundedCornerShape(50)),
            )
        }
    }
}

@Composable
private fun SpineFace(item: MediaItem, modifier: Modifier = Modifier) {
    ProjectedPackageArtwork(item, 0f, 0f, modifier, textureMaxDimension = 768,
        flatFace = com.sblock.cloudshelf.ui.detail.PackageFaceRole.SPINE)
}

internal fun fallbackSpineMaterialArtworkUrl(spineUrl: String?, spineFailed: Boolean, coverUrl: String?): String? =
    coverUrl.takeIf { spineUrl == null || spineFailed }

internal fun representativeArtworkColor(bitmap: Bitmap): Color? {
    val width = bitmap.width
    val height = bitmap.height
    if (width <= 0 || height <= 0) return null
    val scale = minOf(1f, 64f / maxOf(width, height))
    val sampledWidth = (width * scale).toInt().coerceAtLeast(1)
    val sampledHeight = (height * scale).toInt().coerceAtLeast(1)
    val sampled = if (sampledWidth == width && sampledHeight == height) bitmap else {
        Bitmap.createScaledBitmap(bitmap, sampledWidth, sampledHeight, true)
    }
    return try {
        val pixels = IntArray(sampledWidth * sampledHeight)
        sampled.getPixels(pixels, 0, sampledWidth, 0, 0, sampledWidth, sampledHeight)
        representativeArtworkColor(pixels)
    } finally {
        if (sampled !== bitmap) sampled.recycle()
    }
}

internal fun representativeArtworkColor(pixels: IntArray): Color? {
    if (pixels.isEmpty()) return null
    val buckets = mutableMapOf<Int, Float>()
    val stride = (pixels.size / 4_096).coerceAtLeast(1)
    for (index in pixels.indices step stride) {
        val pixel = pixels[index]
        val alpha = pixel ushr 24 and 0xff
        val red = pixel ushr 16 and 0xff
        val green = pixel ushr 8 and 0xff
        val blue = pixel and 0xff
        if (alpha < 160) continue
        val max = maxOf(red, green, blue)
        val min = minOf(red, green, blue)
        val light = (max + min) / 2f
        val saturation = if (max == 0) 0f else (max - min) / max.toFloat()
        if (light < 18f || light > 238f) continue
        val key = ((red shr 4) shl 8) or ((green shr 4) shl 4) or (blue shr 4)
        val midtoneWeight = 1f - kotlin.math.abs(light - 128f) / 180f
        buckets[key] = (buckets[key] ?: 0f) + .35f + saturation * 1.9f + midtoneWeight.coerceAtLeast(0f)
    }
    val key = buckets.maxByOrNull { it.value }?.key ?: return null
    val red = (((key shr 8) and 0xf) * 17) / 255f
    val green = (((key shr 4) and 0xf) * 17) / 255f
    val blue = ((key and 0xf) * 17) / 255f
    val strongest = maxOf(red, green, blue)
    val scale = if (strongest < .32f && strongest > 0f) .32f / strongest else if (strongest > .78f) .78f / strongest else 1f
    return Color((red * scale).coerceIn(0f, 1f), (green * scale).coerceIn(0f, 1f), (blue * scale).coerceIn(0f, 1f))
}

/** A readable, full-width spine-inspired row; no cover is cropped or presented as supplied spine art. */
@Composable
fun MediaSpineRow(item: MediaItem, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val color = Color(generatedSpineMaterialColor(physicalPackageSpec(item).kind, null))
    val rowHeight = 74.dp
    FocusTarget(item, onClick, modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().height(rowHeight).background(Brush.horizontalGradient(listOf(color, color.copy(alpha = .55f), MaterialTheme.colorScheme.surface)), RoundedCornerShape(5.dp))
                .border(1.dp, color.copy(alpha = .8f), RoundedCornerShape(5.dp)),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.fillMaxHeight().width(6.dp).background(MaterialTheme.colorScheme.primary.copy(alpha = .72f)))
            Column(Modifier.weight(1f).padding(horizontal = 14.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(shelfTitle(item), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium)
                Text(subtitle(item)?.takeIf { it.isNotBlank() } ?: kindLabel(item), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text(kindLabel(item), Modifier.padding(end = 12.dp), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
        }
    }
}

@Composable
fun MediaDetailRow(item: MediaItem, onClick: () -> Unit, modifier: Modifier = Modifier) {
    FocusTarget(item, onClick, modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 76.dp).background(MaterialTheme.colorScheme.surface, RoundedCornerShape(8.dp))
                .border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(8.dp)).padding(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            val thumbnail = detailThumbnailSize(item)
            Box(Modifier.width(64.dp).height(58.dp), contentAlignment = Alignment.Center) {
                MediaPackageArtwork(item, Modifier.width(thumbnail.width).height(thumbnail.height))
            }
            Column(Modifier.weight(1f).padding(horizontal = 12.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(shelfTitle(item), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium)
                Text(subtitle(item)?.takeIf { it.isNotBlank() } ?: kindLabel(item), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text(kindLabel(item).uppercase(), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
        }
    }
}

@Composable
fun LibraryIndexCard(entry: LibraryIndexEntry, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val accent = when (entry.library.kind) {
        MediaKind.GAME -> MaterialTheme.colorScheme.secondary
        MediaKind.MOVIE, MediaKind.ANIME -> MaterialTheme.colorScheme.primary
        MediaKind.COMIC, MediaKind.BOOK -> MaterialTheme.colorScheme.secondary
        else -> MaterialTheme.colorScheme.primary
    }
    Surface(
        onClick = onClick,
        modifier = modifier.height(156.dp),
        shape = RoundedCornerShape(11.dp),
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = androidx.compose.foundation.BorderStroke(1.dp, accent.copy(.34f)),
    ) {
        Box(Modifier.fillMaxSize().background(Brush.horizontalGradient(listOf(accent.copy(.075f), Color.Transparent, MaterialTheme.colorScheme.onSurface.copy(.04f))))) {
            Column(Modifier.width(136.dp).padding(start = 14.dp, top = 14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(if (entry.library.kind == MediaKind.GAME) Icons.Outlined.SportsEsports else Icons.Outlined.AutoStories, null, Modifier.size(20.dp), tint = accent)
                Text(entry.library.name, style = MaterialTheme.typography.headlineSmall, maxLines = 2, overflow = TextOverflow.Ellipsis, color = MaterialTheme.colorScheme.onSurface)
                Text("${entry.itemCount} ${if (entry.itemCount == 1) "piece" else "pieces"}", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelMedium)
            }
            Box(Modifier.align(Alignment.BottomEnd).width(154.dp).height(140.dp)) {
                if (entry.sampleItems.isEmpty()) {
                    Box(Modifier.align(Alignment.Center).size(54.dp).background(MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(6.dp)), contentAlignment = Alignment.Center) { Icon(Icons.Outlined.AutoStories, null, tint = accent) }
                } else entry.sampleItems.forEachIndexed { index, item ->
                    val objectWidth = shelfObjectWidth(item, 62.dp)
                    MediaPackageArtwork(
                        item,
                        Modifier.align(Alignment.BottomStart).offset(x = (index * 38).dp).padding(bottom = 9.dp)
                            .width(objectWidth).height(objectWidth / coverRatio(item)).rotate((index - 1) * 1.3f),
                    )
                }
                ShelfPlank(Modifier.align(Alignment.BottomCenter).fillMaxWidth())
            }
        }
    }
}

@Composable
private fun CollectionBadge(text: String, modifier: Modifier, color: Color, contentColor: Color) {
    Text(text, style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold, color = contentColor, modifier = modifier.background(color, RoundedCornerShape(topEnd = 7.dp)).padding(horizontal = 6.dp, vertical = 3.dp))
}

fun coverRatio(item: MediaItem): Float = physicalPackageSpec(item).faceRatio

internal data class DetailThumbnailSize(val width: Dp, val height: Dp)

/** Fits every package ratio inside the same details-row stage without distorting artwork. */
internal fun detailThumbnailSize(item: MediaItem, maxSize: Dp = 58.dp): DetailThumbnailSize {
    val ratio = coverRatio(item)
    return if (ratio >= 1f) DetailThumbnailSize(maxSize, maxSize / ratio)
    else DetailThumbnailSize(maxSize * ratio, maxSize)
}

// baseWidth is the width of a reference 140 mm book, not a ratio-band multiplier.
fun shelfObjectWidth(item: MediaItem, baseWidth: Dp): Dp = baseWidth * (physicalPackageSpec(item).record.widthMm / 140f)

/**
 * Cover shelves size objects by physical width, so a row of wide packages (CD cases, cartons) stands far
 * below the stage inside tall, empty cards. Such a row grows until its tallest object fills the stage;
 * a row whose tallest object already reaches three quarters of it keeps its physical scale.
 * [objects] are each card's (width in dp, face width / height); the card pads its artwork by [inset] dp
 * and draws it [widthFraction] of the rest wide, as MediaShelfCard does.
 */
internal fun coverShelfScale(objects: List<Pair<Float, Float>>, stageHeight: Float, inset: Float = 6f, widthFraction: Float = .94f): Float {
    val heights = objects.map { (width, ratio) -> Triple(width, ratio, (width - inset) * widthFraction / ratio) }
    val (width, ratio, tallest) = heights.maxByOrNull { it.third } ?: return 1f
    if (tallest <= 0f || tallest >= stageHeight * .75f) return 1f
    return (stageHeight * ratio / widthFraction + inset) / width
}

@Suppress("UNUSED_PARAMETER") // Retained for source compatibility; target size must not change the solid.
fun spineObjectWidth(item: MediaItem, fallbackWidth: Dp, spineHeight: Dp): Dp =
    spineHeight * physicalPackageSpec(item).depthRatio

fun spineObjectHeight(item: MediaItem, baseHeight: Dp): Dp =
    baseHeight * (physicalPackageSpec(item).record.heightMm / 210f)
