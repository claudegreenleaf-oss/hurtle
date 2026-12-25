import Foundation

public enum Mode: Int, CaseIterable, Codable, Sendable {
    case endless, daily, zen
    public var name: String { ["Endless", "Daily Run", "Zen"][rawValue] }
}

public enum Difficulty: Int, CaseIterable, Codable, Sendable {
    case chill, normal, fierce
    public var name: String { ["Chill", "Normal", "Fierce"][rawValue] }
    public var pace: Float { [0.82, 1.0, 1.17][rawValue] }
    public var scoring: Float { [0.6, 1.0, 1.5][rawValue] }
}

public struct Config: Sendable {
    public var mode: Mode
    public var difficulty: Difficulty
    public var sensitivity: Float  // 1 is standard
    public init(mode: Mode = .endless, difficulty: Difficulty = .normal, sensitivity: Float = 1) {
        self.mode = mode
        self.difficulty = difficulty
        self.sensitivity = sensitivity
    }
}

public enum Event {
    case boost, launch, land, gem(combo: Int), near(side: Float), power(Item.Kind), shieldBreak, rescue,
         bump(side: Float), wall(side: Float), hit, fall, world(World), multiplier(Int)
}

/// One run. Deterministic: the same seed and inputs give the same result.
public struct Game {
    public static let dt: Float = 1.0 / 120
    public static let radius: Float = 0.6
    public static let comboTime: Float = 4.5

    public let track: Track
    public let config: Config
    public private(set) var s: Float = 1
    public private(set) var u: Float = 0
    public private(set) var h: Float = 0
    public private(set) var vu: Float = 0
    public private(set) var vh: Float = 0
    public private(set) var speed: Float = 18
    public private(set) var boost: Float = 0
    public private(set) var time: Float = 0
    public private(set) var dead = false
    public private(set) var falling = false
    public private(set) var zone: Int
    public private(set) var roll: Float = 0  // ball spin, for drawing

    // Scoring
    private var points: Float = 0
    public private(set) var gems = 0
    public private(set) var nearMisses = 0
    public private(set) var chain = 0
    public private(set) var chainLeft: Float = 0
    public private(set) var bestMultiplier = 1
    public private(set) var powers = 0

    // Power-ups: seconds left
    public private(set) var shield = false
    public private(set) var magnet: Float = 0
    public private(set) var slow: Float = 0
    public private(set) var ghost: Float = 0
    public private(set) var double: Float = 0
    private var invulnerable: Float = 0

    private var obstacleStart = 0
    private var itemStart = 0
    private var taken: Set<Int> = []
    private var passed = 0            // obstacles already judged for a near miss
    private var lastBump = -1
    private var lastRow = 0

    public var world: World { World(rawValue: zone % World.allCases.count)! }
    public var lap: Int { zone / World.allCases.count }
    public var multiplier: Int { min(8, 1 + chain / 5) }
    public var score: Int { Int(points) }
    public var timeScale: Float { slow > 0 ? 0.62 : 1 }
    public var grounded: Bool { h <= 0.001 && !falling }
    /// How far through the current world, 0...1.
    public var zoneProgress: Float {
        let done = s - Float(zone - track.startZone) * (Track.zoneLength + 95)
        return max(0, min(1, done / Track.zoneLength))
    }

    public init(seed: UInt64, startZone: Int = 0, config: Config = Config()) {
        self.config = config
        track = Track(seed: seed, startZone: startZone, walled: config.mode == .zen)
        zone = startZone
        if config.difficulty == .chill { shield = true }
    }

    public func isTaken(_ item: Int) -> Bool { taken.contains(item) }

    private mutating func chainUp(_ events: inout [Event]) {
        let before = multiplier
        chain += 1
        chainLeft = Game.comboTime
        if multiplier > before {
            bestMultiplier = max(bestMultiplier, multiplier)
            events.append(.multiplier(multiplier))
        }
    }

    private mutating func award(_ base: Float) {
        points += base * Float(multiplier) * (double > 0 ? 2 : 1) * config.difficulty.scoring
    }

