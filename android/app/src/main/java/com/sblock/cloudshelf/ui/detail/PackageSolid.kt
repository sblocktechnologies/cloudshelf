package com.sblock.cloudshelf.ui.detail

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Picture
import android.graphics.RadialGradient
import android.graphics.Shader
import com.sblock.cloudshelf.core.model.MediaKind
import com.sblock.cloudshelf.ui.collection.GameSpineBrand
import com.sblock.cloudshelf.ui.collection.PhysicalPackageKind
import com.sblock.cloudshelf.ui.collection.PhysicalPackageSpec
import com.sblock.cloudshelf.ui.collection.isCarton
import com.sblock.cloudshelf.ui.collection.isJewelCase
import com.sblock.cloudshelf.ui.collection.isKeepCase
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.asin
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** Everything the faces of one package are drawn from. Equal content means cached faces are still good. */
internal data class PackageFaceContent(
    val spec: PhysicalPackageSpec,
    val cover: Bitmap?,
    val spine: Bitmap?,
    val back: Bitmap?,
    val materialColor: Int?,
    val title: String,
    val spineBrand: GameSpineBrand?,
    val spineSecondaryText: String?,
    val mediaKind: MediaKind,
)

/**
 * How a bound book differs from a plain box, in millimetres. Two cover boards hold a block of
 * pages. A hardback's boards are thick and stand proud of the pages on three sides, and its
 * spine is rounded. A paperback's cover is thin, flush with the pages, and its spine is nearly flat.
 * The round of the spine sits outside the declared width, so the covers keep their exact size.
 */
internal class BookShape(val board: Float, val overhang: Float, val bulge: Float)

/** Bound books, comics and bound notebooks are books. Every other package is a closed box. */
internal fun bookShape(spec: PhysicalPackageSpec): BookShape? {
    val depth = spec.record.depthMm
    val hardback = BookShape(
        board = min(2.4f, depth * .12f),
        overhang = min(3f, spec.record.heightMm * .016f),
        bulge = (depth * .15f).coerceIn(.8f, 3.6f),
    )
    val paperback = BookShape(board = min(.4f, depth * .05f), overhang = 0f, bulge = min(.9f, depth * .05f))
    return when (spec.kind) {
        PhysicalPackageKind.BOUND_BOOK -> hardback
        PhysicalPackageKind.NOTEBOOK_BOUND -> if (spec.bindingStyle == "casebound") hardback else paperback
        PhysicalPackageKind.COMIC_BOOK -> paperback
        else -> null
    }
}

/** How strongly a cover catches the light, from 0 (cloth, card) to about .3 (a clear plastic sleeve). */
private fun coverGloss(spec: PhysicalPackageSpec): Float = when {
    spec.kind.isKeepCase() || spec.kind.isJewelCase() -> .30f
    spec.kind == PhysicalPackageKind.NOTEBOOK_BOUND || spec.kind == PhysicalPackageKind.NOTEBOOK_SPIRAL -> .05f
    spec.kind.isCarton() -> .12f
    else -> .16f
}

// The light sits above and to the right of the viewer. Both vectors are unit length, in view space
// (x right, y down, z toward the viewer). Half is halfway between the light and the eye.
private const val LightX = .351f
private const val LightY = -.551f
private const val LightZ = .757f
private const val HalfX = .187f
private const val HalfY = -.294f
private const val HalfZ = .937f
private const val Ambient = .55f
private const val Diffuse = .50f
private const val CameraDistance = 3.4f
private const val SpineStrips = 8
private const val PageFore = 10
private const val PageTop = 11
private const val PageBase = 0xFFEDE5D2.toInt()
private const val KnuckleStrips = 8
private const val SleeveLift = .35f
private const val SleeveRim = 0x54FFFFFF
private const val ClearEdge = 0x60FFFFFF
private const val KnuckleColor = 0xFFD6E0E4.toInt()
private const val ShellFront = 30
private const val ShellSpine = 31
private const val ShellFore = 32
private const val ShellTop = 33
private const val ShellBottom = 34
private val TabsCd = floatArrayOf(.16f, .84f)
private val TabsPs = floatArrayOf(.14f, .5f, .86f)

/**
 * Draws one package as a lit solid seen in perspective. It is plain Canvas work: each flat face
 * is recorded once as a [Picture], then replayed through a perspective matrix on every frame.
 * A frame allocates nothing, so a drag stays smooth.
 *
 * The solid is convex pieces drawn back to front: a box is one piece; a book is two boards,
 * a page block and a spine. Faces that point away from the eye are skipped, so no two drawn
 * faces of one piece overlap and no depth sort is needed inside a piece.
 *
 * Lengths are millimetres until [project], which turns them into pixels. Not thread safe:
 * use one renderer per composition and call it on the main thread.
 */
internal class PackageSolidRenderer {
    private val matrix = Matrix()
    private val path = Path()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val source = FloatArray(8)
    private val target = FloatArray(8)
    private val point = FloatArray(2)
    private val pictures = HashMap<Int, Picture>()
    private var pictureContent: PackageFaceContent? = null
    private var pictureScale = 0f
    private var arcX = FloatArray(0)
    private var arcZ = FloatArray(0)
    private var arcDepth = 0f
    private var arcBulge = 0f

    private val highlight = LinearGradient(
        0f, 0f, 1f, .35f,
        intArrayOf(Color.TRANSPARENT, Color.TRANSPARENT, Color.WHITE, Color.TRANSPARENT, Color.TRANSPARENT),
        floatArrayOf(0f, .30f, .5f, .70f, 1f),
        Shader.TileMode.CLAMP,
    )
    private val softShadow = RadialGradient(
        .5f, .5f, .5f,
        intArrayOf(Color.BLACK, Color.argb(150, 0, 0, 0), Color.argb(40, 0, 0, 0), Color.TRANSPARENT),
        floatArrayOf(0f, .45f, .8f, 1f),
        Shader.TileMode.CLAMP,
    )

    private var floorLight: RadialGradient? = null
    private var floorLightColor = 0

    private var cosX = 1f
    private var sinX = 0f
    private var cosY = 1f
    private var sinY = 0f
    private var camera = 1f
    private var pixels = 1f
    private var centerX = 0f
    private var centerY = 0f
    private var eyeX = 0f
    private var eyeY = 0f
    private var eyeZ = 0f
    private var gloss = 0f
    private var viewX = 0f
    private var viewY = 0f
    private var viewZ = 0f
    private val outlinePath = Path()
    private val case = CaseOutline()

