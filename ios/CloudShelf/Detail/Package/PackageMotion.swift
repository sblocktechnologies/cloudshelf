import Foundation

/// How the package object moves: Android's RotatableCaseArtwork.kt without the view. Angles are
/// degrees. The view feeds it touches and frame times, and reads `pitch` and `yaw` to draw.
///
/// A sideways drag turns it; letting go keeps it turning and friction slows it to a stop. Up and
/// down tilts it a little, with resistance, and it eases back if pushed past its limit. When the
/// screen opens the object turns into view and sways once, slowly. Any touch stops that for good.
/// With reduced motion it does none of this and simply follows the finger.
nonisolated struct PackageMotion: Sendable {
    /// Where the object rests: turned a little so the spine shows, seen from slightly above.
    static let restYaw = 18.0
    static let restPitch = -4.0
    static let pitchSoftLimit = 16.0
    static let pitchHardLimit = 22.0
    static let introTurn = 26.0
    static let idleSway = 7.0
    /// The three parts of the opening motion, in seconds.
    static let introParts = [1.5, 3.4, 2.4]
    /// Compose's `FloatExponentialDecaySpec(frictionMultiplier = 1.25f)`: speed falls as
    /// e^(friction × t) and the coast ends when it is under the threshold.
    static let decayFriction = -4.2 * 1.25
    static let decayThreshold = 0.1
    /// Compose's default for a spring on a plain number: how close counts as arrived.
    static let springThreshold = 0.01

    /// The tilt, Android's `rotationX`.
    private(set) var pitch: Double
    /// The turn, Android's `rotationY`. It is not wrapped: two turns round is 720 past the start.
    private(set) var yaw: Double
    let reducedMotion: Bool

    private var introElapsed: Double?
    private var pitchSpring: Spring?
    private var yawSpring: Spring?
    private var coast: Coast?

    init(reducedMotion: Bool, idleTurn: Bool = true) {
        self.reducedMotion = reducedMotion
        let intro = idleTurn && !reducedMotion
        pitch = Self.restPitch
        yaw = intro ? Self.restYaw - Self.introTurn : Self.restYaw
        introElapsed = intro ? 0 : nil
    }

    /// True while something still moves by itself, so frames are wanted.
    var isMoving: Bool { introElapsed != nil || pitchSpring != nil || yawSpring != nil || coast != nil }

    /// How fast the turn coasts, in degrees per second. 0 when it is not coasting.
    var yawVelocity: Double { coast?.velocity ?? 0 }

    /// Moves time on by `seconds`. Returns whether more frames are wanted.
    @discardableResult
    mutating func step(_ seconds: Double) -> Bool {
        guard seconds > 0 else { return isMoving }
        if let elapsed = introElapsed {
            let now = elapsed + seconds
            yaw = Self.introYaw(at: now)
            introElapsed = now >= Self.introParts.reduce(0, +) ? nil : now
        }
        if var spring = pitchSpring {
            spring.step(seconds)
            pitch = spring.value
            pitchSpring = spring.isDone ? nil : spring
        }
        if var spring = yawSpring {
            spring.step(seconds)
            yaw = spring.value
            yawSpring = spring.isDone ? nil : spring
        }
        if var moving = coast {
            moving.step(seconds)
            yaw = moving.value
            coast = moving.isDone ? nil : moving
        }
        return isMoving
    }

    /// A finger on the object stops it where it is, like a hand on a turntable.
    mutating func touchDown() {
        introElapsed = nil
        pitchSpring = nil
        yawSpring = nil
        coast = nil
    }

    /// The finger moved by (dx, dy) while holding the object. `reach` is half the stage's smaller
    /// side, about the object's radius, so the surface follows the finger.
    mutating func drag(dx: Double, dy: Double, reach: Double) {
        let reach = max(reach, 1)
        yaw += dx / reach * 100
        pitch = Self.resistedRotation(pitch, -dy / reach * 30, softLimit: Self.pitchSoftLimit, hardLimit: Self.pitchHardLimit)
    }

    /// Let go: the turn coasts and slows, and a tilt past the soft limit eases back to it.
    /// `velocityX` is the finger's sideways speed, in the same unit as `reach` per second.
    mutating func release(velocityX: Double, reach: Double) {
        touchDown()
        let rest = min(max(pitch, -Self.pitchSoftLimit), Self.pitchSoftLimit)
        if reducedMotion {
            pitch = rest
            return
        }
        if rest != pitch { pitchSpring = Spring(value: pitch, target: rest, dampingRatio: 0.72, stiffness: 170) }
        let speed = min(max(velocityX / max(reach, 1) * 100, -900), 900)
        let moving = Coast(start: yaw, startVelocity: speed)
        coast = moving.isDone ? nil : moving
    }

    /// Eases to a pose, or jumps there with reduced motion.
    mutating func settle(pitch newPitch: Double, yaw newYaw: Double) {
        touchDown()
        if reducedMotion {
            pitch = newPitch
            yaw = newYaw
            return
        }
        if newPitch != pitch { pitchSpring = Spring(value: pitch, target: newPitch, dampingRatio: 0.78, stiffness: 260) }
        if newYaw != yaw { yawSpring = Spring(value: yaw, target: newYaw, dampingRatio: 0.78, stiffness: 260) }
    }

    // The screen reader's actions.

    mutating func reset() { settle(pitch: Self.restPitch, yaw: Self.restYaw) }
    mutating func rotateLeft() { settle(pitch: pitch, yaw: yaw - 45) }
    mutating func rotateRight() { settle(pitch: pitch, yaw: yaw + 45) }
    mutating func tiltUp() { settle(pitch: max(pitch - 6, -Self.pitchSoftLimit), yaw: yaw) }
    mutating func tiltDown() { settle(pitch: min(pitch + 6, Self.pitchSoftLimit), yaw: yaw) }

    /// Moves freely inside the soft limit, then with growing resistance up to the hard limit.
    static func resistedRotation(_ current: Double, _ delta: Double, softLimit: Double, hardLimit: Double) -> Double {
        let proposed = current + delta
        if abs(proposed) <= softLimit { return proposed }
        let resistance = abs(current) >= softLimit ? 0.24 : 0.46
        return min(max(current + delta * resistance, -hardLimit), hardLimit)
    }

    /// The turn `seconds` into the opening motion: in past rest, a slow sway back, then rest.
    static func introYaw(at seconds: Double) -> Double {
        let stops = [restYaw - introTurn, restYaw + idleSway, restYaw - idleSway, restYaw]
        var start = 0.0
        for (index, length) in introParts.enumerated() {
            if seconds < start + length {
                let eased = fastOutSlowIn((seconds - start) / length)
                return stops[index] + (stops[index + 1] - stops[index]) * eased
            }
            start += length
        }
        return restYaw
    }

    /// Compose's `FastOutSlowInEasing`: the cubic Bezier (0.4, 0, 0.2, 1).
    static func fastOutSlowIn(_ fraction: Double) -> Double {
        if fraction <= 0 { return 0 }
        if fraction >= 1 { return 1 }
        func bezier(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
        }
        // Find the curve's parameter for this x by halving. x rises all the way, so this is safe.
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if bezier(middle, 0.4, 0.2) < fraction { low = middle } else { high = middle }
        }
        return bezier((low + high) / 2, 0, 1)
    }

    /// A damped spring of mass 1 pulling a value to a target, solved exactly for each step.
    struct Spring: Sendable {
        var value: Double
        var target: Double
        var velocity = 0.0
        var dampingRatio: Double
        var stiffness: Double

        var isDone: Bool {
            abs(value - target) < PackageMotion.springThreshold && abs(velocity) < PackageMotion.springThreshold * 10
        }

        mutating func step(_ seconds: Double) {
            let natural = sqrt(stiffness)
            let offset = value - target
            let decay = exp(-dampingRatio * natural * seconds)
            if dampingRatio < 1 {
                let damped = natural * sqrt(1 - dampingRatio * dampingRatio)
                let sine = (velocity + dampingRatio * natural * offset) / damped
                let c = cos(damped * seconds), s = sin(damped * seconds)
                value = target + decay * (offset * c + sine * s)
                velocity = decay * ((sine * damped - dampingRatio * natural * offset) * c - (offset * damped + dampingRatio * natural * sine) * s)
            } else {
                // Critically damped. The object never uses a heavier spring than that.
                let slope = velocity + natural * offset
                let critical = exp(-natural * seconds)
                value = target + critical * (offset + slope * seconds)
                velocity = critical * (slope - natural * (offset + slope * seconds))
            }
            if isDone {
                value = target
                velocity = 0
            }
        }
    }

    /// A turn that coasts and slows by friction.
    struct Coast: Sendable {
        var start: Double
        var startVelocity: Double
        var elapsed = 0.0

        /// How long until the speed is under the threshold.
        var duration: Double {
            abs(startVelocity) <= PackageMotion.decayThreshold
                ? 0 : log(PackageMotion.decayThreshold / abs(startVelocity)) / PackageMotion.decayFriction
        }
        var isDone: Bool { elapsed >= duration }
        var velocity: Double { isDone ? 0 : startVelocity * exp(PackageMotion.decayFriction * elapsed) }
        var value: Double {
            let time = min(elapsed, duration)
            return start + startVelocity / PackageMotion.decayFriction * (exp(PackageMotion.decayFriction * time) - 1)
        }

        mutating func step(_ seconds: Double) { elapsed += seconds }
    }
}
