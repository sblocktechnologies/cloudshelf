package com.sblock.cloudshelf.ui.detail

import android.graphics.*
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import com.sblock.cloudshelf.ui.collection.PhysicalPackageSpec
import com.sblock.cloudshelf.ui.collection.fittedArtworkPanel

/** Panel coordinates are millimeters. The package envelope and shelf spacing do not change. */
internal fun drawSpiralNotebookPanel(
    canvas: Canvas, spec: PhysicalPackageSpec, role: PackageFaceRole, cover: Bitmap?, title: String,
) {
    val w = when (role) {
        PackageFaceRole.SPINE, PackageFaceRole.FORE_EDGE -> spec.record.depthMm
        else -> spec.record.widthMm
    }
    val h = when (role) {
        PackageFaceRole.TOP, PackageFaceRole.BOTTOM -> spec.record.depthMm
        else -> spec.record.heightMm
    }
    val base = spec.coverColor?.let { runCatching { Color.parseColor(it) }.getOrNull() } ?: 0xff202021.toInt()
    val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    fun fill(color: Int) { paint.shader = null; paint.style = Paint.Style.FILL; paint.color = color }
    fun line(color: Int, width: Float) { fill(color); paint.style = Paint.Style.STROKE; paint.strokeWidth = width }

    if (role == PackageFaceRole.FRONT || role == PackageFaceRole.BACK) {
        val back = role == PackageFaceRole.BACK
        // The wire occupies the reserved binding margin, not extra shelf width.
        canvas.save()
        if (back) { canvas.translate(w, 0f); canvas.scale(-1f, 1f) }
        fill(0xffe6dfce.toInt())
        canvas.drawRoundRect(5.2f, .8f, w - .6f, h - .5f, 3f, 3f, paint)
        val board = RectF(6f, .1f, w - .2f, h - 1f)
        fill(base)
        paint.shader = LinearGradient(6f, 0f, w, h, intArrayOf(lighten(base, 1.16f), base, lighten(base, .78f)), null, Shader.TileMode.CLAMP)
        canvas.drawRoundRect(board, 3.5f, 3.5f, paint)
        // Fine deterministic grain, fixed in package space rather than screen space.
        canvas.save()
        canvas.clipPath(Path().apply { addRoundRect(board, 3.5f, 3.5f, Path.Direction.CW) })
        fill(Color.WHITE)
        paint.shader = BitmapShader(notebookGrain, Shader.TileMode.REPEAT, Shader.TileMode.REPEAT).apply {
            val scale = if (spec.coverStyle == "linen") .10f else .175f
            setLocalMatrix(Matrix().apply { setScale(scale, scale) })
        }
        canvas.drawRect(board, paint)
        canvas.restore()
        line(0x406f6f6f, .18f)
        canvas.drawRoundRect(board, 3.5f, 3.5f, paint)
        canvas.restore()
        if (cover != null) {
            val panel = if (back) spec.record.back else spec.record.front
            val fit = fittedArtworkPanel(cover.width.toFloat() / cover.height, (w * panel.width) / (h * panel.height))
            val dest = RectF(w * (panel.left + fit.left * panel.width), h * (panel.top + fit.top * panel.height),
                w * (panel.left + fit.right * panel.width), h * (panel.top + fit.bottom * panel.height))
            canvas.drawBitmap(cover, null, dest, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
        } else if (!back) {
            val text = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
                color = 0xffe9cc83.toInt()
                textSize = 6.3f
                typeface = Typeface.create("serif", Typeface.NORMAL)
                shader = LinearGradient(0f, h * .29f, 0f, h * .38f,
                    intArrayOf(0xffb18c45.toInt(), 0xffffe8a5.toInt(), 0xffcfaa62.toInt()), null, Shader.TileMode.CLAMP)
            }
            val labelWidth = (w - 32f).toInt().coerceAtLeast(1)
            val label = StaticLayout.Builder.obtain(title, 0, title.length, text, labelWidth)
                .setAlignment(Layout.Alignment.ALIGN_CENTER).setIncludePad(false).setMaxLines(4)
                .setEllipsize(TextUtils.TruncateAt.END).build()
            canvas.save()
            canvas.translate(19f, h * .30f)
            label.draw(canvas)
            canvas.restore()
        }
        canvas.save()
        if (back) { canvas.translate(w, 0f); canvas.scale(-1f, 1f) }
        spiralRingCenters(h).forEach { cy ->
            fill(0xff0c0c0d.toInt())
            canvas.drawRoundRect(8.3f, cy - 1.9f, 11.6f, cy + 1.9f, .35f, .35f, paint)
            line(0xff8b7953.toInt(), .22f)
            canvas.drawRoundRect(8.3f, cy - 1.9f, 11.6f, cy + 1.9f, .35f, .35f, paint)
            drawTwinWire(canvas, RectF(.7f, cy - 1.35f, 10.4f, cy + 1.35f))
        }
        canvas.restore()
    } else {
        // Exposed cream page block, recessed between the two separate cover boards.
        val vertical = role == PackageFaceRole.SPINE || role == PackageFaceRole.FORE_EDGE
        fill(base)
        if (vertical) {
            canvas.drawRect(.3f, .6f, 1f, h - .6f, paint)
            canvas.drawRect(w - 1f, .6f, w - .3f, h - .6f, paint)
        } else {
            canvas.drawRect(6f, .3f, w - .5f, 1f, paint)
            canvas.drawRect(6f, h - 1f, w - .5f, h - .3f, paint)
        }
        val inset = minOf(1.2f, (if (vertical) w else h) * .2f)
        val pages = if (vertical) RectF(inset, 2f, w - inset, h - 2f) else RectF(7f, inset, w - 1.6f, h - inset)
        fill(0xfff4eddf.toInt())
        paint.shader = LinearGradient(pages.left, pages.top, if (vertical) pages.right else pages.left,
            if (vertical) pages.top else pages.bottom, intArrayOf(0xffbdb4a2.toInt(), 0xfffaf4e6.toInt(), 0xffded5c4.toInt()), null, Shader.TileMode.CLAMP)
        canvas.drawRect(pages, paint)
        line(0x557c725f, .12f)
        repeat(32) { index ->
            val t = (index + 1) / 33f
            if (vertical) {
                val x = pages.left + pages.width() * t
                canvas.drawLine(x, pages.top, x, pages.bottom, paint)
            } else {
                val y = pages.top + pages.height() * t
                canvas.drawLine(pages.left, y, pages.right, y, paint)
            }
        }
        if (role == PackageFaceRole.SPINE) {
            spiralRingCenters(h).forEach { cy -> drawTwinWire(canvas, RectF(.65f, cy - 1.45f, w - .65f, cy + 1.45f)) }
        }
    }
}

