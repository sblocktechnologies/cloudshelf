package com.sblock.cloudshelf.ui.detail

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import com.sblock.cloudshelf.ui.artwork.rememberArtworkBitmap
import com.sblock.cloudshelf.core.model.MediaItem
import com.sblock.cloudshelf.core.model.MediaDetails
import com.sblock.cloudshelf.ui.collection.GeneratedLabelBackground
import com.sblock.cloudshelf.ui.collection.GeneratedLabelForeground
import com.sblock.cloudshelf.ui.collection.croppedArtworkSource
import com.sblock.cloudshelf.ui.collection.fittedArtworkPanel
import com.sblock.cloudshelf.ui.collection.GeneratedSpineArtwork
import com.sblock.cloudshelf.ui.collection.GameSpineBrand
import com.sblock.cloudshelf.ui.collection.rememberGameSpineBrand
import com.sblock.cloudshelf.ui.collection.PhysicalPackageKind
import com.sblock.cloudshelf.ui.collection.PhysicalPackageSpec
import com.sblock.cloudshelf.ui.collection.drawGeneratedSpineArtwork
import com.sblock.cloudshelf.ui.collection.generatedSpineMaterialColor
import com.sblock.cloudshelf.ui.collection.isCarton
import com.sblock.cloudshelf.ui.collection.isJewelCase
import com.sblock.cloudshelf.ui.collection.isKeepCase
import com.sblock.cloudshelf.ui.collection.isPrint
import com.sblock.cloudshelf.ui.collection.physicalPackageSpec
import com.sblock.cloudshelf.ui.collection.representativeArtworkColor
import kotlin.math.min
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal data class ProjectedPoint(val x: Float, val y: Float, val z: Float)
internal enum class PackageFaceRole { FRONT, BACK, SPINE, FORE_EDGE, TOP, BOTTOM }

/** One face and its four corners, clockwise from the top left. */
internal data class PackageFace(val role: PackageFaceRole, val points: List<ProjectedPoint>)

/** A face seen straight on, as an upright rectangle. */
internal fun flatPackageFace(role: PackageFaceRole, left: Float, top: Float, width: Float, height: Float) = PackageFace(
    role,
    listOf(
        ProjectedPoint(left, top, 0f), ProjectedPoint(left + width, top, 0f),
        ProjectedPoint(left + width, top + height, 0f), ProjectedPoint(left, top + height, 0f),
    ),
)

internal data class PackageArtworkUrls(val front: String?, val spine: String?, val back: String?)

internal fun packageArtworkUrls(item: MediaItem) = PackageArtworkUrls(
    front = item.coverUrl,
    spine = item.spineUrl,
    back = item.artwork["back"]?.firstOrNull()
        ?: item.artwork["boxBack"]?.firstOrNull()
        ?: item.artwork["backCover"]?.firstOrNull(),
)

internal fun generatedSpineSecondaryText(item: MediaItem): String? = when (val details = item.details) {
    is MediaDetails.Music -> details.albumArtist?.takeIf { it.isNotBlank() } ?: details.artist.takeIf { it.isNotBlank() }
    is MediaDetails.Book -> details.author?.takeIf { it.isNotBlank() }
    is MediaDetails.Comic -> listOfNotNull(
        details.publisher?.takeIf { it.isNotBlank() },
        details.volume?.let { "Vol. $it" } ?: details.number?.let { "No. ${it.toInt()}" },
    ).joinToString(" · ").ifBlank { null }
    is MediaDetails.Anime -> listOfNotNull(details.year?.toString(), "Season ${details.season}").joinToString(" · ")
    is MediaDetails.Movie -> details.year?.toString()
    is MediaDetails.Game -> null
    is MediaDetails.Notebook, MediaDetails.Unknown -> null
}

internal fun normalizedPackageRotation(degrees: Float): Float {
    val normalized = (degrees + 180f) % 360f
    return (if (normalized < 0f) normalized + 360f else normalized) - 180f
}

/**
 * The package renderer shared by the shelf and the details screen.
 *
 * With [flatFace] it draws one face straight on: the shelf's spines and revealed covers.
 * Without it, it draws the whole object as a lit solid, turned by [rotationY] and tilted by
 * [rotationX] (see [PackageSolidRenderer]). The solid's covers and spine are the same face
 * drawings the shelf shows, so an item looks like the same object in both places.
 */
@Composable
internal fun ProjectedPackageArtwork(
    item: MediaItem,
    rotationX: Float,
    rotationY: Float,
    modifier: Modifier = Modifier,
    textureMaxDimension: Int = 1024,
    flatFace: PackageFaceRole? = null,
) = ProjectedPackageArtwork(item, { rotationX }, { rotationY }, modifier, textureMaxDimension, flatFace)