    /**
     * [floorColor] is a soft pool of light on the surface under the object, or 0 for none.
     * On a dark screen a shadow needs it to be seen at all.
     */
    fun draw(
        canvas: Canvas, width: Float, height: Float, content: PackageFaceContent,
        pitchDegrees: Float, yawDegrees: Float, floorColor: Int = 0,
    ) {
        val record = content.spec.record
        val w = record.widthMm
        val h = record.heightMm
        val d = record.depthMm
        val shape = bookShape(content.spec)
        val bulge = shape?.bulge ?: 0f

        // Fit the object at any turn: its widest reach from the centre, enlarged by perspective.
        camera = max(w, h) * CameraDistance
        val reach = max(w / 2f + bulge, hypot(w / 2f, d / 2f))
        val nearest = camera / (camera - reach)
        pixels = min(width * .86f / (2f * reach * nearest), height * .86f / (h * nearest))
        if (pixels <= 0f || !pixels.isFinite()) return
        centerX = width / 2f
        centerY = height * .47f
        val pitch = pitchDegrees / 180f * PI.toFloat()
        val yaw = normalizedPackageRotation(yawDegrees) / 180f * PI.toFloat()
        cosX = cos(pitch); sinX = sin(pitch); cosY = cos(yaw); sinY = sin(yaw)
        // The eye, turned back into the object's own space. Used to tell which faces look at it.
        eyeX = -camera * sinY
        eyeY = camera * cosY * sinX
        eyeZ = camera * cosY * cosX
        gloss = coverGloss(content.spec)

        if (pictureContent != content || abs(pictureScale - pixels) > pixels * .004f) {
            pictures.clear()
            pictureContent = content
            pictureScale = pixels
        }
        val edge = shade(configuredPackageColor(content.spec, content.materialColor), .5f)

        floor(canvas, w, h, floorColor)
        shadow(canvas, w, h, d, bulge)
        when {
            shape != null -> book(canvas, content, shape, w, h, d, edge)
            content.spec.kind.isKeepCase() -> keepCase(canvas, content, w, h, d)
            content.spec.kind.isJewelCase() -> jewelCase(canvas, content, w, h, d)
            else -> box(canvas, content, w, h, d, edge)
        }
    }

    /** A closed case, carton or sleeve: six faces, of which at most three face the eye. */
    private fun box(canvas: Canvas, content: PackageFaceContent, w: Float, h: Float, d: Float, edge: Int) {
        val hw = w / 2f
        val hh = h / 2f
        val hd = d / 2f
        face(canvas, -hw, -hh, -hd, w, 0f, 0f, 0f, 0f, d, 0f, -1f, 0f, facePicture(content, PackageFaceRole.TOP, w, d), 0, edge, 0f)
        face(canvas, -hw, hh, hd, w, 0f, 0f, 0f, 0f, -d, 0f, 1f, 0f, facePicture(content, PackageFaceRole.BOTTOM, w, d), 0, edge, 0f)
        face(canvas, hw, -hh, hd, 0f, 0f, -d, 0f, h, 0f, 1f, 0f, 0f, facePicture(content, PackageFaceRole.FORE_EDGE, d, h), 0, edge, gloss * .4f)
        face(canvas, -hw, -hh, -hd, 0f, 0f, d, 0f, h, 0f, -1f, 0f, 0f, facePicture(content, PackageFaceRole.SPINE, d, h), 0, edge, gloss * .6f)
        face(canvas, hw, -hh, -hd, -w, 0f, 0f, 0f, h, 0f, 0f, 0f, -1f, facePicture(content, PackageFaceRole.BACK, w, h), 0, edge, gloss)
        face(canvas, -hw, -hh, hd, w, 0f, 0f, 0f, h, 0f, 0f, 0f, 1f, facePicture(content, PackageFaceRole.FRONT, w, h), 0, edge, gloss)
    }

    /**
     * A plastic keep case (DVD, PS2, DS, movie). Seen from the front its outline has rounded
     * corners, rounder at the opening than at the hinge. Every edge is rounded too: the outline is
     * swept back through the depth in five bands (two for the round on each face, one flat wall).
     * The insert wraps the spine, so the spine drawing runs over its rounds as narrow strips, each
     * lit on its own. A clear sleeve stands a little proud of the front and back and carries the
     * gloss, so the light slides over the art instead of being painted into it.
     */
    private fun keepCase(canvas: Canvas, content: PackageFaceContent, w: Float, h: Float, d: Float) {
        val hw = w / 2f
        val hh = h / 2f
        val hd = d / 2f
        val round = min(2.2f, d * .16f)
        val spineCorner = round * 1.05f
        val foreCorner = max(round * 1.05f, min(w, h) * .034f)
        case.build(w, h, d, round, spineCorner, foreCorner)
        val plastic = shade(packageConstructionColor(content.spec.kind), .92f)
        val dark = shade(plastic, .6f)
        val plasticShine = gloss * .9f
        val count = case.count
        val inset = case.ringInset
        val ringZ = case.ringZ

        // The rounds and corners, in the case's own plastic.
        for (i in 0 until count) {
            val side = case.side[i]
            if (side == CaseOutline.SPINE) continue
            val j = if (i + 1 == count) 0 else i + 1
            for (band in 0 until CaseOutline.BANDS) {
                if (band == CaseOutline.WALL && side != CaseOutline.CORNER) continue
                val a = inset[band]
                val b = inset[band + 1]
                val c = case.bandCos[band]
                flat(
                    canvas,
                    case.x[i] - case.nx[i] * a, case.y[i] - case.ny[i] * a, ringZ[band],
                    case.x[j] - case.nx[j] * a, case.y[j] - case.ny[j] * a, ringZ[band],
                    case.x[j] - case.nx[j] * b, case.y[j] - case.ny[j] * b, ringZ[band + 1],
                    case.x[i] - case.nx[i] * b, case.y[i] - case.ny[i] * b, ringZ[band + 1],
                    case.sx[i] * c, case.sy[i] * c, case.bandSin[band],
                    plastic, plasticShine,
                )
            }
        }

        // The flat walls of the top, the opening and the bottom carry their own drawings.
        val px = pixels
        for (i in 0 until count) {
            val j = if (i + 1 == count) 0 else i + 1
            val back = ringZ[CaseOutline.WALL + 1]
            val front = ringZ[CaseOutline.WALL]
            when (case.side[i]) {
                CaseOutline.TOP -> face(
                    canvas, case.x[i], -hh, back, case.x[j] - case.x[i], 0f, 0f, 0f, 0f, front - back, 0f, -1f, 0f,
                    facePicture(content, PackageFaceRole.TOP, w, d), 0, dark, 0f,
                    sourceLeft = (case.x[i] + hw) * px, sourceRight = (case.x[j] + hw) * px,
                    sourceTop = (back + hd) * px, sourceBottom = (front + hd) * px,
                )
                CaseOutline.BOTTOM -> face(
                    canvas, case.x[j], hh, front, case.x[i] - case.x[j], 0f, 0f, 0f, 0f, back - front, 0f, 1f, 0f,
                    facePicture(content, PackageFaceRole.BOTTOM, w, d), 0, dark, 0f,
                    sourceLeft = (case.x[j] + hw) * px, sourceRight = (case.x[i] + hw) * px,
                    sourceTop = (hd - front) * px, sourceBottom = (hd - back) * px,
                )
                CaseOutline.FORE -> face(
                    canvas, hw, case.y[i], front, 0f, 0f, back - front, 0f, case.y[j] - case.y[i], 0f, 1f, 0f, 0f,
                    facePicture(content, PackageFaceRole.FORE_EDGE, d, h), 0, dark, gloss * .4f,
                    sourceLeft = (hd - front) * px, sourceRight = (hd - back) * px,
                    sourceTop = (case.y[i] + hh) * px, sourceBottom = (case.y[j] + hh) * px,
                )
                CaseOutline.SPINE -> spineWrap(canvas, content, i, j, w, h, d)
            }
        }

        // Front and back: the insert under the clear sleeve, which stands a little proud of it.
        if (eyeZ > hd) {
            outline(hd, inset[0])
            face(canvas, -hw, -hh, hd, w, 0f, 0f, 0f, h, 0f, 0f, 0f, 1f, facePicture(content, PackageFaceRole.FRONT, w, h), 0, dark, 0f, clip = outlinePath)
            outline(hd + SleeveLift, inset[0])
            face(canvas, -hw, -hh, hd + SleeveLift, w, 0f, 0f, 0f, h, 0f, 0f, 0f, 1f, null, 0, SleeveRim, gloss * 1.25f, clip = outlinePath, clear = true)
        } else if (eyeZ < -hd) {
            outline(-hd, inset[0])
            face(canvas, hw, -hh, -hd, -w, 0f, 0f, 0f, h, 0f, 0f, 0f, -1f, facePicture(content, PackageFaceRole.BACK, w, h), 0, dark, 0f, clip = outlinePath)
            outline(-hd - SleeveLift, inset[0])
            face(canvas, hw, -hh, -hd - SleeveLift, -w, 0f, 0f, 0f, h, 0f, 0f, 0f, -1f, null, 0, SleeveRim, gloss * 1.25f, clip = outlinePath, clear = true)
        }
    }