/** Same pitch and end margins on the front, back and binding faces. Not a product specification. */
internal fun spiralRingCenters(heightMm: Float): List<Float> {
    val count = ((heightMm - 12f) / 8.5f).toInt().coerceAtLeast(2)
    return List(count) { 7f + it * (heightMm - 14f) / (count - 1) }
}

private fun drawTwinWire(canvas: Canvas, bounds: RectF) {
    val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    for (offset in listOf(-.60f, .60f)) {
        val loop = RectF(bounds).apply { offset(0f, offset) }
        paint.shader = null
        paint.color = 0x88000000.toInt()
        paint.strokeWidth = .9f
        canvas.drawOval(RectF(loop).apply { offset(.25f, .35f) }, paint)
        paint.strokeWidth = .62f
        paint.shader = LinearGradient(loop.left, loop.top, loop.right, loop.bottom,
            intArrayOf(0xff8a6429.toInt(), 0xffe3bd64.toInt(), 0xffffefb6.toInt(), 0xffaf853c.toInt()),
            floatArrayOf(0f, .28f, .48f, 1f), Shader.TileMode.CLAMP)
        canvas.drawOval(loop, paint)
        paint.shader = null
        paint.color = 0xffffe9a6.toInt()
        paint.strokeWidth = .16f
        canvas.drawArc(loop, 195f, 115f, false, paint)
    }
}

private val notebookGrain by lazy {
    Bitmap.createBitmap(8, 8, Bitmap.Config.ARGB_8888).apply {
        setPixel(1, 1, 0x12ffffff)
        setPixel(5, 3, 0x0affffff)
        setPixel(3, 6, 0x10000000)
    }
}

private fun lighten(color: Int, factor: Float) = Color.rgb(
    (Color.red(color) * factor).toInt().coerceIn(0, 255),
    (Color.green(color) * factor).toInt().coerceIn(0, 255),
    (Color.blue(color) * factor).toInt().coerceIn(0, 255),
)