/**
 * Takes the angles as functions, read while drawing. A turning object then redraws
 * without recomposing anything.
 */
@Composable
internal fun ProjectedPackageArtwork(
    item: MediaItem,
    rotationX: () -> Float,
    rotationY: () -> Float,
    modifier: Modifier = Modifier,
    textureMaxDimension: Int = 1024,
    flatFace: PackageFaceRole? = null,
    floorColor: Color = Color.Transparent,
) {
    val artworkUrls = remember(item.artwork) { packageArtworkUrls(item) }
    val packageSpec = physicalPackageSpec(item)
    val spineBrand = rememberGameSpineBrand(item, packageSpec)
    val spineSecondaryText = generatedSpineSecondaryText(item)
    val coverBitmap = rememberArtworkBitmap(artworkUrls.front, textureMaxDimension)
    val spineBitmap = rememberArtworkBitmap(artworkUrls.spine, textureMaxDimension)
    val backBitmap = rememberArtworkBitmap(artworkUrls.back, textureMaxDimension)
    var coverMaterial by remember(coverBitmap) { mutableStateOf<Int?>(null) }
    LaunchedEffect(coverBitmap) {
        coverMaterial = coverBitmap?.let { bitmap ->
            withContext(Dispatchers.Default) { representativeArtworkColor(bitmap)?.toArgb() }
        }
    }
    val content = PackageFaceContent(
        packageSpec, coverBitmap, spineBitmap, backBitmap, coverMaterial, item.title, spineBrand, spineSecondaryText, item.kind,
    )
    val solid = remember { PackageSolidRenderer() }
    if (flatFace == null) {
        // A turned face is drawn smaller than its artwork. Mipmaps keep it from shimmering.
        SideEffect {
            coverBitmap?.setHasMipMap(true)
            spineBitmap?.setHasMipMap(true)
            backBitmap?.setHasMipMap(true)
        }
    }

    Box(modifier, contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxSize()) {
            val native = drawContext.canvas.nativeCanvas
            if (flatFace != null) {
                val ratio = if (flatFace == PackageFaceRole.SPINE) packageSpec.depthRatio else packageSpec.faceRatio
                val h = min(size.height, size.width / ratio)
                val w = h * ratio
                drawFace(native, flatPackageFace(flatFace, (size.width - w) / 2f, size.height - h, w, h), content)
            } else {
                solid.draw(native, size.width, size.height, content, rotationX(), rotationY(), floorColor.toArgb())
            }
        }
    }
}

internal fun drawFace(canvas: android.graphics.Canvas, face: PackageFace, content: PackageFaceContent) = drawFace(
    canvas, face, content.spec, content.cover, content.spine, content.back, content.materialColor,
    content.title, content.spineBrand, content.spineSecondaryText, content.mediaKind,
)

private fun drawFace(
    canvas: android.graphics.Canvas,
    face: PackageFace,
    spec: PhysicalPackageSpec,
    cover: Bitmap?,
    spine: Bitmap?,
    back: Bitmap?,
    materialColor: Int?,
    title: String,
    spineBrand: GameSpineBrand?,
    spineSecondaryText: String?,
    mediaKind: com.sblock.cloudshelf.core.model.MediaKind,
) {
    val points = face.points
    if (spec.kind == PhysicalPackageKind.NOTEBOOK_SPIRAL) {
        val width = when (face.role) {
            PackageFaceRole.SPINE, PackageFaceRole.FORE_EDGE -> spec.record.depthMm
            else -> spec.record.widthMm
        }
        val height = when (face.role) {
            PackageFaceRole.TOP, PackageFaceRole.BOTTOM -> spec.record.depthMm
            else -> spec.record.heightMm
        }
        val source = floatArrayOf(0f, 0f, width, 0f, width, height, 0f, height)
        val matrix = Matrix().apply { setPolyToPoly(source, 0, points.flatMap { listOf(it.x, it.y) }.toFloatArray(), 0, 4) }
        canvas.save()
        canvas.clipPath(packagePath(points))
        canvas.concat(matrix)
        drawSpiralNotebookPanel(canvas, spec, face.role,
            if (face.role == PackageFaceRole.BACK) back else cover, title)
        canvas.restore()
        return
    }
    when (face.role) {
        PackageFaceRole.FRONT -> drawFrontFace(canvas, points, spec, cover, title)
        PackageFaceRole.BACK -> drawBackFace(canvas, points, spec, back, materialColor)
        PackageFaceRole.SPINE -> {
            drawMaterialPlane(canvas, points, spec, face.role)
            val panel = spec.record.spine
            val inset = insetQuad(points, panel.left, 1f - panel.right, panel.top, 1f - panel.bottom)
            // The whole spine always shows: a spine whose shape does not match the book is fitted, and its
            // outermost row or column repeats into the space left, instead of its ends being cut off.
            // Repeating only the edge never copies a title near the end. tools/spine-art.py fixes the file.
            if (spine != null) drawPackageTexture(canvas, spine, inset, spec.depthRatio * panel.width / panel.height, fit = true, extendEdges = true)
            else drawGeneratedSpineFace(
                canvas = canvas,
                points = inset,
                artwork = GeneratedSpineArtwork(
                    kind = spec.kind,
                    materialColor = configuredPackageColor(spec, materialColor),
                    title = title,
                    brand = spineBrand,
                    cover = cover,
                    secondaryText = spineSecondaryText,
                    mediaKind = mediaKind,
                ),
                spec = spec,
            )
        }
        else -> {
            drawMaterialPlane(canvas, points, spec, face.role)
            drawSideDetails(canvas, points, spec, face.role)
        }
    }
    val hasSuppliedArtwork = when (face.role) {
        PackageFaceRole.FRONT -> cover != null
        PackageFaceRole.SPINE -> spine != null
        PackageFaceRole.BACK -> back != null
        else -> false
    }
    if (!hasSuppliedArtwork) drawSurfaceFinish(canvas, points, spec, face.role)
}

