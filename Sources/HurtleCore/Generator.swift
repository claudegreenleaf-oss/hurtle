import Foundation

/// Endless, seeded course built from short pieces. Each world draws from its own mix.
public final class Track {
    public static let step: Float = 2
    public static let zoneLength: Float = 750

    public private(set) var rows: [Row] = []
    public private(set) var obstacles: [Obstacle] = []  // sorted by s
    public private(set) var items: [Item] = []
    public let startZone: Int
    private let walled: Bool  // zen mode: rails everywhere

    private var rng: Rng
    private var x: Float = 0, y: Float = 0, twist: Float = 0
    private var half: Float = 5
    private var recent: [Int] = []
    private var zoneRows = 0
    private var sincePower = 0
    private var zone: Int

    private var world: World { World(rawValue: zone % World.allCases.count)! }
    public var length: Float { Float(rows.count) * Track.step }

    public init(seed: UInt64, startZone: Int = 0, walled: Bool = false) {
        rng = Rng(seed)
        zone = startZone
        self.startZone = startZone
        self.walled = walled
        openTunnel()
        extend(to: 420)
    }

    public func row(at s: Float) -> Row { rows[rowIndex(s)] }
    public func rowIndex(_ s: Float) -> Int { max(0, min(rows.count - 1, Int(s / Track.step))) }

    /// Centre line position, interpolated between rows.
    public func centre(at s: Float) -> (x: Float, y: Float, twist: Float, tilt: Float) {
        let i = rowIndex(s), j = min(rows.count - 1, i + 1)
        let f = max(0, min(1, s / Track.step - Float(i)))
        let p = rows[i], q = rows[j]
        return (p.x + (q.x - p.x) * f, p.y + (q.y - p.y) * f,
                p.twist + (q.twist - p.twist) * f, p.tilt + (q.tilt - p.tilt) * f)
    }

    public func extend(to s: Float) {
        while length < s { chunk() }
    }

    /// 0 at the start, 1 once the run is deep.
    private var difficulty: Float { min(1, Float(zone) / 14) }

    private func push(_ configure: (inout Row) -> Void) {
        var r = Row()
        r.x = x; r.y = y; r.twist = twist; r.zone = zone
        r.a = Lane(-half, half)
        r.walls = walled
        configure(&r)
        rows.append(r)
        y -= 0.34  // the whole course runs downhill
        zoneRows += 1
    }

    /// `n` rows, easing the centre line sideways by `dx` and the half width to `width`.
    private func run(_ n: Int, dx: Float = 0, width: Float? = nil, dtwist: Float = 0,
                     configure: (inout Row, Int, Float) -> Void = { _, _, _ in }) {
        let x0 = x, w0 = half, t0 = twist, w1 = width ?? half
        for i in 0..<n {
            let f = Float(i + 1) / Float(n)
            let e = f * f * (3 - 2 * f)
            x = x0 + dx * e
            half = w0 + (w1 - w0) * min(1, e * 2)
            twist = t0 + dtwist * e
            push { configure(&$0, i, f) }
        }
    }

    private var s: Float { length }

    private func openTunnel() {
        half = 4
        run(40) { r, _, _ in r.walls = true; r.roof = true }
        run(5) { r, _, _ in r.boost = true }
        half = 5
        gemLine(s + 6, 0, 6)
    }

    private func place(_ kind: Obstacle.Kind, _ at: Float, _ u: Float, _ halfW: Float, _ halfL: Float = 0.8,
                       amp: Float = 0, speed: Float = 0, phase: Float = 0) {
        let o = Obstacle(kind: kind, s: at, u: u, halfW: halfW, halfL: halfL,
                         amp: amp, speed: speed, phase: phase, zone: zone)
        var i = obstacles.count
        while i > 0 && obstacles[i - 1].s > at { i -= 1 }
        obstacles.insert(o, at: i)
    }

    private func add(_ item: Item) {
        var i = items.count
        while i > 0 && items[i - 1].s > item.s { i -= 1 }
        items.insert(item, at: i)
    }

    private func gem(_ at: Float, _ u: Float) { add(Item(kind: .gem, s: at, u: u)) }
    private func gemLine(_ from: Float, _ u: Float, _ n: Int = 4) {
        for i in 0..<n { gem(from + Float(i) * 3, u) }
    }

    private enum Piece: Int {
        case straight, curve, narrow, tunnel, slalom, sliders, pistons, spinners, fork, jump,
             corkscrew, bank, zigzag, boost, hammers, lasers, boulders, shutters, bumpers, fallers, stepping, weave
    }