    /// `steer` is -1 (left), 0 or 1 (right). Returns false once the run is over.
    @discardableResult
    public mutating func step(steer: Float, events: inout [Event]) -> Bool {
        if dead { return false }
        let dt = Game.dt
        time += dt
        track.extend(to: s + 340)
        let row = track.row(at: s)

        if row.zone != zone {
            zone = row.zone
            events.append(.world(world))
        }

        // Forward speed climbs with distance, plus whatever the boost strips added.
        let depth = (s + Float(track.startZone) * Track.zoneLength) / 8000
        var cruise = (21 + 20 * min(1, depth) + Float(lap) * 3) * config.difficulty.pace
        if config.mode == .zen { cruise = 22 }
        boost = max(0, boost - dt * 5)
        speed += (cruise + boost - speed) * min(1, dt * 2)

        let onFloor = grounded
        let ice = world == .glacier
        let grip = onFloor ? world.grip : 2.5
        // Sideways speed settles at push / grip, about 11 m/s on an ordinary road.
        var push = steer * config.sensitivity * (onFloor ? (ice ? 30 : 11 * grip) : 34)
        push += world.drift(at: s)
        vu += push * dt
        vu *= exp(-grip * dt)
        u += vu * dt
        s += speed * dt
        roll += speed * dt / Game.radius

        let now = track.row(at: s)
        if now.walls && !falling {
            let limit = max(0, now.a.hi - Game.radius)
            if abs(u) > limit {
                let side: Float = u > 0 ? 1 : -1
                if abs(vu) > 4 { events.append(.wall(side: side)) }
                u = side * limit
                vu = -side * abs(vu) * 0.35
            }
        }

        // Rows crossed this step can launch or boost the ball.
        let index = track.rowIndex(s)
        if index != lastRow {
            lastRow = index
            if onFloor && now.launch > 0 {
                let air = (now.launch + 7) / speed
                vh = world.gravity * air / 2
                h = 0.01
                events.append(.launch)
            }
            if onFloor && now.boost && boost < 9 {
                boost = 14
                events.append(.boost)
            }
        }

        if h > 0 || falling || !now.floor(at: u, margin: 0.25) {
            let before = h
            vh -= world.gravity * dt
            h += vh * dt
            if h <= 0 && !falling {
                if before > -0.2 && now.floor(at: u, margin: 0.4) {
                    if vh < -5 { events.append(.land) }
                    h = 0; vh = 0
                } else if config.mode == .zen && !now.safe {
                    rescue(now, &events)
                } else {
                    falling = true
                    if !shield { events.append(.fall) }
                }
            }
            if falling && h < -2.5 && (shield || config.mode == .zen) {
                if shield && config.mode != .zen { shield = false }
                rescue(track.row(at: s + 8), &events)
            }
            if h < -9 { dead = true }
        }

        collide(events: &events)

        if !falling && !dead {
            award(speed * dt)
            if chain > 0 {
                chainLeft -= dt
                if chainLeft <= 0 { chain = 0 }
            }
        }
        magnet = max(0, magnet - dt)
        slow = max(0, slow - dt)
        ghost = max(0, ghost - dt)
        double = max(0, double - dt)
        invulnerable = max(0, invulnerable - dt)
        return !dead
    }

    /// Puts the ball back on the road after a fall.
    private mutating func rescue(_ row: Row, _ events: inout [Event]) {
        var lane = row.a
        if !row.b.isEmpty && abs(row.b.mid - u) < abs(lane.mid - u) { lane = row.b }
        u = lane.isEmpty ? 0 : max(lane.lo + 1, min(lane.hi - 1, u))
        vu = 0
        falling = false
        h = 3.5
        vh = 6
        invulnerable = 1.5
        events.append(.rescue)
    }