private fun drawFrontFace(
    canvas: android.graphics.Canvas,
    points: List<ProjectedPoint>,
    spec: PhysicalPackageSpec,
    cover: Bitmap?,
    title: String,
) {
    drawMaterialPlane(canvas, points, spec, PackageFaceRole.FRONT)
    val panel = spec.record.front
    val artwork = insetQuad(points, panel.left, 1f - panel.right, panel.top, 1f - panel.bottom)
    val artworkRatio = spec.faceRatio * panel.width / panel.height
    if (cover != null) drawPackageTexture(canvas, cover, artwork, artworkRatio, fit = false)
    else {
        drawGeneratedFrontLabel(canvas, artwork, spec, title)
        drawFrontDetails(canvas, points, spec)
    }
}

private fun drawBackFace(
    canvas: android.graphics.Canvas,
    points: List<ProjectedPoint>,
    spec: PhysicalPackageSpec,
    back: Bitmap?,
    materialColor: Int?,
) {
    drawMaterialPlane(canvas, points, spec, PackageFaceRole.BACK)
    if (back != null) {
        val panel = spec.record.back
        drawPackageTexture(canvas, back, insetQuad(points, panel.left, 1f - panel.right, panel.top, 1f - panel.bottom), spec.faceRatio * panel.width / panel.height, fit = false)
    } else if (bookShape(spec) != null) {
        // A printed cover wraps the whole board, so a book's back is the cover's colour edge to edge.
        drawFallbackSpinePanel(canvas, points, configuredPackageColor(spec, materialColor))
    } else {
        val panel = insetQuad(points, .07f, .07f, .06f, .06f)
        drawFallbackSpinePanel(canvas, panel, configuredPackageColor(spec, materialColor))
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 1.2f
            color = AndroidColor.argb(58, 255, 255, 255)
        }
        canvas.drawPath(packagePath(panel), paint)
        listOf(.18f, .24f, .30f).forEach { amount ->
            val left = interpolate(points[0], points[3], amount)
            val right = interpolate(points[1], points[2], amount)
            canvas.drawLine(left.x, left.y, right.x, right.y, paint)
        }
    }
    if (back == null) drawFrontDetails(canvas, points, spec, backFace = true)
}

private fun drawMaterialPlane(
    canvas: android.graphics.Canvas,
    points: List<ProjectedPoint>,
    spec: PhysicalPackageSpec,
    role: PackageFaceRole,
) {
    val bounds = packageBounds(points)
    val base = configuredPackageColor(spec, null)
    val colors = when {
        spec.kind.isJewelCase() -> intArrayOf(shade(base, .55f), shade(base, 1.04f), shade(base, .62f))
        spec.kind.isCarton() -> intArrayOf(shade(base, .48f), shade(base, .92f), shade(base, .55f))
        spec.kind.isPrint() -> intArrayOf(shade(base, .42f), shade(base, .82f), shade(base, .38f))
        else -> intArrayOf(shade(base, .35f), shade(base, .82f), shade(base, .30f))
    }
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(bounds.left, bounds.top, bounds.right, bounds.bottom, colors, null, Shader.TileMode.CLAMP)
    }
    canvas.drawPath(packagePath(points), paint)
    paint.shader = null
    paint.style = Paint.Style.STROKE
    paint.strokeWidth = if (spec.kind.isCarton()) 1.5f else 1.2f
    paint.color = AndroidColor.argb(105, 225, 235, 235)
    canvas.drawPath(packagePath(points), paint)
}

