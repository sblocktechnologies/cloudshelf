package com.sblock.cloudshelf.feature.notebooks

import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/** Coordinates and widths are stored in page-space millimetres, matching the server contract. */
data class InkPoint(val x: Float, val y: Float, val pressure: Float? = null)
data class InkStroke(
    val id: String = UUID.randomUUID().toString(),
    val tool: InkTool = InkTool.PEN,
    val color: String = "#18332A",
    val width: Float = 1.5f,
    val points: List<InkPoint>,
)
enum class InkTool(val wireName: String) { PEN("pen"), HIGHLIGHTER("highlighter"), ERASER("eraser") }
data class InkDocument(val strokes: List<InkStroke> = emptyList())

object InkJson {
    fun encode(document: InkDocument): String = JSONObject().apply {
        put("strokes", JSONArray().apply {
            document.strokes.forEach { stroke ->
                put(JSONObject().apply {
                    put("id", stroke.id)
                    put("tool", stroke.tool.wireName)
                    put("color", stroke.color)
                    put("width", stroke.width.toDouble())
                    put("points", JSONArray().apply {
                        stroke.points.forEach { point ->
                            put(JSONObject().apply {
                                put("x", point.x.toDouble())
                                put("y", point.y.toDouble())
                                point.pressure?.let { put("pressure", it.toDouble()) }
                            })
                        }
                    })
                })
            }
        })
    }.toString()

    fun decode(json: String): InkDocument {
        val root = JSONObject(json)
        val strokes = root.getJSONArray("strokes")
        return InkDocument(buildList {
            for (index in 0 until strokes.length()) {
                val stroke = strokes.getJSONObject(index)
                val points = stroke.getJSONArray("points")
                add(InkStroke(
                    id = stroke.getString("id"),
                    tool = InkTool.entries.firstOrNull { it.wireName == stroke.getString("tool") } ?: InkTool.PEN,
                    color = stroke.getString("color"),
                    width = stroke.getDouble("width").toFloat(),
                    points = buildList {
                        for (pointIndex in 0 until points.length()) {
                            val point = points.getJSONObject(pointIndex)
                            add(InkPoint(
                                point.getDouble("x").toFloat(),
                                point.getDouble("y").toFloat(),
                                if (point.has("pressure")) point.getDouble("pressure").toFloat() else null,
                            ))
                        }
                    },
                ))
            }
        })
    }
}

internal fun normalizeInkPoint(
    pixelX: Float,
    pixelY: Float,
    canvasWidth: Float,
    canvasHeight: Float,
    pageWidthMm: Float,
    pageHeightMm: Float,
    pressure: Float?,
): InkPoint = InkPoint(
    x = (pixelX / canvasWidth.coerceAtLeast(1f) * pageWidthMm).coerceIn(0f, pageWidthMm),
    y = (pixelY / canvasHeight.coerceAtLeast(1f) * pageHeightMm).coerceIn(0f, pageHeightMm),
    pressure = pressure?.takeIf { it.isFinite() }?.coerceIn(0f, 1f),
)

internal fun pageAspectRatio(widthMm: Float, heightMm: Float): Float =
    (widthMm / heightMm).takeIf { it.isFinite() && it > 0f } ?: (210f / 297f)

internal fun paperLinePositions(lengthMm: Float, spacingMm: Float): List<Float> {
    if (!lengthMm.isFinite() || !spacingMm.isFinite() || lengthMm <= 0f || spacingMm <= 0f) return emptyList()
    return generateSequence(spacingMm) { it + spacingMm }.takeWhile { it < lengthMm }.toList()
}