    private mutating func collide(events: inout [Event]) {
        let obstacles = track.obstacles
        while obstacleStart < obstacles.count && obstacles[obstacleStart].s < s - 16 { obstacleStart += 1 }
        var i = obstacleStart
        while i < obstacles.count && obstacles[i].s < s + 40 {
            let o = obstacles[i]
            // Boulders sit ahead of their marker; everything else is where it says.
            if !falling && o.s < s + (o.kind == .boulder ? 16 : 14) {
                let gap = o.clearance(s: s, u: u, h: h, radius: Game.radius, t: time)
                if gap < 0 {
                    if o.kind == .bumper {
                        if lastBump != i {
                            lastBump = i
                            let side: Float = u >= o.u ? 1 : -1
                            vu = side * 9
                            vh = 5; h = max(h, 0.01)
                            events.append(.bump(side: side))
                        }
                    } else if ghost <= 0 && invulnerable <= 0 {
                        if config.mode == .zen {
                            invulnerable = 1.2
                            vh = 8; h = max(h, 0.01)
                            events.append(.bump(side: u >= o.u ? 1 : -1))
                        } else if shield {
                            shield = false
                            invulnerable = 1.2
                            events.append(.shieldBreak)
                        } else {
                            dead = true
                            events.append(.hit)
                            return
                        }
                    }
                }
                // Judge a near miss once, as the ball draws level.
                let level = o.kind == .boulder ? o.slabs(at: time, player: s).0.s : o.s
                if i >= passed && s >= level {
                    passed = i + 1
                    if o.lethal && gap >= 0 && gap < 0.75 && ghost <= 0 && invulnerable <= 0 {
                        nearMisses += 1
                        chainUp(&events)
                        award(25)
                        events.append(.near(side: (o.slabs(at: time, player: s).0.u > u) ? 1 : -1))
                    }
                }
            }
            i += 1
        }

        let items = track.items
        while itemStart < items.count && items[itemStart].s < s - 6 { itemStart += 1 }
        var k = itemStart
        while k < items.count && items[k].s < s + 3 {
            let item = items[k]
            let reach: Float = magnet > 0 && item.kind == .gem ? 7 : 1.3
            if !falling && abs(item.s - s) < 1.4 && abs(item.u - u) < reach && !taken.contains(k) {
                taken.insert(k)
                collect(item.kind, &events)
            }
            k += 1
        }
    }

    private mutating func collect(_ kind: Item.Kind, _ events: inout [Event]) {
        switch kind {
        case .gem:
            gems += 1
            chainUp(&events)
            award(10)
            events.append(.gem(combo: chain))
            return
        case .shield: shield = true
        case .magnet: magnet = 9
        case .slow: slow = 6
        case .ghost: ghost = 5
        case .double: double = 10
        }
        powers += 1
        events.append(.power(kind))
    }
}

/// Plays by looking ahead with the real physics. Drives the attract mode and proves tracks are passable.
public struct Autopilot {
    public var steer: Float = 0
    private var wait = 0

    public init() {}

    public mutating func drive(_ game: Game) -> Float {
        if wait > 0 { wait -= 1; return steer }
        wait = 9
        let choices: [Float] = [0, -1, 1]
        var best = -Float.infinity
        var events: [Event] = []
        for a in choices {
            for b in choices {
                for c in choices {
                    var sim = game
                    var score: Float = 0
                    let plan = [(a, 12), (b, 30), (c, 66)]
                    search: for (move, steps) in plan {
                        for _ in 0..<steps {
                            events.removeAll(keepingCapacity: true)
                            sim.step(steer: move, events: &events)
                            if sim.dead || sim.falling { break search }
                            if game.shield && !sim.shield { break search }
                            score += 1
                            let row = sim.track.row(at: sim.s + 8)
                            if !row.safe {
                                // Prefer the middle of whichever lane is nearest.
                                var off = abs(sim.u - row.a.mid)
                                if !row.b.isEmpty { off = min(off, abs(sim.u - row.b.mid)) }
                                score -= off * 0.004
                            }
                        }
                    }
                    score += Float(sim.gems - game.gems) * 0.6
                    if a == steer { score += 0.3 }
                    if score > best { best = score; steer = a }
                }
            }
        }
        return steer
    }
}