private fun drawFallbackSpinePanel(canvas: android.graphics.Canvas, points: List<ProjectedPoint>, color: Int) {
    val bounds = packageBounds(points)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(
            bounds.left,
            bounds.top,
            bounds.right,
            bounds.bottom,
            intArrayOf(shade(color, .48f), shade(color, .92f), shade(color, .56f)),
            null,
            Shader.TileMode.CLAMP,
        )
    }
    canvas.drawPath(packagePath(points), paint)
    paint.shader = null
    paint.style = Paint.Style.STROKE
    paint.strokeWidth = 1f
    paint.color = AndroidColor.argb(75, 255, 255, 255)
    canvas.drawPath(packagePath(points), paint)
}

private fun drawGeneratedSpineFace(
    canvas: android.graphics.Canvas,
    points: List<ProjectedPoint>,
    artwork: GeneratedSpineArtwork,
    spec: PhysicalPackageSpec,
) {
    val sourceBounds = RectF(0f, 0f, spec.record.depthMm * 8f, spec.record.heightMm * 8f)
    val source = floatArrayOf(
        sourceBounds.left, sourceBounds.top,
        sourceBounds.right, sourceBounds.top,
        sourceBounds.right, sourceBounds.bottom,
        sourceBounds.left, sourceBounds.bottom,
    )
    val destination = points.flatMap { listOf(it.x, it.y) }.toFloatArray()
    val matrix = Matrix().apply { setPolyToPoly(source, 0, destination, 0, 4) }
    canvas.save()
    canvas.clipPath(packagePath(points))
    canvas.concat(matrix)
    drawGeneratedSpineArtwork(canvas, sourceBounds, artwork)
    canvas.restore()
}

private fun drawSurfaceFinish(
    canvas: android.graphics.Canvas,
    points: List<ProjectedPoint>,
    spec: PhysicalPackageSpec,
    role: PackageFaceRole,
) {
    val path = packagePath(points)
    val bounds = packageBounds(points)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    canvas.save()
    canvas.clipPath(path)
    when {
        (spec.kind == PhysicalPackageKind.NOTEBOOK_BOUND || spec.kind == PhysicalPackageKind.NOTEBOOK_SPIRAL) &&
            (role == PackageFaceRole.FRONT || role == PackageFaceRole.BACK) -> {
            val textureAlpha = when (spec.coverStyle) {
                "linen" -> 34
                "leather" -> 24
                "marbled" -> 42
                else -> 12
            }
            paint.shader = LinearGradient(
                bounds.left,
                bounds.top,
                bounds.right,
                bounds.bottom,
                intArrayOf(AndroidColor.argb(textureAlpha, 255, 255, 255), AndroidColor.TRANSPARENT, AndroidColor.argb(textureAlpha, 0, 0, 0)),
                null,
                Shader.TileMode.MIRROR,
            )
            canvas.drawRect(bounds, paint)
            paint.shader = null
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = if (spec.coverStyle == "leather") 1.4f else .65f
            paint.color = AndroidColor.argb(textureAlpha, 255, 255, 255)
            val bands = if (spec.coverStyle == "plain") 2 else 9
            repeat(bands) { index ->
                val y = bounds.top + bounds.height() * (index + 1) / (bands + 1)
                canvas.drawLine(bounds.left, y, bounds.right, y + if (spec.coverStyle == "marbled" && index % 2 == 0) bounds.height() * .035f else 0f, paint)
            }
        }
        (spec.kind.isKeepCase() || spec.kind.isJewelCase()) &&
            (role == PackageFaceRole.FRONT || role == PackageFaceRole.BACK) -> {
            // A clear sleeve catches a broad light source instead of looking like a flat JPEG.
            paint.shader = LinearGradient(
                bounds.left,
                bounds.bottom,
                bounds.right,
                bounds.top,
                intArrayOf(
                    AndroidColor.TRANSPARENT,
                    AndroidColor.argb(12, 255, 255, 255),
                    AndroidColor.argb(43, 255, 255, 255),
                    AndroidColor.argb(8, 255, 255, 255),
                    AndroidColor.TRANSPARENT,
                ),
                floatArrayOf(0f, .28f, .42f, .54f, 1f),
                Shader.TileMode.CLAMP,
            )
            canvas.drawRect(bounds, paint)
        }
        spec.kind.isCarton() && (role == PackageFaceRole.FRONT || role == PackageFaceRole.BACK) -> {
            paint.shader = LinearGradient(
                bounds.left,
                bounds.top,
                bounds.right,
                bounds.bottom,
                intArrayOf(AndroidColor.argb(20, 255, 248, 226), AndroidColor.TRANSPARENT, AndroidColor.argb(24, 20, 12, 7)),
                null,
                Shader.TileMode.CLAMP,
            )
            canvas.drawRect(bounds, paint)
        }
        spec.kind.isPrint() && (role == PackageFaceRole.FRONT || role == PackageFaceRole.BACK) -> {
            paint.shader = LinearGradient(
                bounds.left,
                bounds.top,
                bounds.right,
                bounds.top,
                intArrayOf(AndroidColor.argb(35, 0, 0, 0), AndroidColor.TRANSPARENT, AndroidColor.argb(14, 255, 248, 230), AndroidColor.argb(22, 0, 0, 0)),
                floatArrayOf(0f, .07f, .72f, 1f),
                Shader.TileMode.CLAMP,
            )
            canvas.drawRect(bounds, paint)
        }
        role != PackageFaceRole.FRONT && role != PackageFaceRole.BACK -> {
            paint.shader = LinearGradient(
                bounds.left,
                bounds.top,
                bounds.right,
                bounds.bottom,
                intArrayOf(AndroidColor.argb(46, 0, 0, 0), AndroidColor.TRANSPARENT, AndroidColor.argb(28, 255, 255, 255), AndroidColor.argb(64, 0, 0, 0)),
                null,
                Shader.TileMode.CLAMP,
            )
            canvas.drawRect(bounds, paint)
        }
    }
    canvas.restore()

    paint.shader = null
    paint.style = Paint.Style.STROKE
    paint.strokeWidth = if (role == PackageFaceRole.FRONT || role == PackageFaceRole.BACK) 1.15f else .8f
    paint.color = AndroidColor.argb(92, 255, 255, 255)
    canvas.drawLine(points[0].x, points[0].y, points[1].x, points[1].y, paint)
    paint.color = AndroidColor.argb(118, 0, 0, 0)
    canvas.drawLine(points[3].x, points[3].y, points[2].x, points[2].y, paint)
}

