package com.sblock.cloudshelf.widget

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import kotlin.math.max

/** Renders a complete cover as a small floating package for launcher widgets. */
internal object WidgetCoverRenderer {
    const val WIDTH = 196
    const val HEIGHT = 276

    private val directions = intArrayOf(1, -1, 1, -1, 1)
    private val rolls = floatArrayOf(-2.6f, 1.7f, -1.4f, 2.4f, -1.8f)

    /** A media-specific temporary image. Widget item slots never fall back to the app logo. */
    fun titleCard(title: String): Bitmap {
        val width = 160
        val height = 220
        val result = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(result)
        val hue = ((title.hashCode().toLong() and 0x7fffffff) % 360).toFloat()
        val top = Color.HSVToColor(floatArrayOf(hue, .48f, .48f))
        val bottom = Color.HSVToColor(floatArrayOf((hue + 24f) % 360f, .7f, .2f))
        val background = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = LinearGradient(0f, 0f, width.toFloat(), height.toFloat(), top, bottom, Shader.TileMode.CLAMP)
        }
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), background)
        canvas.drawRect(10f, 12f, 14f, height - 12f, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x99FFFFFF.toInt() })

        val text = title.trim().ifEmpty { "Untitled" }
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = 18f
            typeface = android.graphics.Typeface.create(android.graphics.Typeface.DEFAULT, android.graphics.Typeface.BOLD)
            setShadowLayer(2f, 0f, 1f, 0x99000000.toInt())
        }
        val lines = wrapTitle(text, paint, width - 42f).take(5)
        val lineHeight = 23f
        var baseline = height / 2f - (lines.size - 1) * lineHeight / 2f
        lines.forEach { line ->
            canvas.drawText(line, 25f, baseline, paint)
            baseline += lineHeight
        }
        return result
    }

    private fun wrapTitle(title: String, paint: Paint, maxWidth: Float): List<String> {
        val lines = mutableListOf<String>()
        var current = ""
        title.split(Regex("\\s+")).forEach { word ->
            val candidate = if (current.isEmpty()) word else "$current $word"
            if (current.isNotEmpty() && paint.measureText(candidate) > maxWidth) {
                lines += current
                current = word
            } else {
                current = candidate
            }
        }
        if (current.isNotEmpty()) lines += current
        return lines.ifEmpty { listOf("Untitled") }
    }

    fun render(source: Bitmap, position: Int): Bitmap {
        require(source.width > 0 && source.height > 0)
        val result = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(result)
        val direction = directions[position.mod(directions.size)]
        val sourceRatio = source.width.toFloat() / source.height
        val maxFrontWidth = 156f
        val maxFrontHeight = 228f
        val frontWidth: Float
        val frontHeight: Float
        if (sourceRatio * maxFrontHeight <= maxFrontWidth) {
            frontHeight = maxFrontHeight
            frontWidth = max(56f, frontHeight * sourceRatio)
        } else {
            frontWidth = maxFrontWidth
            frontHeight = frontWidth / sourceRatio
        }

        val depth = (frontWidth * 0.065f).coerceIn(7f, 12f)
        val perspective = (frontWidth * 0.052f).coerceIn(5f, 10f)
        val totalWidth = frontWidth + depth
        val left = (WIDTH - totalWidth) / 2f
        val top = (HEIGHT - frontHeight) / 2f

        canvas.save()
        canvas.rotate(rolls[position.mod(rolls.size)], WIDTH / 2f, HEIGHT / 2f)

        val front = if (direction > 0) {
            floatArrayOf(
                left + depth, top + perspective,
                left + depth + frontWidth, top,
                left + depth + frontWidth, top + frontHeight,
                left + depth, top + frontHeight - perspective,
            )
        } else {
            floatArrayOf(
                left, top,
                left + frontWidth, top + perspective,
                left + frontWidth, top + frontHeight - perspective,
                left, top + frontHeight,
            )
        }
        val frontPath = front.toPath()
        val shadowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.BLACK
            setShadowLayer(13f, direction * 4f, 9f, 0x80000000.toInt())
        }
        canvas.drawPath(frontPath, shadowPaint)

        val sidePath = Path()
        if (direction > 0) {
            sidePath.moveTo(left, top + perspective + 3f)
            sidePath.lineTo(front[0], front[1])
            sidePath.lineTo(front[6], front[7])
            sidePath.lineTo(left, top + frontHeight - perspective + 3f)
        } else {
            sidePath.moveTo(front[2], front[3])
            sidePath.lineTo(left + frontWidth + depth, top + perspective + 3f)
            sidePath.lineTo(left + frontWidth + depth, top + frontHeight - perspective + 3f)
            sidePath.lineTo(front[4], front[5])
        }
        sidePath.close()
        val sidePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = LinearGradient(
                left,
                top,
                left + totalWidth,
                top,
                0xFF26384B.toInt(),
                0xFF09111B.toInt(),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawPath(sidePath, sidePaint)

        val sourcePoints = floatArrayOf(
            0f, 0f,
            source.width.toFloat(), 0f,
            source.width.toFloat(), source.height.toFloat(),
            0f, source.height.toFloat(),
        )
        val matrix = Matrix().apply { setPolyToPoly(sourcePoints, 0, front, 0, 4) }
        canvas.save()
        canvas.clipPath(frontPath)
        canvas.drawBitmap(source, matrix, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
        val highlightPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = LinearGradient(
                front[0],
                top,
                front[2],
                top,
                intArrayOf(0x22FFFFFF, 0x00FFFFFF, 0x16000000),
                floatArrayOf(0f, 0.42f, 1f),
                Shader.TileMode.CLAMP,
            )
        }
        canvas.drawPath(frontPath, highlightPaint)
        canvas.restore()
        canvas.restore()
        return result
    }

    private fun FloatArray.toPath() = Path().also { path ->
        path.moveTo(this[0], this[1])
        path.lineTo(this[2], this[3])
        path.lineTo(this[4], this[5])
        path.lineTo(this[6], this[7])
        path.close()
    }
}