    /**
     * The spine of a keep case, from the back's round over the flat to the front's round. The
     * spine drawing is laid along that path as one strip per band, so it bends with the plastic.
     */
    private fun spineWrap(canvas: Canvas, content: PackageFaceContent, bottom: Int, top: Int, w: Float, h: Float, d: Float) {
        val picture = facePicture(content, PackageFaceRole.SPINE, d, h)
        val hw = w / 2f
        val hh = h / 2f
        val inset = case.ringInset
        val ringZ = case.ringZ
        val yTop = case.y[top]
        val yBottom = case.y[bottom]
        val total = case.wrapLength
        val spineWidth = d * pixels
        var along = 0f
        // From the back (the last band) to the front (the first), as the drawing runs.
        for (step in 0 until CaseOutline.BANDS) {
            val band = CaseOutline.BANDS - 1 - step
            val fromX = -hw + inset[band + 1]
            val fromZ = ringZ[band + 1]
            val length = case.bandLength[band]
            // Every strip but the last runs a little under the next one, so no gap can open between them.
            val lap = if (step < CaseOutline.BANDS - 1) 1.08f else 1f
            val dx = (inset[band] - inset[band + 1]) * lap
            val dz = (ringZ[band] - ringZ[band + 1]) * lap
            face(
                canvas, fromX, yTop, fromZ, dx, 0f, dz, 0f, yBottom - yTop, 0f,
                -case.bandCos[band], 0f, case.bandSin[band], picture, 0, 0, gloss * .6f,
                sourceLeft = spineWidth * along / total, sourceRight = spineWidth * (along + length * lap) / total,
                sourceTop = (yTop + hh) * pixels, sourceBottom = (yBottom + hh) * pixels, strip = true,
            )
            along += length
        }
    }

    /** Projects the case outline, inset by [inset], at depth [z] into [outlinePath]. */
    private fun outline(z: Float, inset: Float) {
        outlinePath.rewind()
        for (i in 0 until case.count) {
            project(case.x[i] - case.nx[i] * inset, case.y[i] - case.ny[i] * inset, z)
            if (i == 0) outlinePath.moveTo(point[0], point[1]) else outlinePath.lineTo(point[0], point[1])
        }
        outlinePath.close()
    }

    /** Projects a rectangle that lies in one plane, given by two opposite corners, into [outlinePath]. */
    private fun rectangle(x0: Float, y0: Float, z0: Float, x1: Float, y1: Float, z1: Float) {
        outlinePath.rewind()
        project(x0, y0, z0); outlinePath.moveTo(point[0], point[1])
        if (x0 == x1) {
            project(x0, y0, z1); outlinePath.lineTo(point[0], point[1])
            project(x0, y1, z1); outlinePath.lineTo(point[0], point[1])
            project(x0, y1, z0); outlinePath.lineTo(point[0], point[1])
        } else if (y0 == y1) {
            project(x1, y0, z0); outlinePath.lineTo(point[0], point[1])
            project(x1, y0, z1); outlinePath.lineTo(point[0], point[1])
            project(x0, y0, z1); outlinePath.lineTo(point[0], point[1])
        } else {
            project(x1, y0, z0); outlinePath.lineTo(point[0], point[1])
            project(x1, y1, z0); outlinePath.lineTo(point[0], point[1])
            project(x0, y1, z0); outlinePath.lineTo(point[0], point[1])
        }
        outlinePath.close()
    }