private fun drawGeneratedFrontLabel(
    canvas: android.graphics.Canvas, points: List<ProjectedPoint>, spec: PhysicalPackageSpec,
    title: String, footer: Boolean = false,
) {
    val width = spec.record.widthMm * 8f * if (footer) .94f else spec.record.front.width
    val height = spec.record.heightMm * 8f * if (footer) .20f else spec.record.front.height
    val source = floatArrayOf(0f, 0f, width, 0f, width, height, 0f, height)
    val matrix = Matrix().apply { setPolyToPoly(source, 0, points.flatMap { listOf(it.x, it.y) }.toFloatArray(), 0, 4) }
    canvas.save()
    canvas.clipPath(packagePath(points))
    canvas.concat(matrix)
    // A bound notebook has a cover colour of its own: show that, with the title in foil.
    val ownCover = spec.coverColor?.let { runCatching { AndroidColor.parseColor(it) }.getOrNull() }
        ?.takeIf { spec.kind == PhysicalPackageKind.NOTEBOOK_BOUND && !footer }
    canvas.drawRect(0f, 0f, width, height, Paint().apply { color = ownCover ?: GeneratedLabelBackground })
    val paint = android.text.TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = if (ownCover != null) 0xFFE9CC83.toInt() else GeneratedLabelForeground
        textSize = if (footer) 74f else 108f
        typeface = android.graphics.Typeface.create(android.graphics.Typeface.SANS_SERIF, android.graphics.Typeface.BOLD)
    }
    val label = android.text.StaticLayout.Builder.obtain(title, 0, title.length, paint, (width * .88f).toInt().coerceAtLeast(1))
        .setAlignment(android.text.Layout.Alignment.ALIGN_CENTER).setIncludePad(false)
        .setMaxLines(if (footer) 2 else 4).setEllipsize(android.text.TextUtils.TruncateAt.END).build()
    canvas.save()
    canvas.translate(width * .06f, ((height - label.height) / 2f).coerceAtLeast(0f))
    label.draw(canvas)
    canvas.restore()
    canvas.restore()
}

