package com.sblock.cloudshelf.ui.collection

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import com.sblock.cloudshelf.core.model.MediaKind

/** The single generated-spine design used by both shelf objects and projected packages. */
internal data class GeneratedSpineArtwork(
    val kind: PhysicalPackageKind,
    val materialColor: Int,
    val title: String = "",
    val brand: GameSpineBrand? = null,
    val cover: Bitmap? = null,
    val secondaryText: String? = null,
    val mediaKind: MediaKind = MediaKind.UNKNOWN,
)

/** Resolves the common material used when no dedicated spine scan exists. */
internal fun generatedSpineMaterialColor(kind: PhysicalPackageKind, artworkColor: Int?): Int = artworkColor ?: when (kind) {
    PhysicalPackageKind.PS2_KEEP_CASE -> 0xFF102B56.toInt()
    PhysicalPackageKind.PS1_JEWEL_CASE -> 0xFF667174.toInt()
    PhysicalPackageKind.CD_JEWEL_CASE -> 0xFFBAC5CA.toInt()
    PhysicalPackageKind.MOVIE_KEEP_CASE -> 0xFF244E68.toInt()
    PhysicalPackageKind.GAME_KEEP_CASE -> 0xFF303738.toInt()
    PhysicalPackageKind.NDS_KEEP_CASE, PhysicalPackageKind.NDS_POKEWALKER_CARTON -> 0xFF202627.toInt()
    PhysicalPackageKind.GBA_CARTON -> 0xFF315C50.toInt()
    PhysicalPackageKind.GB_CARTON -> 0xFF343839.toInt()
    PhysicalPackageKind.GBC_CARTON -> 0xFF4B4058.toInt()
    PhysicalPackageKind.SNES_CARTON -> 0xFF5A4635.toInt()
    PhysicalPackageKind.SFC_CARTON -> 0xFF675D50.toInt()
    PhysicalPackageKind.BLURAY_BOX_SET -> 0xFF3D1027.toInt()
    PhysicalPackageKind.BOUND_BOOK, PhysicalPackageKind.COMIC_BOOK, PhysicalPackageKind.NOTEBOOK_BOUND, PhysicalPackageKind.NOTEBOOK_SPIRAL -> 0xFF6D3528.toInt()
    PhysicalPackageKind.COLLECTION_SLEEVE, PhysicalPackageKind.GENERIC -> 0xFF414747.toInt()
}

/** Draws a generated spine in a tall, unprojected rectangle. Callers can map the result into 3D. */
internal fun drawGeneratedSpineArtwork(
    canvas: Canvas,
    bounds: RectF,
    artwork: GeneratedSpineArtwork,
) {
    val width = bounds.width()
    val height = bounds.height()
    val material = artwork.materialColor
    val background = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(
            bounds.left,
            bounds.top,
            bounds.right,
            bounds.top,
            intArrayOf(shadeSpineColor(material, .42f), shadeSpineColor(material, .88f), material, shadeSpineColor(material, .50f)),
            floatArrayOf(0f, .22f, .68f, 1f),
            Shader.TileMode.CLAMP,
        )
    }
    canvas.drawRect(bounds, background)

    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    paint.strokeWidth = width * .018f
    paint.color = Color.argb(105, 255, 255, 255)
    canvas.drawLine(bounds.left + width * .055f, bounds.top, bounds.left + width * .055f, bounds.bottom, paint)
    paint.color = Color.argb(150, 0, 0, 0)
    canvas.drawLine(bounds.right - width * .055f, bounds.top, bounds.right - width * .055f, bounds.bottom, paint)

    when {
        artwork.kind.isPrint() -> drawBookSpineDetails(canvas, bounds, paint)
        artwork.kind.isJewelCase() -> drawJewelCaseSpineDetails(canvas, bounds, paint, artwork.kind == PhysicalPackageKind.CD_JEWEL_CASE)
        artwork.kind.isKeepCase() -> drawKeepCaseSpineDetails(canvas, bounds, paint)
        artwork.kind.isCarton() -> drawCartonSpineDetails(canvas, bounds, paint)
    }
    val titleBounds = when {
        artwork.brand != null -> {
            drawGameSpineBrand(canvas, bounds, artwork.brand)
            RectF(bounds.left, bounds.top + height * .17f, bounds.right, bounds.bottom - height * .07f)
        }
        else -> bounds
    }
    drawGeneratedSpineTitle(canvas, titleBounds, artwork)
}