    /**
     * A CD jewel case (and a PlayStation one). It is clear plastic with thin, hard edges. Inside
     * it, and drawn first, are the tray and the paper: the booklet under the lid, the back insert
     * behind the tray, and the insert's spine strips at both ends. Then the clear shell goes over
     * them, faintly tinted, with a line of light along each edge and the lid's details: the hinge
     * rib, the tabs that hold the booklet, and the seam where the lid meets the base. Two hinge
     * knuckles stand at the top and bottom of the hinge.
     */
    private fun jewelCase(canvas: Canvas, content: PackageFaceContent, w: Float, h: Float, d: Float) {
        val hw = w / 2f
        val hh = h / 2f
        val hd = d / 2f
        val wall = min(.8f, d * .08f)
        val lid = min(1.6f, d * .16f)
        val base = min(1.2f, d * .12f)
        val left = -hw + wall
        val right = hw - wall
        val top = -hh + wall
        val bottom = hh - wall
        val back = -hd + base
        val front = hd - lid
        val tray = shade(packageConstructionColor(content.spec.kind), .55f)
        // From behind and away from the hinge, the knuckles are hidden by what is inside.
        val knucklesBehind = eyeZ < 0f && eyeX > -hw
        if (knucklesBehind) knuckles(canvas, w, h, d, lid)

        rectangle(left, top, front, right, bottom, front)
        face(canvas, -hw, -hh, front, w, 0f, 0f, 0f, h, 0f, 0f, 0f, 1f, facePicture(content, PackageFaceRole.FRONT, w, h), 0, tray, 0f, clip = outlinePath)
        rectangle(left, top, back, right, bottom, back)
        face(canvas, hw, -hh, back, -w, 0f, 0f, 0f, h, 0f, 0f, 0f, -1f, facePicture(content, PackageFaceRole.BACK, w, h), 0, tray, 0f, clip = outlinePath)
        // The back insert folds round both ends of the tray, so its spine shows at each end.
        rectangle(left, top, back, left, bottom, front)
        face(canvas, left, -hh, -hd, 0f, 0f, d, 0f, h, 0f, -1f, 0f, 0f, facePicture(content, PackageFaceRole.SPINE, d, h), 0, tray, 0f, clip = outlinePath)
        rectangle(right, top, back, right, bottom, front)
        face(canvas, right, -hh, hd, 0f, 0f, -d, 0f, h, 0f, 1f, 0f, 0f, facePicture(content, PackageFaceRole.SPINE, d, h), 0, tray, 0f, clip = outlinePath)
        rectangle(left, top, back, right, top, front)
        face(canvas, -hw, top, -hd, w, 0f, 0f, 0f, 0f, d, 0f, -1f, 0f, facePicture(content, PackageFaceRole.TOP, w, d), 0, tray, 0f, clip = outlinePath)
        rectangle(left, bottom, back, right, bottom, front)
        face(canvas, -hw, bottom, hd, w, 0f, 0f, 0f, 0f, -d, 0f, 1f, 0f, facePicture(content, PackageFaceRole.BOTTOM, w, d), 0, tray, 0f, clip = outlinePath)

        // The clear shell.
        face(canvas, -hw, -hh, hd, w, 0f, 0f, 0f, h, 0f, 0f, 0f, 1f, shellPicture(content, ShellFront, w, h, lid), 0, ClearEdge, gloss * 1.3f, clear = true)
        face(canvas, hw, -hh, -hd, -w, 0f, 0f, 0f, h, 0f, 0f, 0f, -1f, null, 0, ClearEdge, gloss, clear = true)
        face(canvas, -hw, -hh, -hd, 0f, 0f, d, 0f, h, 0f, -1f, 0f, 0f, shellPicture(content, ShellSpine, d, h, lid), 0, ClearEdge, gloss * .5f, clear = true)
        face(canvas, hw, -hh, hd, 0f, 0f, -d, 0f, h, 0f, 1f, 0f, 0f, shellPicture(content, ShellFore, d, h, lid), 0, ClearEdge, gloss * .5f, clear = true)
        face(canvas, -hw, -hh, -hd, w, 0f, 0f, 0f, 0f, d, 0f, -1f, 0f, shellPicture(content, ShellTop, w, d, lid), 0, ClearEdge, gloss * .5f, clear = true)
        face(canvas, -hw, hh, hd, w, 0f, 0f, 0f, 0f, -d, 0f, 1f, 0f, shellPicture(content, ShellBottom, w, d, lid), 0, ClearEdge, gloss * .5f, clear = true)
        if (!knucklesBehind) knuckles(canvas, w, h, d, lid)
    }

    /**
     * The lid's two hinge knuckles: short clear cylinders along the hinge edge, at the top and the
     * bottom. Each is a few lit strips around its axis; those turned away are skipped.
     */
    private fun knuckles(canvas: Canvas, w: Float, h: Float, d: Float, lid: Float) {
        val radius = min(lid * 1.3f, 2.2f)
        val length = h * .085f
        val axisX = -w / 2f + radius
        val axisZ = d / 2f - radius
        val hh = h / 2f
        for (end in 0..1) {
            val y0 = if (end == 0) -hh else hh - length
            for (index in 0 until KnuckleStrips) {
                val a0 = 2f * PI.toFloat() * index / KnuckleStrips
                val a1 = 2f * PI.toFloat() * (index + 1) / KnuckleStrips
                val mid = (a0 + a1) / 2f
                val x0 = axisX + radius * cos(a0)
                val z0 = axisZ + radius * sin(a0)
                val x1 = axisX + radius * cos(a1)
                val z1 = axisZ + radius * sin(a1)
                flat(
                    canvas, x0, y0, z0, x1, y0, z1, x1, y0 + length, z1, x0, y0 + length, z0,
                    cos(mid), 0f, sin(mid), KnuckleColor, gloss * 2f, alpha = 190,
                )
            }
        }
    }

    /**
     * The details moulded into a jewel case's clear shell, recorded once like a face: on the lid,
     * the hinge bar, the rib where the booklet starts and the tabs that hold it; on the sides, the
     * seam where the lid's rim meets the base. Transparent everywhere else.
     */
    private fun shellPicture(content: PackageFaceContent, key: Int, widthMm: Float, heightMm: Float, lid: Float): Picture = pictures.getOrPut(key) {
        val px = pixels
        val width = widthMm * px
        val height = heightMm * px
        Picture().also { picture ->
            val canvas = picture.beginRecording(ceil(width).toInt().coerceAtLeast(1), ceil(height).toInt().coerceAtLeast(1))
            val brush = Paint(Paint.ANTI_ALIAS_FLAG)
            brush.style = Paint.Style.STROKE
            val depth = content.spec.record.depthMm
            // The lid's rim reaches back over the base on three sides.
            val rim = min(4.6f, depth * .44f) * px
            when (key) {
                ShellFront -> {
                    val compactDisc = content.spec.kind == PhysicalPackageKind.CD_JEWEL_CASE
                    val hinge = width * .035f
                    val rib = width * content.spec.frontArtworkInset
                    brush.style = Paint.Style.FILL
                    brush.color = Color.argb(26, 255, 255, 255)
                    canvas.drawRect(0f, 0f, hinge, height, brush)
                    brush.style = Paint.Style.STROKE
                    brush.strokeWidth = max(1f, .28f * px)
                    brush.color = Color.argb(80, 20, 30, 34)
                    canvas.drawLine(hinge, 0f, hinge, height, brush)
                    brush.color = Color.argb(120, 18, 26, 30)
                    brush.strokeWidth = max(1f, .4f * px)
                    canvas.drawLine(rib, height * .012f, rib, height * .988f, brush)
                    brush.color = Color.argb(120, 255, 255, 255)
                    brush.strokeWidth = max(1f, .22f * px)
                    canvas.drawLine(rib + .45f * px, height * .012f, rib + .45f * px, height * .988f, brush)
                    brush.color = Color.argb(150, 235, 245, 245)
                    brush.strokeWidth = max(1f, .5f * px)
                    val tabs = if (compactDisc) TabsCd else TabsPs
                    for (tab in tabs) canvas.drawLine(hinge + .6f * px, height * tab, rib - .4f * px, height * tab, brush)
                    brush.color = Color.argb(60, 255, 255, 255)
                    brush.strokeWidth = max(1f, .18f * px)
                    val inner = .9f * px
                    canvas.drawRect(inner, inner, width - inner, height - inner, brush)
                }
                ShellSpine -> {
                    brush.strokeWidth = max(1f, .25f * px)
                    brush.color = Color.argb(70, 255, 255, 255)
                    canvas.drawLine(width - lid * px, 0f, width - lid * px, height, brush)
                }
                ShellFore -> seam(canvas, brush, rim, 0f, rim, height)
                ShellTop -> seam(canvas, brush, 0f, height - rim, width, height - rim)
                ShellBottom -> seam(canvas, brush, 0f, rim, width, rim)
            }
            picture.endRecording()
        }
    }