private fun drawFrontDetails(
    canvas: android.graphics.Canvas,
    points: List<ProjectedPoint>,
    spec: PhysicalPackageSpec,
    backFace: Boolean = false,
) {
    val outline = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = when {
            spec.kind.isJewelCase() -> 4.2f
            spec.kind.isKeepCase() -> 3.4f
            else -> 2.2f
        }
        color = when (spec.kind) {
            PhysicalPackageKind.PS2_KEEP_CASE -> AndroidColor.rgb(15, 42, 84)
            PhysicalPackageKind.PS1_JEWEL_CASE -> AndroidColor.argb(205, 66, 76, 78)
            PhysicalPackageKind.CD_JEWEL_CASE -> AndroidColor.argb(170, 158, 177, 184)
            PhysicalPackageKind.MOVIE_KEEP_CASE -> AndroidColor.rgb(25, 47, 61)
            PhysicalPackageKind.BOUND_BOOK, PhysicalPackageKind.COMIC_BOOK, PhysicalPackageKind.NOTEBOOK_BOUND, PhysicalPackageKind.NOTEBOOK_SPIRAL -> configuredPackageColor(spec, null)
            else -> AndroidColor.argb(205, 35, 41, 42)
        }
    }
    canvas.drawPath(packagePath(points), outline)

    when {
        spec.kind.isJewelCase() -> {
            val compactDisc = spec.kind == PhysicalPackageKind.CD_JEWEL_CASE
            val hingeTop = interpolate(points[0], points[1], spec.frontArtworkInset)
            val hingeBottom = interpolate(points[3], points[2], spec.frontArtworkInset)
            outline.strokeWidth = if (compactDisc) 2.0f else 2.4f
            outline.color = if (compactDisc) AndroidColor.argb(155, 104, 121, 128) else AndroidColor.argb(190, 20, 27, 29)
            canvas.drawLine(hingeTop.x, hingeTop.y, hingeBottom.x, hingeBottom.y, outline)
            outline.strokeWidth = 1.1f
            outline.color = AndroidColor.argb(if (compactDisc) 188 else 150, 235, 245, 245)
            val clips = if (compactDisc) listOf(.16f, .84f) else listOf(.14f, .50f, .86f)
            clips.forEach { amount ->
                val outer = interpolate(points[0], points[3], amount)
                val inner = interpolate(hingeTop, hingeBottom, amount)
                canvas.drawLine(outer.x, outer.y, inner.x, inner.y, outline)
            }
            if (compactDisc) {
                val trayTop = interpolate(points[0], points[1], .965f)
                val trayBottom = interpolate(points[3], points[2], .965f)
                outline.color = AndroidColor.argb(105, 38, 52, 58)
                outline.strokeWidth = 1.15f
                canvas.drawLine(trayTop.x, trayTop.y, trayBottom.x, trayBottom.y, outline)
            }
            outline.color = AndroidColor.argb(110, 255, 255, 255)
            outline.strokeWidth = .9f
            canvas.drawPath(packagePath(insetQuad(points, .014f, .014f, .014f, .014f)), outline)
        }
        spec.kind.isKeepCase() -> {
            val groove = if (backFace) .965f else .035f
            val top = interpolate(points[0], points[1], groove)
            val bottom = interpolate(points[3], points[2], groove)
            outline.strokeWidth = 1.5f
            outline.color = AndroidColor.argb(135, 0, 0, 0)
            canvas.drawLine(top.x, top.y, bottom.x, bottom.y, outline)
            outline.strokeWidth = .85f
            outline.color = AndroidColor.argb(72, 255, 255, 255)
            canvas.drawPath(packagePath(insetQuad(points, .014f, .014f, .012f, .012f)), outline)
            drawEdgeHighlight(canvas, points, AndroidColor.argb(86, 255, 255, 255))
        }
        spec.kind.isCarton() -> {
            outline.strokeWidth = 1f
            outline.color = AndroidColor.argb(88, 15, 10, 7)
            listOf(.035f, .965f).forEach { amount ->
                val left = interpolate(points[0], points[3], amount)
                val right = interpolate(points[1], points[2], amount)
                canvas.drawLine(left.x, left.y, right.x, right.y, outline)
            }
        }
        spec.kind.isPrint() -> {
            val grooveTop = interpolate(points[0], points[1], if (backFace) .965f else .035f)
            val grooveBottom = interpolate(points[3], points[2], if (backFace) .965f else .035f)
            outline.strokeWidth = 2.6f
            outline.color = AndroidColor.argb(105, 18, 12, 8)
            canvas.drawLine(grooveTop.x, grooveTop.y, grooveBottom.x, grooveBottom.y, outline)
            outline.strokeWidth = 1.15f
            outline.color = AndroidColor.argb(98, 255, 244, 217)
            canvas.drawLine(points[0].x, points[0].y, points[1].x, points[1].y, outline)
            outline.color = AndroidColor.argb(120, 30, 18, 10)
            canvas.drawLine(points[3].x, points[3].y, points[2].x, points[2].y, outline)
        }
    }
}

