package com.sblock.cloudshelf.ui.detail

import android.provider.Settings
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateDecay
import androidx.compose.animation.core.FloatExponentialDecaySpec
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import com.sblock.cloudshelf.core.model.MediaItem
import kotlin.math.abs
import kotlin.math.min
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** Where the object rests: turned a little so the spine shows, seen from slightly above. */
internal const val PackageRestYaw = 18f
internal const val PackageRestPitch = -4f
private const val PitchSoftLimit = 16f
private const val PitchHardLimit = 22f
private const val IntroTurn = 26f
private const val IdleSway = 7f

/**
 * The item's package as an object you can turn with a finger.
 *
 * A sideways drag turns it; letting go keeps it turning and friction slows it to a stop. Up and
 * down tilts it a little, with resistance, and it eases back if pushed past its limit. When the
 * screen opens the object turns into view and sways once, slowly. Any touch stops that for good.
 * With system animations off it does none of this and simply follows the finger.
 *
 * Inside a vertical scroller pass [yieldVerticalDrags]: a drag that starts up or down then
 * scrolls the page, and only a sideways start takes hold of the object.
 */
@Composable
internal fun RotatableCaseArtwork(
    item: MediaItem,
    modifier: Modifier = Modifier,
    yieldVerticalDrags: Boolean = false,
    idleTurn: Boolean = true,
) {
    val context = LocalContext.current
    val reducedMotion = remember {
        Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
    }
    val intro = idleTurn && !reducedMotion
    val rotationX = remember(item.id) { mutableFloatStateOf(PackageRestPitch) }
    val rotationY = remember(item.id) { mutableFloatStateOf(if (intro) PackageRestYaw - IntroTurn else PackageRestYaw) }
    var motion by remember(item.id) { mutableStateOf<Job?>(null) }
    val velocityTracker = remember(item.id) { VelocityTracker() }
    val scope = rememberCoroutineScope()

    fun stopMotion() {
        motion?.cancel()
        motion = null
    }

    fun settleTo(x: Float, y: Float) {
        stopMotion()
        if (reducedMotion) {
            rotationX.floatValue = x
            rotationY.floatValue = y
            return
        }
        val startX = rotationX.floatValue
        val startY = rotationY.floatValue
        motion = scope.launch {
            launch { animate(startX, x, animationSpec = spring(dampingRatio = .78f, stiffness = 260f)) { value, _ -> rotationX.floatValue = value } }
            launch { animate(startY, y, animationSpec = spring(dampingRatio = .78f, stiffness = 260f)) { value, _ -> rotationY.floatValue = value } }
        }
    }

    /** Let go: the turn coasts and slows, and a tilt past the soft limit eases back to it. */
    fun release(degreesPerSecond: Float) {
        stopMotion()
        val startX = rotationX.floatValue
        val restX = startX.coerceIn(-PitchSoftLimit, PitchSoftLimit)
        if (reducedMotion) {
            rotationX.floatValue = restX
            return
        }
        val startY = rotationY.floatValue
        motion = scope.launch {
            launch { animate(startX, restX, animationSpec = spring(dampingRatio = .72f, stiffness = 170f)) { value, _ -> rotationX.floatValue = value } }
            launch { animateDecay(startY, degreesPerSecond, FloatExponentialDecaySpec(frictionMultiplier = 1.25f)) { value, _ -> rotationY.floatValue = value } }
        }
    }

    LaunchedEffect(item.id) {
        if (!intro) return@LaunchedEffect
        motion = scope.launch {
            val ease = FastOutSlowInEasing
            animate(PackageRestYaw - IntroTurn, PackageRestYaw + IdleSway, animationSpec = tween(1500, easing = ease)) { value, _ -> rotationY.floatValue = value }
            animate(PackageRestYaw + IdleSway, PackageRestYaw - IdleSway, animationSpec = tween(3400, easing = ease)) { value, _ -> rotationY.floatValue = value }
            animate(PackageRestYaw - IdleSway, PackageRestYaw, animationSpec = tween(2400, easing = ease)) { value, _ -> rotationY.floatValue = value }
        }
    }

    Box(
        modifier
            .pointerInput(item.id, yieldVerticalDrags) {
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    // A finger on the object stops it where it is, like a hand on a turntable.
                    stopMotion()
                    velocityTracker.resetTracking()
                    velocityTracker.addPosition(down.uptimeMillis, down.position)
                    // Half the smaller side is about the object's radius: the surface follows the finger.
                    val reach = (min(size.width, size.height) * .5f).coerceAtLeast(1f)
                    var travelled = Offset.Zero
                    var holding = false
                    while (true) {
                        val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                        if (!change.pressed) break
                        val delta = change.positionChange()
                        if (!holding) {
                            if (change.isConsumed) break
                            travelled += delta
                            if (travelled.getDistance() < viewConfiguration.touchSlop) continue
                            if (yieldVerticalDrags && abs(travelled.y) > abs(travelled.x)) break
                            holding = true
                        }
                        change.consume()
                        velocityTracker.addPosition(change.uptimeMillis, change.position)
                        rotationY.floatValue += delta.x / reach * 100f
                        rotationX.floatValue = resistedRotation(rotationX.floatValue, -delta.y / reach * 30f, PitchSoftLimit, PitchHardLimit)
                    }
                    if (holding) {
                        val velocity = velocityTracker.calculateVelocity().x / reach * 100f
                        release(velocity.coerceIn(-900f, 900f))
                    }
                }
            }
            .semantics(mergeDescendants = true) {
                contentDescription = "${item.title}, interactive physical package. Drag horizontally to inspect the front, spine, and back."
                onClick("Reset package view") {
                    settleTo(PackageRestPitch, PackageRestYaw)
                    true
                }
                customActions = listOf(
                    CustomAccessibilityAction("Rotate left") {
                        settleTo(rotationX.floatValue, rotationY.floatValue - 45f)
                        true
                    },
                    CustomAccessibilityAction("Rotate right") {
                        settleTo(rotationX.floatValue, rotationY.floatValue + 45f)
                        true
                    },
                    CustomAccessibilityAction("Tilt up") {
                        settleTo((rotationX.floatValue - 6f).coerceAtLeast(-PitchSoftLimit), rotationY.floatValue)
                        true
                    },
                    CustomAccessibilityAction("Tilt down") {
                        settleTo((rotationX.floatValue + 6f).coerceAtMost(PitchSoftLimit), rotationY.floatValue)
                        true
                    },
                )
            },
        contentAlignment = Alignment.Center,
    ) {
        ProjectedPackageArtwork(
            item = item,
            rotationX = { rotationX.floatValue },
            rotationY = { rotationY.floatValue },
            modifier = Modifier.fillMaxSize(),
            floorColor = MaterialTheme.colorScheme.onSurface.copy(alpha = .11f),
        )
    }
}

/** Moves freely inside the soft limit, then with growing resistance up to the hard limit. */
internal fun resistedRotation(current: Float, delta: Float, softLimit: Float, hardLimit: Float): Float {
    val proposed = current + delta
    if (abs(proposed) <= softLimit) return proposed
    val resistance = if (abs(current) >= softLimit) .24f else .46f
    return (current + delta * resistance).coerceIn(-hardLimit, hardLimit)
}