    private fun seam(canvas: Canvas, brush: Paint, x0: Float, y0: Float, x1: Float, y1: Float) {
        brush.strokeWidth = max(1f, .3f * pixels)
        brush.color = Color.argb(90, 10, 16, 18)
        canvas.drawLine(x0, y0, x1, y1, brush)
        brush.strokeWidth = max(1f, .18f * pixels)
        brush.color = Color.argb(110, 255, 255, 255)
        val shift = .35f * pixels
        if (x0 == x1) canvas.drawLine(x0 + shift, y0, x1 + shift, y1, brush) else canvas.drawLine(x0, y0 + shift, x1, y1 + shift, brush)
    }

    /**
     * A bound book. The boards and the page block are stacked along the depth, so the piece
     * farthest from the eye along that axis is drawn first. The spine lies wholly to one side
     * of them: it goes first when the eye is on the cover side of that edge and last otherwise.
     */
    private fun book(canvas: Canvas, content: PackageFaceContent, shape: BookShape, w: Float, h: Float, d: Float, edge: Int) {
        val hw = w / 2f
        val hd = d / 2f
        val spineNearest = eyeX < -hw
        if (!spineNearest) spine(canvas, content, shape, w, h, d, edge)
        val backDistance = abs(-hd + shape.board / 2f - eyeZ)
        val pagesDistance = abs(eyeZ)
        val frontDistance = abs(hd - shape.board / 2f - eyeZ)
        var drawn = 0
        repeat(3) {
            var next = -1
            var farthest = -1f
            if (drawn and 1 == 0 && backDistance > farthest) { next = 0; farthest = backDistance }
            if (drawn and 2 == 0 && pagesDistance > farthest) { next = 1; farthest = pagesDistance }
            if (drawn and 4 == 0 && frontDistance > farthest) { next = 2; farthest = frontDistance }
            when (next) {
                0 -> board(canvas, content, shape, w, h, d, edge, front = false)
                1 -> pages(canvas, shape, w, h, d)
                2 -> board(canvas, content, shape, w, h, d, edge, front = true)
            }
            drawn = drawn or (1 shl next)
        }
        if (spineNearest) spine(canvas, content, shape, w, h, d, edge)
    }

    private fun board(canvas: Canvas, content: PackageFaceContent, shape: BookShape, w: Float, h: Float, d: Float, edge: Int, front: Boolean) {
        val hw = w / 2f
        val hh = h / 2f
        val hd = d / 2f
        val t = shape.board
        val rim = shade(content.materialColor ?: configuredPackageColor(content.spec, null), .72f)
        val lining = shade(PageBase, .74f)
        if (front) {
            val inner = hd - t
            if (shape.overhang > 0f) face(canvas, hw, -hh, inner, -w, 0f, 0f, 0f, h, 0f, 0f, 0f, -1f, null, lining, lining, 0f)
            face(canvas, -hw, -hh, inner, w, 0f, 0f, 0f, 0f, t, 0f, -1f, 0f, null, rim, rim, 0f)
            face(canvas, -hw, hh, hd, w, 0f, 0f, 0f, 0f, -t, 0f, 1f, 0f, null, rim, rim, 0f)
            face(canvas, hw, -hh, hd, 0f, 0f, -t, 0f, h, 0f, 1f, 0f, 0f, null, rim, rim, 0f)
            face(canvas, -hw, -hh, hd, w, 0f, 0f, 0f, h, 0f, 0f, 0f, 1f, facePicture(content, PackageFaceRole.FRONT, w, h), 0, edge, gloss)
        } else {
            val inner = -hd + t
            if (shape.overhang > 0f) face(canvas, -hw, -hh, inner, w, 0f, 0f, 0f, h, 0f, 0f, 0f, 1f, null, lining, lining, 0f)
            face(canvas, -hw, -hh, -hd, w, 0f, 0f, 0f, 0f, t, 0f, -1f, 0f, null, rim, rim, 0f)
            face(canvas, -hw, hh, inner, w, 0f, 0f, 0f, 0f, -t, 0f, 1f, 0f, null, rim, rim, 0f)
            face(canvas, hw, -hh, inner, 0f, 0f, -t, 0f, h, 0f, 1f, 0f, 0f, null, rim, rim, 0f)
            face(canvas, hw, -hh, -hd, -w, 0f, 0f, 0f, h, 0f, 0f, 0f, -1f, facePicture(content, PackageFaceRole.BACK, w, h), 0, edge, gloss)
        }
    }

    /** The paper between the boards. Only its three cut edges can be seen. */
    private fun pages(canvas: Canvas, shape: BookShape, w: Float, h: Float, d: Float) {
        val hw = w / 2f
        val hh = h / 2f
        val o = shape.overhang
        val thickness = d - 2f * shape.board
        if (thickness <= 0f) return
        val half = thickness / 2f
        val under = shade(PageBase, .7f)
        face(canvas, -hw, -hh + o, -half, w - o, 0f, 0f, 0f, 0f, thickness, 0f, -1f, 0f, pagePicture(PageTop, w - o, thickness), 0, under, 0f)
        face(canvas, -hw, hh - o, half, w - o, 0f, 0f, 0f, 0f, -thickness, 0f, 1f, 0f, pagePicture(PageTop, w - o, thickness), 0, under, 0f)
        face(canvas, hw - o, -hh + o, half, 0f, 0f, -thickness, 0f, h - 2f * o, 0f, 1f, 0f, 0f, pagePicture(PageFore, thickness, h - 2f * o), 0, under, 0f)
    }

    /**
     * The spine, as narrow strips along an arc from the back cover's edge to the front cover's.
     * Each strip shows its slice of the spine artwork and takes its own light, which is what
     * makes the round read as a round.
     */
    private fun spine(canvas: Canvas, content: PackageFaceContent, shape: BookShape, w: Float, h: Float, d: Float, edge: Int) {
        val hw = w / 2f
        val hh = h / 2f
        val hd = d / 2f
        val picture = facePicture(content, PackageFaceRole.SPINE, d, h)
        if (shape.bulge < .15f) {
            face(canvas, -hw, -hh, -hd, 0f, 0f, d, 0f, h, 0f, -1f, 0f, 0f, picture, 0, edge, gloss * .6f)
            return
        }
        arc(d, shape.bulge)
        // The ends of the round, seen from above or below.
        val cap = shade(edge, .7f)
        if (eyeY < -hh) spineEnd(canvas, -hw, -hh, cap) else if (eyeY > hh) spineEnd(canvas, -hw, hh, cap)
        val spineWidth = d * pixels
        for (index in 0 until SpineStrips) {
            val x0 = -hw + arcX[index]
            val z0 = arcZ[index]
            // Every strip but the last runs a little under the next one, so no gap can open between them.
            val lap = if (index < SpineStrips - 1) 1.08f else 1f
            val dx = (arcX[index + 1] - arcX[index]) * lap
            val dz = (arcZ[index + 1] - arcZ[index]) * lap
            val length = hypot(dx, dz)
            // Outward is the strip's direction turned a quarter toward the spine side.
            face(
                canvas, x0, -hh, z0, dx, 0f, dz, 0f, h, 0f, -dz / length, 0f, dx / length, picture, 0, edge, gloss * .6f,
                sourceLeft = spineWidth * index / SpineStrips, sourceRight = spineWidth * (index + lap) / SpineStrips, strip = true,
            )
        }
    }