private fun drawSideDetails(
    canvas: android.graphics.Canvas,
    points: List<ProjectedPoint>,
    spec: PhysicalPackageSpec,
    role: PackageFaceRole,
) {
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1f
        color = AndroidColor.argb(90, 255, 255, 255)
    }
    when {
        spec.kind.isPrint() -> when (role) {
            PackageFaceRole.SPINE -> {
                // Raised bands and a soft center highlight give a bound spine its curved profile.
                listOf(.12f, .88f).forEach { amount ->
                    val left = interpolate(points[0], points[3], amount)
                    val right = interpolate(points[1], points[2], amount)
                    paint.strokeWidth = 1.6f
                    paint.color = AndroidColor.argb(115, 28, 15, 8)
                    canvas.drawLine(left.x, left.y, right.x, right.y, paint)
                }
                listOf(.28f, .50f, .72f).forEachIndexed { index, amount ->
                    val top = interpolate(points[0], points[1], amount)
                    val bottom = interpolate(points[3], points[2], amount)
                    paint.strokeWidth = if (index == 1) 1.25f else .65f
                    paint.color = AndroidColor.argb(if (index == 1) 88 else 42, 255, 236, 202)
                    canvas.drawLine(top.x, top.y, bottom.x, bottom.y, paint)
                }
            }
            else -> Unit
        }
        spec.kind.isCarton() -> {
            listOf(.08f, .92f).forEach { amount ->
                val left = interpolate(points[0], points[3], amount)
                val right = interpolate(points[1], points[2], amount)
                canvas.drawLine(left.x, left.y, right.x, right.y, paint)
            }
            if (role == PackageFaceRole.TOP || role == PackageFaceRole.BOTTOM) {
                val start = interpolate(points[0], points[1], .5f)
                val end = interpolate(points[3], points[2], .5f)
                paint.color = AndroidColor.argb(105, 18, 12, 8)
                canvas.drawLine(start.x, start.y, end.x, end.y, paint)
            }
        }
        spec.kind.isJewelCase() -> {
            val compactDisc = spec.kind == PhysicalPackageKind.CD_JEWEL_CASE
            listOf(if (compactDisc) .16f else .18f, if (compactDisc) .84f else .78f).forEach { amount ->
                val left = interpolate(points[0], points[3], amount)
                val right = interpolate(points[1], points[2], amount)
                paint.strokeWidth = 1.5f
                paint.color = AndroidColor.argb(if (compactDisc) 105 else 150, 12, 17, 18)
                canvas.drawLine(left.x, left.y, right.x, right.y, paint)
            }
            val centerTop = interpolate(points[0], points[1], .5f)
            val centerBottom = interpolate(points[3], points[2], .5f)
            paint.strokeWidth = .8f
            paint.color = AndroidColor.argb(125, 245, 252, 252)
            canvas.drawLine(centerTop.x, centerTop.y, centerBottom.x, centerBottom.y, paint)
        }
        spec.kind.isKeepCase() -> {
            when (role) {
                PackageFaceRole.SPINE -> listOf(.07f, .93f).forEach { amount ->
                    val left = interpolate(points[0], points[3], amount)
                    val right = interpolate(points[1], points[2], amount)
                    paint.strokeWidth = 1.3f
                    paint.color = AndroidColor.argb(105, 0, 0, 0)
                    canvas.drawLine(left.x, left.y, right.x, right.y, paint)
                }
                PackageFaceRole.FORE_EDGE -> listOf(.27f, .73f).forEach { amount ->
                    val left = interpolate(points[0], points[3], amount)
                    val right = interpolate(points[1], points[2], amount)
                    paint.strokeWidth = 2.2f
                    paint.color = AndroidColor.argb(145, 0, 0, 0)
                    canvas.drawLine(left.x, left.y, right.x, right.y, paint)
                    paint.strokeWidth = .65f
                    paint.color = AndroidColor.argb(105, 255, 255, 255)
                    canvas.drawLine(left.x, left.y - .7f, right.x, right.y - .7f, paint)
                }
                PackageFaceRole.TOP, PackageFaceRole.BOTTOM -> {
                    val start = interpolate(points[0], points[1], .5f)
                    val end = interpolate(points[3], points[2], .5f)
                    paint.color = AndroidColor.argb(120, 0, 0, 0)
                    canvas.drawLine(start.x, start.y, end.x, end.y, paint)
                }
                else -> Unit
            }
        }
    }
}