private fun drawGameSpineBrand(canvas: Canvas, bounds: RectF, brand: GameSpineBrand) {
    val height = bounds.height()
    val panel = RectF(bounds.left, bounds.top, bounds.right, bounds.top + height * .145f)
    val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    paint.color = when (brand.system) {
        GameSpineSystem.PLAYSTATION_2 -> Color.BLACK
        GameSpineSystem.NINTENDO_DS -> if (brand.region == "JP") 0xFFF4F4F1.toInt() else 0xFFF7F7F5.toInt()
        GameSpineSystem.SUPER_FAMICOM -> 0xFF0D3F31.toInt()
        else -> 0xFFF5F3EC.toInt()
    }
    canvas.drawRect(panel, paint)
    canvas.save()
    canvas.rotate(90f, panel.centerX(), panel.centerY())
    val target = RectF(panel.centerX() - panel.height() * .44f, panel.centerY() - panel.width() * .36f,
        panel.centerX() + panel.height() * .44f, panel.centerY() + panel.width() * .36f)
    val logo = brand.logo
    if (logo != null) {
        val scale = minOf(target.width() / logo.width, target.height() / logo.height)
        val width = logo.width * scale
        val logoHeight = logo.height * scale
        canvas.drawBitmap(logo, null, RectF(target.centerX() - width / 2f, target.centerY() - logoHeight / 2f,
            target.centerX() + width / 2f, target.centerY() + logoHeight / 2f), paint)
    } else {
        val diameter = minOf(target.height(), target.width() * .22f)
        intArrayOf(0xFF1762AA.toInt(), 0xFFCF2534.toInt(), 0xFFF3BD24.toInt(), 0xFF22934D.toInt()).forEachIndexed { index, color ->
            paint.color = color
            val x = target.left + (index % 2) * diameter * .48f
            val y = target.centerY() - diameter / 2f + (index / 2) * diameter * .48f
            canvas.drawOval(RectF(x, y, x + diameter * .42f, y + diameter * .42f), paint)
        }
        paint.color = Color.WHITE
        paint.typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD_ITALIC)
        paint.textSize = diameter * .32f
        canvas.drawText("SUPER FAMICOM", target.left + diameter * 1.05f,
            target.centerY() - (paint.fontMetrics.ascent + paint.fontMetrics.descent) / 2f, paint)
    }
    canvas.restore()

    paint.color = if (brand.system == GameSpineSystem.SUPER_FAMICOM) 0xFF0D3F31.toInt() else 0xFFF5F3EC.toInt()
    canvas.drawRect(bounds.left, bounds.bottom - height * .055f, bounds.right, bounds.bottom, paint)
}

private fun drawBookSpineDetails(canvas: Canvas, bounds: RectF, paint: Paint) {
    val width = bounds.width()
    val height = bounds.height()
    listOf(.10f, .90f).forEach { position ->
        paint.strokeWidth = height * .007f
        paint.color = Color.argb(125, 35, 18, 9)
        val y = bounds.top + height * position
        canvas.drawLine(bounds.left, y, bounds.right, y, paint)
        paint.strokeWidth = height * .002f
        paint.color = Color.argb(95, 255, 230, 184)
        canvas.drawLine(bounds.left + width * .08f, y - height * .006f, bounds.right - width * .08f, y - height * .006f, paint)
    }
    paint.strokeWidth = width * .012f
    paint.color = Color.argb(52, 255, 238, 202)
    canvas.drawLine(bounds.left + width * .52f, bounds.top, bounds.left + width * .52f, bounds.bottom, paint)
}

private fun drawJewelCaseSpineDetails(canvas: Canvas, bounds: RectF, paint: Paint, compactDisc: Boolean) {
    val width = bounds.width()
    val height = bounds.height()
    paint.style = Paint.Style.FILL
    paint.color = if (compactDisc) Color.argb(82, 245, 252, 255) else Color.argb(210, 13, 18, 19)
    canvas.drawRect(bounds.left, bounds.top, bounds.right, bounds.top + height * .15f, paint)
    paint.style = Paint.Style.STROKE
    paint.strokeWidth = width * .025f
    paint.color = Color.argb(if (compactDisc) 205 else 150, 238, 248, 248)
    canvas.drawLine(bounds.left + width * .18f, bounds.top, bounds.left + width * .18f, bounds.bottom, paint)
    paint.color = Color.argb(if (compactDisc) 115 else 165, 12, 17, 18)
    listOf(.22f, .78f).forEach { position ->
        val y = bounds.top + height * position
        canvas.drawLine(bounds.left, y, bounds.left + width * .30f, y, paint)
    }
    if (compactDisc) {
        paint.color = Color.argb(120, 255, 255, 255)
        paint.strokeWidth = width * .05f
        canvas.drawLine(bounds.right - width * .16f, bounds.top, bounds.right - width * .16f, bounds.bottom, paint)
    }
}