    private fun spineEnd(canvas: Canvas, chordX: Float, y: Float, color: Int) {
        path.rewind()
        for (index in 0..SpineStrips) {
            project(chordX + arcX[index], y, arcZ[index])
            if (index == 0) path.moveTo(point[0], point[1]) else path.lineTo(point[0], point[1])
        }
        path.close()
        paint.shader = null
        paint.style = Paint.Style.FILL_AND_STROKE
        paint.strokeWidth = 1f
        paint.color = color
        canvas.drawPath(path, paint)
    }

    /** Points along the spine's round, as offsets from the hinge line: x outward (negative), z across the depth. */
    private fun arc(depth: Float, bulge: Float) {
        if (arcX.size == SpineStrips + 1 && arcDepth == depth && arcBulge == bulge) return
        arcX = FloatArray(SpineStrips + 1)
        arcZ = FloatArray(SpineStrips + 1)
        arcDepth = depth
        arcBulge = bulge
        val half = depth / 2f
        val radius = (half * half + bulge * bulge) / (2f * bulge)
        val sweep = asin((half / radius).coerceIn(-1f, 1f))
        for (index in 0..SpineStrips) {
            val angle = -sweep + 2f * sweep * index / SpineStrips
            arcX[index] = -(radius * cos(angle) - radius * cos(sweep))
            arcZ[index] = radius * sin(angle)
        }
    }

    /**
     * One flat, four-cornered face. It starts at the corner (x, y, z); U runs along its top edge
     * and V down its side; N points out of the solid. A face turned away from the eye is skipped.
     * The face shows [picture] (or a flat [color]), then takes the light for the way it is turned.
     */
    private fun face(
        canvas: Canvas,
        x: Float, y: Float, z: Float,
        ux: Float, uy: Float, uz: Float,
        vx: Float, vy: Float, vz: Float,
        nx: Float, ny: Float, nz: Float,
        picture: Picture?, color: Int, under: Int, shine: Float,
        sourceLeft: Float = 0f, sourceRight: Float = -1f, strip: Boolean = false,
        sourceTop: Float = 0f, sourceBottom: Float = -1f,
        clip: Path? = null, clear: Boolean = false,
    ) {
        if (!quad(x, y, z, x + ux, y + uy, z + uz, x + ux + vx, y + uy + vy, z + uz + vz, x + vx, y + vy, z + vz, nx, ny, nz)) return
        val top = sourceTop
        val bottom = if (sourceBottom < 0f) sqrt(vx * vx + vy * vy + vz * vz) * pixels else sourceBottom
        val left = sourceLeft
        val right = if (sourceRight < 0f) sqrt(ux * ux + uy * uy + uz * uz) * pixels else sourceRight
        source[0] = left; source[1] = top
        source[2] = right; source[3] = top
        source[4] = right; source[5] = bottom
        source[6] = left; source[7] = bottom
        if (!matrix.setPolyToPoly(source, 0, target, 0, 4)) return
        val outline = clip ?: path

        // A hairline of the face's own dark tone under its outline. Where two faces meet, the
        // soft edges of both would otherwise let the background show through as a thin seam.
        // A strip of the spine's round skips it: its neighbours already lie under its edges.
        // Clear plastic draws its edge as a thin line of light instead.
        paint.shader = null
        if (!strip) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = if (clear) 1f else 1.3f
            paint.color = under
            canvas.drawPath(outline, paint)
        }

        val checkpoint = canvas.save()
        canvas.clipPath(outline)
        canvas.concat(matrix)
        paint.style = Paint.Style.FILL
        if (picture != null) canvas.drawPicture(picture) else if (!clear) {
            paint.color = color
            canvas.drawRect(left, top, right, bottom, paint)
        }