private fun drawEdgeHighlight(canvas: android.graphics.Canvas, points: List<ProjectedPoint>, color: Int) {
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.1f
        this.color = color
    }
    val topLeft = interpolate(points[0], points[3], .012f)
    val topRight = interpolate(points[1], points[2], .012f)
    canvas.drawLine(topLeft.x, topLeft.y, topRight.x, topRight.y, paint)
}

internal fun packageConstructionColor(kind: PhysicalPackageKind): Int =
    generatedSpineMaterialColor(kind, artworkColor = null)

internal fun packageFallbackSpineColor(kind: PhysicalPackageKind, coverMaterial: Int?): Int =
    generatedSpineMaterialColor(kind, coverMaterial)

internal fun configuredPackageColor(spec: PhysicalPackageSpec, artworkColor: Int?): Int =
    spec.coverColor?.let { runCatching { AndroidColor.parseColor(it) }.getOrNull() }
        ?: generatedSpineMaterialColor(spec.kind, artworkColor)

internal fun shade(color: Int, factor: Float): Int = AndroidColor.rgb(
    (AndroidColor.red(color) * factor).toInt().coerceIn(0, 255),
    (AndroidColor.green(color) * factor).toInt().coerceIn(0, 255),
    (AndroidColor.blue(color) * factor).toInt().coerceIn(0, 255),
)

private fun drawPackageTexture(
    canvas: android.graphics.Canvas,
    bitmap: Bitmap,
    points: List<ProjectedPoint>,
    targetRatio: Float,
    fit: Boolean = true,
    /** With [fit], fill the whole face: the image's outermost row or column repeats into the space it leaves. */
    extendEdges: Boolean = false,
) {
    val fittedPoints = if (fit) {
        val bitmapRatio = bitmap.width.toFloat() / bitmap.height.coerceAtLeast(1)
        val panel = fittedArtworkPanel(bitmapRatio, targetRatio)
        insetQuad(points, panel.left, 1f - panel.right, panel.top, 1f - panel.bottom)
    } else {
        points
    }
    val sourcePanel = if (fit) {
        com.sblock.cloudshelf.core.model.PackagePanel()
    } else {
        croppedArtworkSource(bitmap.width.toFloat() / bitmap.height.coerceAtLeast(1), targetRatio)
    }
    val left = bitmap.width * sourcePanel.left
    val right = bitmap.width * sourcePanel.right
    val top = bitmap.height * sourcePanel.top
    val bottom = bitmap.height * sourcePanel.bottom
    val source = floatArrayOf(left, top, right, top, right, bottom, left, bottom)
    val destination = fittedPoints.flatMap { listOf(it.x, it.y) }.toFloatArray()
    val matrix = Matrix().apply { setPolyToPoly(source, 0, destination, 0, 4) }
    canvas.save()
    canvas.clipPath(packagePath(points))
    if (fit && extendEdges) {
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
            shader = android.graphics.BitmapShader(bitmap, android.graphics.Shader.TileMode.CLAMP, android.graphics.Shader.TileMode.CLAMP)
                .apply { setLocalMatrix(matrix) }
        }
        canvas.drawPath(packagePath(points), paint)
    } else {
        canvas.drawBitmap(bitmap, matrix, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
    }
    canvas.restore()
}

private fun insetQuad(
    points: List<ProjectedPoint>,
    left: Float,
    right: Float,
    top: Float,
    bottom: Float,
): List<ProjectedPoint> {
    val topLeft = interpolate(interpolate(points[0], points[1], left), interpolate(points[3], points[2], left), top)
    val topRight = interpolate(interpolate(points[0], points[1], 1f - right), interpolate(points[3], points[2], 1f - right), top)
    val bottomRight = interpolate(interpolate(points[0], points[1], 1f - right), interpolate(points[3], points[2], 1f - right), 1f - bottom)
    val bottomLeft = interpolate(interpolate(points[0], points[1], left), interpolate(points[3], points[2], left), 1f - bottom)
    return listOf(topLeft, topRight, bottomRight, bottomLeft)
}

private fun packagePath(points: List<ProjectedPoint>) = Path().apply {
    moveTo(points[0].x, points[0].y)
    points.drop(1).forEach { lineTo(it.x, it.y) }
    close()
}

private fun packageBounds(points: List<ProjectedPoint>) = RectF(
    points.minOf { it.x }, points.minOf { it.y }, points.maxOf { it.x }, points.maxOf { it.y },
)

private fun interpolate(start: ProjectedPoint, end: ProjectedPoint, amount: Float) = ProjectedPoint(
    start.x + (end.x - start.x) * amount,
    start.y + (end.y - start.y) * amount,
    start.z + (end.z - start.z) * amount,
)
