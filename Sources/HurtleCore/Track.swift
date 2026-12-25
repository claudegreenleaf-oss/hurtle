import Foundation

public struct Rng: Sendable {
    var state: UInt64
    public init(_ seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in 0..<1.
    public mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
    public mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
    public mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    public mutating func sign() -> Float { next() & 1 == 0 ? 1 : -1 }
}

/// A stretch of floor across the track. Empty when hi <= lo.
public struct Lane: Equatable {
    public var lo: Float, hi: Float
    public init(_ lo: Float, _ hi: Float) { self.lo = lo; self.hi = hi }
    public static let none = Lane(0, 0)
    public var isEmpty: Bool { hi <= lo }
    public var mid: Float { (lo + hi) / 2 }
    public func holds(_ u: Float, margin: Float) -> Bool { !isEmpty && u > lo - margin && u < hi + margin }
}

/// One cross-section of the track, every `Track.step` metres.
public struct Row {
    public var x: Float = 0      // world position of the centre line
    public var y: Float = 0
    public var twist: Float = 0  // visual roll only: the ball sticks to the road
    public var tilt: Float = 0   // banking, visual only: curves never move the ball
    public var a = Lane(-5, 5)
    public var b = Lane.none
    public var walls = false
    public var roof = false      // tunnel
    public var boost = false
    public var portal = false    // ring marking the way into a new world
    public var launch: Float = 0 // > 0: a kicker that throws the ball this many metres
    public var zone = 0
    public var safe = false      // no floor expected here (a jump)

    public func floor(at u: Float, margin: Float) -> Bool {
        a.holds(u, margin: margin) || b.holds(u, margin: margin)
    }
}

/// A solid slab: the part of an obstacle that can be touched at one moment.
public struct Slab {
    public var s: Float, u: Float
    public var halfW: Float, halfL: Float
    public var bottom: Float, top: Float
    public init(s: Float, u: Float, halfW: Float, halfL: Float, bottom: Float, top: Float) {
        self.s = s; self.u = u; self.halfW = halfW; self.halfL = halfL; self.bottom = bottom; self.top = top
    }
}

public struct Obstacle {
    public enum Kind: Int { case block, slider, piston, spinner, hammer, laser, boulder, shutter, bumper, faller }
    public var kind: Kind
    public var s: Float, u: Float
    public var halfW: Float, halfL: Float
    public var amp: Float = 0, speed: Float = 0, phase: Float = 0
    public var zone: Int = 0

    public var lethal: Bool { kind != .bumper }

    public func angle(at t: Float) -> Float { speed * t + phase }

    /// The slabs that are solid at time `t` with the ball at distance `player`.
    /// Boulders roll towards the ball and fallers drop ahead of it, so both depend on `player`.
    public func slabs(at t: Float, player: Float) -> (Slab, Slab?) {
        var one = Slab(s: s, u: u, halfW: halfW, halfL: halfL, bottom: 0, top: 2.2)
        switch kind {
        case .block, .spinner:
            if kind == .spinner { one.top = 1.2 }
        case .slider:
            one.u = u + amp * sin(angle(at: t))
        case .piston:
            one.top = max(0, sin(angle(at: t))) * 2.6
        case .hammer:
            // A weight on a rope, swinging across the road and lifting at the ends.
            let a = sin(angle(at: t))
            one.u = u + amp * a
            one.bottom = a * a * 1.5
            one.top = one.bottom + 1.6
        case .laser:
            one.top = sin(angle(at: t)) > -0.1 ? 1.4 : 0
        case .boulder:
            one.s = s + max(-6, min(60, (s - player) * 0.45))
            one.top = halfW * 2
        case .shutter:
            // Two doors with a gap that wanders; `halfW` is the road, `amp` half the gap.
            let gap = u + (halfW - amp - 0.2) * sin(angle(at: t))
            let left = (gap - amp + halfW) / 2, right = (halfW - gap - amp) / 2
            return (Slab(s: s, u: -halfW + left, halfW: max(0, left), halfL: halfL, bottom: 0, top: 2.4),
                    Slab(s: s, u: halfW - right, halfW: max(0, right), halfL: halfL, bottom: 0, top: 2.4))
        case .bumper:
            one.top = 1.0
        case .faller:
            one.bottom = max(0, min(30, (s - player - 22) * 0.55))
            one.top = one.bottom + 2.2
        }
        return (one, nil)
    }

    /// Distance from the ball's surface to this obstacle; negative means touching.
    public func clearance(s bs: Float, u bu: Float, h: Float, radius r: Float, t: Float) -> Float {
        if kind == .spinner {
            if h > 1.2 { return 9 }
            let dx = bu - u, dz = bs - s
            let c = cos(angle(at: t)), n = sin(angle(at: t))
            let along = max(-halfW, min(halfW, dx * c + dz * n))
            let ex = dx - along * c, ez = dz - along * n
            return (ex * ex + ez * ez).squareRoot() - (r * 0.85 + halfL)
        }
        let (first, second) = slabs(at: t, player: bs)
        var best = gap(first, bs, bu, h, r)
        if let second { best = min(best, gap(second, bs, bu, h, r)) }
        return best
    }

    private func gap(_ slab: Slab, _ bs: Float, _ bu: Float, _ h: Float, _ r: Float) -> Float {
        if slab.top - slab.bottom < 0.25 || slab.halfW < 0.05 { return 9 }
        if h > slab.top || h + r * 1.6 < slab.bottom { return 9 }
        let du = abs(bu - slab.u) - (slab.halfW + r * 0.75)
        let ds = abs(bs - slab.s) - (slab.halfL + r * 0.75)
        return max(du, ds)
    }
}

public struct Item {
    public enum Kind: Int, CaseIterable { case gem, shield, magnet, slow, ghost, double }
    public var kind: Kind
    public var s: Float, u: Float
}