        val brightness = light(nx, ny, nz)
        if (clear) {
            // Clear plastic tints what lies behind it a little, more where it faces the light.
            paint.color = Color.argb((10f + 26f * (brightness - Ambient)).toInt().coerceIn(0, 255), 255, 255, 255)
            canvas.drawRect(left, top, right, bottom, paint)
        } else if (brightness < 1f) {
            paint.color = Color.argb(((1f - brightness) * 255f).toInt().coerceIn(0, 255), 0, 0, 0)
            canvas.drawRect(left, top, right, bottom, paint)
        } else if (brightness > 1f) {
            paint.color = Color.argb(((brightness - 1f) * 150f).toInt().coerceIn(0, 255), 255, 255, 255)
            canvas.drawRect(left, top, right, bottom, paint)
        }
        if (shine > 0f) {
            val offX = viewX - HalfX
            val offY = viewY - HalfY
            if (strip) {
                // A narrow strip is lit as a whole: bright when it mirrors the light into the eye.
                val mirror = (viewX * HalfX + viewY * HalfY + viewZ * HalfZ - .93f) / .07f
                if (mirror > 0f) {
                    paint.color = Color.argb((shine * mirror * mirror * 255f).toInt().coerceIn(0, 255), 255, 255, 255)
                    canvas.drawRect(left, top, right, bottom, paint)
                }
            } else {
                // A soft band of light that crosses the face as it turns and fades as it turns away.
                val fade = 1f - (offX * offX + offY * offY) / .5f
                if (fade > 0f) {
                    canvas.translate(left, top)
                    canvas.scale(right - left, bottom - top)
                    canvas.translate(-offX * 1.5f - offY * .5f, 0f)
                    paint.color = Color.WHITE
                    paint.alpha = (shine * fade * 255f).toInt().coerceIn(0, 255)
                    paint.shader = highlight
                    canvas.drawRect(-3f, -1f, 4f, 2f, paint)
                    paint.shader = null
                }
            }
        }
        canvas.restoreToCount(checkpoint)
    }

    /**
     * Projects a four-cornered face into [target] and [path]. False when it faces away from the
     * eye, which is all the hiding a convex piece needs.
     */
    private fun quad(
        ax: Float, ay: Float, az: Float,
        bx: Float, by: Float, bz: Float,
        cx: Float, cy: Float, cz: Float,
        dx: Float, dy: Float, dz: Float,
        nx: Float, ny: Float, nz: Float,
    ): Boolean {
        val middleX = (ax + bx + cx + dx) / 4f
        val middleY = (ay + by + cy + dy) / 4f
        val middleZ = (az + bz + cz + dz) / 4f
        if (nx * (eyeX - middleX) + ny * (eyeY - middleY) + nz * (eyeZ - middleZ) <= 0f) return false
        project(ax, ay, az); target[0] = point[0]; target[1] = point[1]
        project(bx, by, bz); target[2] = point[0]; target[3] = point[1]
        project(cx, cy, cz); target[4] = point[0]; target[5] = point[1]
        project(dx, dy, dz); target[6] = point[0]; target[7] = point[1]
        path.rewind()
        path.moveTo(target[0], target[1])
        path.lineTo(target[2], target[3])
        path.lineTo(target[4], target[5])
        path.lineTo(target[6], target[7])
        path.close()
        return true
    }

    /**
     * How brightly a face turned along (nx, ny, nz) is lit, from [Ambient] up. It also leaves the
     * face's direction as the eye sees it in [viewX], [viewY] and [viewZ], for the shine.
     */
    private fun light(nx: Float, ny: Float, nz: Float): Float {
        viewY = ny * cosX - nz * sinX
        val turnedZ = ny * sinX + nz * cosX
        viewX = nx * cosY + turnedZ * sinY
        viewZ = -nx * sinY + turnedZ * cosY
        // Light wraps a little past the edge, so a face turned side-on dims instead of going black.
        val facing = ((viewX * LightX + viewY * LightY + viewZ * LightZ + .25f) / 1.25f).coerceAtLeast(0f)
        return Ambient + Diffuse * facing
    }

    /**
     * A small face of one plain colour, lit, drawn as a single path: the rounded edges and
     * corners of a case, a hinge knuckle. [shine] adds a glint when it mirrors the light into the
     * eye. Opaque faces are stroked as well as filled so neighbours close over their seams.
     */
    private fun flat(
        canvas: Canvas,
        ax: Float, ay: Float, az: Float,
        bx: Float, by: Float, bz: Float,
        cx: Float, cy: Float, cz: Float,
        dx: Float, dy: Float, dz: Float,
        nx: Float, ny: Float, nz: Float,
        color: Int, shine: Float, alpha: Int = 255,
    ) {
        if (!quad(ax, ay, az, bx, by, bz, cx, cy, cz, dx, dy, dz, nx, ny, nz)) return
        val brightness = light(nx, ny, nz)
        var red = Color.red(color).toFloat()
        var green = Color.green(color).toFloat()
        var blue = Color.blue(color).toFloat()
        if (brightness < 1f) {
            red *= brightness; green *= brightness; blue *= brightness
        } else {
            val lift = (brightness - 1f) * .59f
            red += (255f - red) * lift; green += (255f - green) * lift; blue += (255f - blue) * lift
        }
        // A wider glint than a cover's: a narrow round catches the light over a range of turns.
        val mirror = (viewX * HalfX + viewY * HalfY + viewZ * HalfZ - .8f) / .2f
        var a = alpha.toFloat()
        if (shine > 0f && mirror > 0f) {
            val glint = shine * mirror * mirror
            red += (255f - red) * glint; green += (255f - green) * glint; blue += (255f - blue) * glint
            a += (255f - a) * glint
        }
        paint.shader = null
        paint.style = if (alpha >= 255) Paint.Style.FILL_AND_STROKE else Paint.Style.FILL
        paint.strokeWidth = 1f
        paint.color = Color.argb(a.toInt().coerceIn(0, 255), red.toInt().coerceIn(0, 255), green.toInt().coerceIn(0, 255), blue.toInt().coerceIn(0, 255))
        canvas.drawPath(path, paint)
    }

    /**
     * The shadow on the surface the object stands on: a tight dark patch where it touches and
     * a wide soft one around it, pushed away from the light. Both lie on the floor under the
     * object and turn with it. Seen from below there is no floor, so no shadow.
     */
    private fun shadow(canvas: Canvas, w: Float, h: Float, d: Float, bulge: Float) {
        val floor = h / 2f
        val above = ((floor - eyeY) / (h * .5f)).coerceIn(0f, 1f)
        if (above <= 0f) return
        // The light comes from the right and the front, so the shadow leans left and back.
        // That lean is fixed for the viewer, so turn it into the object's own space.
        val lean = max(w, d) * .05f
        val leanX = -lean * cosY + lean * .6f * sinY
        val leanZ = -lean * sinY - lean * .6f * cosY
        val left = -w / 2f - bulge
        patch(canvas, left + leanX * 2f - w * .10f, floor, -d / 2f + leanZ * 2f - d * .5f - 5f, w + bulge + w * .20f, d * 2f + 10f, (above * 105f).toInt())
        patch(canvas, left + leanX * .4f - 2f, floor, -d / 2f + leanZ * .4f - 2.5f, w + bulge + 4f, d + 5f, (above * 150f).toInt())
    }

    private fun floor(canvas: Canvas, w: Float, h: Float, color: Int) {
        if (color == 0 || eyeY >= h / 2f) return
        if (floorLight == null || floorLightColor != color) {
            floorLightColor = color
            floorLight = RadialGradient(
                .5f, .5f, .5f,
                intArrayOf(color, Color.argb(Color.alpha(color) * 6 / 10, Color.red(color), Color.green(color), Color.blue(color)), color and 0x00FFFFFF),
                floatArrayOf(0f, .5f, 1f),
                Shader.TileMode.CLAMP,
            )
        }
        val radius = max(w, h) * .68f
        patch(canvas, -radius, h / 2f, -radius, radius * 2f, radius * 2f, 255, floorLight)
    }

    private fun patch(canvas: Canvas, x: Float, y: Float, z: Float, width: Float, depth: Float, alpha: Int, shader: Shader? = softShadow) {
        project(x, y, z); target[0] = point[0]; target[1] = point[1]
        project(x + width, y, z); target[2] = point[0]; target[3] = point[1]
        project(x + width, y, z + depth); target[4] = point[0]; target[5] = point[1]
        project(x, y, z + depth); target[6] = point[0]; target[7] = point[1]
        source[0] = 0f; source[1] = 0f; source[2] = 1f; source[3] = 0f
        source[4] = 1f; source[5] = 1f; source[6] = 0f; source[7] = 1f
        if (!matrix.setPolyToPoly(source, 0, target, 0, 4)) return
        val checkpoint = canvas.save()
        canvas.concat(matrix)
        paint.style = Paint.Style.FILL
        paint.color = Color.BLACK
        paint.alpha = alpha.coerceIn(0, 255)
        paint.shader = shader
        canvas.drawRect(0f, 0f, 1f, 1f, paint)
        paint.shader = null
        canvas.restoreToCount(checkpoint)
    }

    /** Turns a point of the object by the tilt, then the turn, and sets [point] to where it lands on screen. */
    private fun project(x: Float, y: Float, z: Float) {
        val tiltedY = y * cosX - z * sinX
        val tiltedZ = y * sinX + z * cosX
        val turnedX = x * cosY + tiltedZ * sinY
        val turnedZ = -x * sinY + tiltedZ * cosY
        val size = camera / (camera - turnedZ) * pixels
        point[0] = centerX + turnedX * size
        point[1] = centerY + tiltedY * size
    }

    /** A cover, spine or side as the shelf draws it, recorded once at this size. */
    private fun facePicture(content: PackageFaceContent, role: PackageFaceRole, widthMm: Float, heightMm: Float): Picture =
        pictures.getOrPut(role.ordinal) {
            val width = widthMm * pixels
            val height = heightMm * pixels
            Picture().also { picture ->
                val canvas = picture.beginRecording(ceil(width).toInt().coerceAtLeast(1), ceil(height).toInt().coerceAtLeast(1))
                drawFace(canvas, flatPackageFace(role, 0f, 0f, width, height), content)
                picture.endRecording()
            }
        }

    /**
     * The cut edge of the page block. The sheets show as fine lines along the edge, uneven the
     * way real paper is. It is darker where the boards shade it and, on the top and bottom,
     * where the pages run into the binding.
     */
    private fun pagePicture(key: Int, widthMm: Float, heightMm: Float): Picture = pictures.getOrPut(key) {
        val width = widthMm * pixels
        val height = heightMm * pixels
        // Sheets are stacked across the fore-edge's width, and down the top edge's height.
        val stackedAcross = key == PageFore
        val stack = if (stackedAcross) width else height
        Picture().also { picture ->
            val canvas = picture.beginRecording(ceil(width).toInt().coerceAtLeast(1), ceil(height).toInt().coerceAtLeast(1))
            val brush = Paint(Paint.ANTI_ALIAS_FLAG)
            brush.shader = LinearGradient(
                0f, 0f, if (stackedAcross) width else 0f, if (stackedAcross) 0f else height,
                intArrayOf(shade(PageBase, .80f), PageBase, shade(PageBase, .96f), shade(PageBase, .78f)),
                floatArrayOf(0f, .22f, .7f, 1f), Shader.TileMode.CLAMP,
            )
            canvas.drawRect(0f, 0f, width, height, brush)
            brush.shader = null
            brush.style = Paint.Style.STROKE
            val lines = (stack / 2.4f).toInt().coerceIn(3, 90)
            for (line in 1 until lines) {
                // A fixed scatter: the same book always shows the same sheets.
                val noise = ((line * 73 + 11) * 2654435761L ushr 8 and 0xff).toInt()
                val position = stack * line / lines + (noise - 128) / 128f * .35f
                brush.strokeWidth = if (noise > 200) 1.1f else .7f
                brush.color = Color.argb(22 + noise / 5, 96, 78, 52)
                if (stackedAcross) canvas.drawLine(position, 0f, position, height, brush) else canvas.drawLine(0f, position, width, position, brush)
            }
            brush.style = Paint.Style.FILL
            if (!stackedAcross) {
                brush.shader = LinearGradient(0f, 0f, width * .16f, 0f, Color.argb(120, 40, 28, 16), Color.TRANSPARENT, Shader.TileMode.CLAMP)
                canvas.drawRect(0f, 0f, width * .16f, height, brush)
            }
        }
    }
}