    private func mix(_ w: World) -> [Piece] {
        switch w {
        case .neon: return [.curve, .slalom, .slalom, .narrow, .tunnel, .boost, .jump, .straight, .weave]
        case .glacier: return [.curve, .curve, .slalom, .narrow, .tunnel, .jump, .bank, .fallers, .weave]
        case .foundry: return [.pistons, .pistons, .hammers, .hammers, .narrow, .curve, .jump, .fork]
        case .orbit: return [.jump, .jump, .stepping, .corkscrew, .slalom, .curve, .fallers]
        case .abyss: return [.curve, .tunnel, .slalom, .sliders, .zigzag, .bumpers, .shutters]
        case .tempest: return [.curve, .slalom, .narrow, .jump, .zigzag, .sliders, .fallers]
        case .dunes: return [.bank, .bank, .boulders, .boulders, .narrow, .jump, .weave]
        case .overgrowth: return [.bumpers, .bumpers, .weave, .boulders, .curve, .stepping, .fork]
        case .clockwork: return [.spinners, .spinners, .shutters, .shutters, .pistons, .hammers]
        case .prism: return [.fork, .fork, .corkscrew, .lasers, .lasers, .boost, .zigzag]
        case .void: return [.spinners, .sliders, .lasers, .fork, .jump, .corkscrew, .stepping, .narrow]
        case .supernova: return [.hammers, .lasers, .shutters, .boulders, .fallers, .corkscrew, .spinners, .stepping, .boost]
        }
    }

