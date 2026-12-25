import Foundation

public struct Rng {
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
    public var launch: Float = 0 // > 0: a kicker that throws the ball this many metres
    public var zone = 0
    public var safe = false      // no floor expected here (a jump)

    public var minU: Float { b.isEmpty ? a.lo : min(a.lo, b.lo) }
    public var maxU: Float { b.isEmpty ? a.hi : max(a.hi, b.hi) }
    public func floor(at u: Float, margin: Float) -> Bool {
        a.holds(u, margin: margin) || b.holds(u, margin: margin)
    }
}

public struct Obstacle {
    public enum Kind { case block, slider, piston, spinner }
    public var kind: Kind
    public var s: Float, u: Float
    public var halfW: Float, halfL: Float
    public var amp: Float = 0, speed: Float = 0, phase: Float = 0
    public var zone: Int = 0

    public func u(at t: Float) -> Float { kind == .slider ? u + amp * sin(speed * t + phase) : u }
    /// Height above the road; pistons rise and sink.
    public func height(at t: Float) -> Float {
        switch kind {
        case .block, .slider: return 2.2
        case .piston: return max(0, sin(speed * t + phase)) * 2.6
        case .spinner: return 1.2
        }
    }
    public func angle(at t: Float) -> Float { speed * t + phase }

    public func hits(s bs: Float, u bu: Float, h: Float, radius r: Float, t: Float) -> Bool {
        let tall = height(at: t)
        if tall < 0.25 || h > tall { return false }
        if kind == .spinner {
            // Distance from the ball to a bar turning flat around (s, u).
            let dx = bu - u, dz = bs - s
            let c = cos(angle(at: t)), n = sin(angle(at: t))
            let along = max(-halfW, min(halfW, dx * c + dz * n))
            let ex = dx - along * c, ez = dz - along * n
            let reach = r * 0.85 + halfL
            return ex * ex + ez * ez < reach * reach
        }
        return abs(bs - s) < halfL + r * 0.75 && abs(bu - u(at: t)) < halfW + r * 0.75
    }
}

public struct Gem {
    public var s: Float, u: Float
}