/**
 * A keep case's outline seen from the front, in millimetres about its centre, and how its
 * rounded edges sweep back through the depth. Corners are arcs of a few points; the spine side is
 * the left. Built once per size; a frame only reads it.
 */
internal class CaseOutline {
    var count = 0
        private set
    val x = FloatArray(MaxPoints)
    val y = FloatArray(MaxPoints)
    /** Each point's outward direction in the plane of the front. */
    val nx = FloatArray(MaxPoints)
    val ny = FloatArray(MaxPoints)
    /** The outward direction of the segment from point i to the next. */
    val sx = FloatArray(MaxPoints)
    val sy = FloatArray(MaxPoints)
    /** What the segment from point i to the next is: a corner, or one of the four straight sides. */
    val side = IntArray(MaxPoints)
    /** Six rings from the front face round to the wall and on to the back face. */
    val ringInset = FloatArray(BANDS + 1)
    val ringZ = FloatArray(BANDS + 1)
    /** The five bands between the rings: how each one leans, and how long it is across. */
    val bandCos = FloatArray(BANDS)
    val bandSin = FloatArray(BANDS)
    val bandLength = FloatArray(BANDS)
    var wrapLength = 0f
        private set
    private var key = FloatArray(6)

    fun build(w: Float, h: Float, d: Float, round: Float, spineCorner: Float, foreCorner: Float) {
        if (count > 0 && key[0] == w && key[1] == h && key[2] == d && key[3] == round && key[4] == spineCorner && key[5] == foreCorner) return
        key = floatArrayOf(w, h, d, round, spineCorner, foreCorner)
        val hw = w / 2f
        val hh = h / 2f
        val hd = d / 2f
        count = 0
        // Clockwise on screen from the hinge's top: top left, top right, bottom right, bottom left.
        corner(-hw + spineCorner, -hh + spineCorner, spineCorner, 180f, SpineSteps)
        corner(hw - foreCorner, -hh + foreCorner, foreCorner, 270f, ForeSteps)
        corner(hw - foreCorner, hh - foreCorner, foreCorner, 0f, ForeSteps)
        corner(-hw + spineCorner, hh - spineCorner, spineCorner, 90f, SpineSteps)
        for (i in 0 until count) {
            val j = if (i + 1 == count) 0 else i + 1
            val mx = nx[i] + nx[j]
            val my = ny[i] + ny[j]
            val length = sqrt(mx * mx + my * my).coerceAtLeast(1e-6f)
            sx[i] = mx / length
            sy[i] = my / length
            // A straight side joins the last point of one corner to the first of the next.
            side[i] = when {
                nx[i] == nx[j] && ny[i] == ny[j] && nx[i] < -.5f -> SPINE
                nx[i] == nx[j] && ny[i] == ny[j] && ny[i] < -.5f -> TOP
                nx[i] == nx[j] && ny[i] == ny[j] && nx[i] > .5f -> FORE
                nx[i] == nx[j] && ny[i] == ny[j] && ny[i] > .5f -> BOTTOM
                else -> CORNER
            }
        }
        // Normal elevations of the rings: the front face, halfway round, the wall, then the same at the back.
        val elevations = floatArrayOf(90f, 45f, 0f, 0f, -45f, -90f)
        for (ring in 0..BANDS) {
            val angle = elevations[ring] / 180f * PI.toFloat()
            ringInset[ring] = round * (1f - cos(angle))
            ringZ[ring] = if (ring <= WALL) hd - round + round * sin(angle) else -hd + round + round * sin(angle)
        }
        wrapLength = 0f
        for (band in 0 until BANDS) {
            val angle = (elevations[band] + elevations[band + 1]) / 2f / 180f * PI.toFloat()
            bandCos[band] = cos(angle)
            bandSin[band] = sin(angle)
            bandLength[band] = hypot(ringInset[band] - ringInset[band + 1], ringZ[band] - ringZ[band + 1])
            wrapLength += bandLength[band]
        }
    }

    private fun corner(cx: Float, cy: Float, radius: Float, startDegrees: Float, steps: Int) {
        for (step in 0..steps) {
            val angle = (startDegrees + 90f * step / steps) / 180f * PI.toFloat()
            // Exact axis directions at the ends, so the straight sides are recognised exactly.
            val c = when (step) { 0, steps -> kotlin.math.round(cos(angle)); else -> cos(angle) }
            val s = when (step) { 0, steps -> kotlin.math.round(sin(angle)); else -> sin(angle) }
            x[count] = cx + radius * c
            y[count] = cy + radius * s
            nx[count] = c
            ny[count] = s
            count++
        }
    }

    companion object {
        const val CORNER = 0
        const val SPINE = 1
        const val TOP = 2
        const val FORE = 3
        const val BOTTOM = 4
        const val BANDS = 5
        /** The band that is the flat wall; the two before it round onto the front, the two after onto the back. */
        const val WALL = 2
        private const val SpineSteps = 2
        private const val ForeSteps = 4
        private const val MaxPoints = 2 * (SpineSteps + 1) + 2 * (ForeSteps + 1)
    }
}