    private func chunk() {
        if zoneRows >= Int(Track.zoneLength / Track.step) {
            // Gateway into the next world: a ring and a wide, safe tunnel.
            zone += 1
            zoneRows = 0
            run(8, width: 5)
            run(1) { r, _, _ in r.portal = true }
            run(26) { r, _, _ in r.walls = true; r.roof = true }
            run(5) { r, _, _ in r.boost = true }
            run(6)
            return
        }
        let d = difficulty
        let width = 5 - 1.2 * d
        let choices = mix(world)
        var piece = choices[rng.int(choices.count)]
        for _ in 0..<4 where recent.contains(piece.rawValue) { piece = choices[rng.int(choices.count)] }
        recent = [piece.rawValue] + recent.prefix(1)
        // Breathing room between pieces, shrinking as the run goes on.
        run(Int(7 - 3 * d), width: width)

        sincePower += 1
        if sincePower >= 4 {
            sincePower = 0
            let kinds: [Item.Kind] = [.shield, .magnet, .slow, .ghost, .double]
            add(Item(kind: kinds[rng.int(kinds.count)], s: s - 3, u: rng.range(-half * 0.5, half * 0.5)))
        }

        switch piece {
        case .straight:
            // A wave of gems to weave through.
            let amp = rng.sign() * half * 0.55
            for i in 0..<12 { gem(s + Float(i) * 3, amp * sin(Float(i) * 0.55)) }
            run(19)
        case .curve:
            let dx = rng.sign() * rng.range(10, 24)
            gemLine(s + 8, rng.range(-2, 2), 5)
            run(14, dx: dx)
            if rng.unit() < 0.6 { run(14, dx: -dx * rng.range(0.6, 1.2)) }
        case .weave:
            let dir = rng.sign()
            run(8, width: 3.2)
            for k in 0..<4 {
                gem(s + 8, 0)
                run(9, dx: dir * (k % 2 == 0 ? 8 : -8), width: 3.0 - 0.5 * d)
            }
            run(4, width: width)
        case .narrow:
            let narrow = 2.3 - 0.6 * d
            run(6, width: narrow)
            gemLine(s, 0, 7)
            run(14, dx: rng.sign() * 6)
            run(6, width: width)
        case .tunnel:
            for i in 0..<10 { gem(s + 6 + Float(i) * 4, 2.6 * sin(Float(i) * 0.7)) }
            run(30, dx: rng.sign() * rng.range(14, 26), width: 4) { r, _, _ in r.walls = true; r.roof = true }
        case .slalom:
            var side = rng.sign()
            for _ in 0..<(3 + Int(2 * d)) {
                place(.block, s, side * half * rng.range(0.3, 0.75), half * 0.28)
                gem(s, -side * half * 0.5)
                side = -side
                run(Int(10 - 2 * d))
            }
        case .sliders:
            for _ in 0..<3 {
                place(.slider, s, 0, 1.0, amp: half - 1.2, speed: rng.range(1.1, 1.6 + d), phase: rng.range(0, 6.28))
                gem(s + 8, rng.range(-2, 2))
                run(11)
            }
        case .pistons:
            for i in 0..<4 {
                let side: Float = i % 2 == 0 ? 1 : -1
                place(.piston, s, side * half * 0.5, half * 0.42, 1.2,
                      speed: rng.range(2.0, 2.8 + d), phase: rng.range(0, 6.28))
                gem(s, -side * half * 0.5)
                run(10)
            }
        case .hammers:
            for _ in 0..<3 {
                place(.hammer, s, 0, 0.9, 0.7, amp: half - 0.6, speed: rng.sign() * rng.range(1.5, 2.2 + d), phase: rng.range(0, 6.28))
                gem(s + 7, 0)
                run(13)
            }
        case .spinners:
            for _ in 0..<2 {
                let u = rng.sign() * half * 0.25
                place(.spinner, s + 6, u, half * 0.5, 0.3, speed: rng.sign() * rng.range(1.2, 1.9 + d), phase: rng.range(0, 6.28))
                gemLine(s + 10, -u * 2.4, 2)
                run(16)
            }
        case .lasers:
            var side = rng.sign()
            for _ in 0..<4 {
                // Each beam covers a bit over half the road, and blinks.
                place(.laser, s, side * half * 0.44, half * 0.56, 0.15, speed: 2.4, phase: rng.range(0, 6.28))
                gem(s, -side * half * 0.55)
                side = -side
                run(11)
            }
        case .shutters:
            run(4, width: 4.6)
            for _ in 0..<3 {
                let phase = rng.range(0, 6.28)
                place(.shutter, s, 0, half, 0.35, amp: 1.9 - 0.4 * d, speed: rng.sign() * rng.range(0.7, 1.0), phase: phase)
                run(15)
            }
        case .boulders:
            run(6, width: 5)
            var side = rng.sign()
            for _ in 0..<3 {
                place(.boulder, s, side * rng.range(1.2, 3.4), 1.1, 1.1)
                gem(s - 4, -side * 2.5)
                side = -side
                run(13)
            }
        case .fallers:
            run(4, width: 4.6)
            for _ in 0..<4 {
                let u = rng.range(-half + 1.2, half - 1.2)
                place(.faller, s, u, 1.1, 1.1)
                gem(s + 4, u)
                run(9)
            }
        case .bumpers:
            run(4, width: 5)
            for i in 0..<7 {
                let u = rng.range(-half + 1, half - 1)
                place(.bumper, s, u, 0.65, 0.65)
                if i % 2 == 0 { gem(s + 3, -u) }
                run(5)
            }
        case .fork:
            let inner = 1.1 + 0.4 * d
            run(5, width: 6)
            let side = rng.sign()
            gemLine(s + 6, side * 3.6, 9)
            if rng.unit() < 0.5 { place(.block, s + 22, -side * (inner + 1.2), 0.7) }
            run(18) { r, _, _ in r.a = Lane(-6, -inner); r.b = Lane(inner, 6) }
            run(5, width: width)
        case .jump:
            let gap = rng.range(10, 14) + 8 * d + (world == .orbit ? 8 : 0)
            run(10, width: 4)
            run(2) { r, i, _ in if i == 1 { r.launch = gap } }
            for i in 0..<5 { gem(s + 2 + Float(i) * gap / 4.5, 0) }
            run(Int(gap / Track.step)) { r, _, _ in r.a = .none; r.safe = true; r.walls = false }
            run(14, width: 4.6)
        case .stepping:
            // Islands: each ends in a kicker to the next.
            run(8, width: 4)
            for k in 0..<3 {
                run(2) { r, i, _ in if i == 1 { r.launch = 8 } }
                gem(s + 4, 0)
                run(4) { r, _, _ in r.a = .none; r.safe = true; r.walls = false }
                run(k == 2 ? 12 : 13, width: 4)
            }
        case .corkscrew:
            for i in 0..<14 { gem(s + 6 + Float(i) * 4.5, 2.0 * sin(Float(i) * 0.5)) }
            run(36, dx: rng.sign() * 8, width: 3.6, dtwist: rng.sign() * 2 * .pi)
        case .bank:
            let dir = rng.sign()
            gemLine(s + 10, dir * 2, 6)
            run(20, dx: dir * rng.range(12, 22)) { r, _, f in r.tilt = dir * 0.3 * sin(f * .pi) }
        case .zigzag:
            var dir = rng.sign()
            for _ in 0..<4 {
                gem(s + 8, 0)
                run(8, dx: dir * (7 + 3 * d), width: 3.4 - 0.6 * d)
                dir = -dir
            }
            run(4, width: width)
        case .boost:
            run(6) { r, _, _ in r.boost = true }
            gemLine(s, 0, 12)
            run(22, dx: rng.sign() * 8)
        }
    }
}