private fun drawKeepCaseSpineDetails(canvas: Canvas, bounds: RectF, paint: Paint) {
    val width = bounds.width()
    val height = bounds.height()
    listOf(.065f, .935f).forEach { position ->
        val y = bounds.top + height * position
        paint.strokeWidth = height * .006f
        paint.color = Color.argb(145, 0, 0, 0)
        canvas.drawLine(bounds.left, y, bounds.right, y, paint)
        paint.strokeWidth = height * .0015f
        paint.color = Color.argb(82, 255, 255, 255)
        canvas.drawLine(bounds.left + width * .08f, y - height * .005f, bounds.right - width * .08f, y - height * .005f, paint)
    }
}

private fun drawCartonSpineDetails(canvas: Canvas, bounds: RectF, paint: Paint) {
    val width = bounds.width()
    val height = bounds.height()
    listOf(.055f, .945f).forEach { position ->
        val y = bounds.top + height * position
        paint.strokeWidth = height * .0035f
        paint.color = Color.argb(110, 22, 12, 7)
        canvas.drawLine(bounds.left + width * .05f, y, bounds.right - width * .05f, y, paint)
    }
    paint.strokeWidth = width * .012f
    paint.color = Color.argb(45, 255, 245, 220)
    canvas.drawLine(bounds.centerX(), bounds.top + height * .06f, bounds.centerX(), bounds.bottom - height * .06f, paint)
}

private fun drawGeneratedSpineTitle(canvas: Canvas, bounds: RectF, artwork: GeneratedSpineArtwork) {
    val title = artwork.title.trim()
    if (title.isEmpty()) return
    val secondary = artwork.secondaryText?.trim().orEmpty()
    val displayTitle = when {
        secondary.isEmpty() -> title
        artwork.mediaKind == MediaKind.MUSIC -> "$title · $secondary"
        else -> "$title · $secondary"
    }
    // Canonical package coordinates are 8 pixels/mm. Thickness never enlarges type.
    val branded = artwork.brand != null
    val paint = android.text.TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        color = GeneratedLabelForeground
        textSize = minOf(if (branded) 48f else 64f, bounds.width() * if (branded) .48f else .78f)
        typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
    }
    val available = bounds.height() * if (branded) .72f else .80f
    val label = android.text.TextUtils.ellipsize(displayTitle, paint, available, android.text.TextUtils.TruncateAt.END).toString()
    val textWidth = paint.measureText(label)
    canvas.save()
    canvas.rotate(90f, bounds.centerX(), bounds.centerY())
    val metrics = paint.fontMetrics
    val baseline = bounds.centerY() - (metrics.ascent + metrics.descent) / 2f
    paint.style = Paint.Style.STROKE
    paint.strokeWidth = maxOf(2f, paint.textSize * .09f)
    paint.color = if (spineMaterialIsLight(artwork.materialColor)) Color.argb(210, 255, 255, 255) else Color.argb(220, 0, 0, 0)
    canvas.drawText(label, bounds.centerX() - textWidth / 2f, baseline, paint)
    paint.style = Paint.Style.FILL
    paint.color = if (spineMaterialIsLight(artwork.materialColor)) 0xFF171A1B.toInt() else Color.WHITE
    canvas.drawText(label, bounds.centerX() - textWidth / 2f, baseline, paint)
    canvas.restore()
}

internal fun spineMaterialIsLight(color: Int): Boolean {
    fun channel(value: Int): Double {
        val normalized = value / 255.0
        return if (normalized <= .04045) normalized / 12.92 else Math.pow((normalized + .055) / 1.055, 2.4)
    }
    val red = color ushr 16 and 0xff
    val green = color ushr 8 and 0xff
    val blue = color and 0xff
    val luminance = .2126 * channel(red) + .7152 * channel(green) + .0722 * channel(blue)
    return luminance > .48
}

private fun shadeSpineColor(color: Int, factor: Float): Int = Color.rgb(
    (Color.red(color) * factor).toInt().coerceIn(0, 255),
    (Color.green(color) * factor).toInt().coerceIn(0, 255),
    (Color.blue(color) * factor).toInt().coerceIn(0, 255),
)
