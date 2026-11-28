package com.sblock.cloudshelf.feature.reader

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import com.sblock.cloudshelf.feature.books.pageCurlEdgeX
import kotlin.math.min

/**
 * Draws a page lifting off the screen: the outgoing page's image, clipped along a curved crease, with
 * the blank back of the sheet folding over. The text reader and the page reader both turn pages with
 * it, so a turn looks the same whatever is being read. The incoming page is drawn underneath by the caller.
 */
internal class PageCurlPainter(filterBitmap: Boolean = true) {
    private val bitmapPaint = Paint(Paint.ANTI_ALIAS_FLAG or if (filterBitmap) Paint.FILTER_BITMAP_FLAG else 0)
    private val effectPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val clipPath = Path()
    private val foldPath = Path()
    private val creasePath = Path()
    private val target = RectF()

    /**
     * [progress] runs from 0 (flat) to 1 (gone). [forward] lifts the page from its right edge. [touchY]
     * is where the finger holds the sheet; [fromTop] says which corner leads. [backColor] is the sheet's back.
     */
    fun draw(
        canvas: Canvas, image: Bitmap, width: Int, height: Int,
        progress: Float, forward: Boolean, fromTop: Boolean, touchY: Float, backColor: Int, density: Float,
    ) = draw(canvas, width, height, progress, forward, fromTop, touchY, backColor, density) {
        target.set(0f, 0f, width.toFloat(), height.toFloat())
        it.drawBitmap(image, null, target, bitmapPaint)
    }

    /** As above, with [drawPage] painting the outgoing page, so a caller need not flatten it into one image. */
    fun draw(
        canvas: Canvas, width: Int, height: Int,
        progress: Float, forward: Boolean, fromTop: Boolean, touchY: Float, backColor: Int, density: Float,
        drawPage: (Canvas) -> Unit,
    ) {
        if (width <= 0 || height <= 0) return
        if (progress <= .001f) {
            drawPage(canvas)
            return
        }
        val edge = pageCurlEdgeX(width.toFloat(), progress, forward)
        val curlWidth = (width * .20f).coerceIn(36f, width * .30f)
        val curve = curlWidth * .18f
        val pageHeight = height.toFloat()
        val anchorY = touchY.coerceIn(1f, pageHeight - 1f)
        val lowerHeight = pageHeight - anchorY
        val side = if (forward) 1f else -1f
        val topDistance = anchorY / pageHeight
        val bottomDistance = lowerHeight / pageHeight
        val linearTravel = width * progress
        val cornerTravel = min(width.toFloat(), linearTravel * 1.05f)
        val laggedTravel = width * progress * progress
        fun xForTravel(travel: Float) = if (forward) width - travel else travel
        val topX = xForTravel(if (fromTop) cornerTravel else laggedTravel)
        val touchX = edge - side * curve * .30f
        val bottomX = xForTravel(if (fromTop) laggedTravel else cornerTravel)

        fun addCrease(path: Path) {
            path.lineTo(topX, 0f)
            path.cubicTo(
                topX, anchorY * .42f,
                touchX, anchorY * .62f,
                touchX, anchorY,
            )
            path.cubicTo(
                touchX, anchorY + lowerHeight * .38f,
                bottomX, anchorY + lowerHeight * .58f,
                bottomX, pageHeight,
            )
        }

        creasePath.reset()
        creasePath.moveTo(topX, 0f)
        creasePath.cubicTo(
            topX, anchorY * .42f,
            touchX, anchorY * .62f,
            touchX, anchorY,
        )
        creasePath.cubicTo(
            touchX, anchorY + lowerHeight * .38f,
            bottomX, anchorY + lowerHeight * .58f,
            bottomX, pageHeight,
        )

        clipPath.reset()
        if (forward) clipPath.moveTo(0f, 0f) else clipPath.moveTo(width.toFloat(), 0f)
        addCrease(clipPath)
        if (forward) clipPath.lineTo(0f, pageHeight) else clipPath.lineTo(width.toFloat(), pageHeight)
        clipPath.close()
        canvas.save()
        canvas.clipPath(clipPath)
        drawPage(canvas)
        canvas.restore()

        val exposed = if (forward) width - edge else edge
        val foldExtent = min(curlWidth * .78f, exposed * .56f).coerceAtLeast(1f)
        val innerTopX = topX - side * foldExtent * (.30f + .70f * (1f - topDistance))
        val innerTouchX = touchX - side * foldExtent
        val innerBottomX = bottomX - side * foldExtent * (.30f + .70f * (1f - bottomDistance))
        foldPath.reset()
        foldPath.moveTo(innerTopX, 0f)
        addCrease(foldPath)
        foldPath.lineTo(innerBottomX, pageHeight)
        foldPath.cubicTo(
            innerBottomX, anchorY + lowerHeight * .58f,
            innerTouchX, anchorY + lowerHeight * .38f,
            innerTouchX, anchorY,
        )
        foldPath.cubicTo(
            innerTouchX, anchorY * .62f,
            innerTopX, anchorY * .42f,
            innerTopX, 0f,
        )
        foldPath.close()
        // A sheet is opaque. Keep its back blank instead of mirroring publication text.
        effectPaint.style = Paint.Style.FILL
        effectPaint.color = backColor
        canvas.drawPath(foldPath, effectPaint)
        val lightBack = Color.red(backColor) + Color.green(backColor) + Color.blue(backColor) >= 384
        effectPaint.color = if (lightBack) 0x10000000 else 0x14FFFFFF
        canvas.drawPath(foldPath, effectPaint)

            effectPaint.style = Paint.Style.STROKE
        effectPaint.strokeCap = Paint.Cap.ROUND
        effectPaint.strokeWidth = min(width * .035f, 12f * density)
        effectPaint.color = 0x30000000
        canvas.drawPath(creasePath, effectPaint)
        canvas.save()
        canvas.translate(-side * 2.5f * density, 0f)
        effectPaint.strokeWidth = 2.2f * density
        effectPaint.color = 0x38FFFFFF
        canvas.drawPath(creasePath, effectPaint)
        canvas.restore()
        effectPaint.style = Paint.Style.FILL
    }
}
