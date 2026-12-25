import Foundation

public enum Event { case boost, launch, land, gem, hit, fall, world(World) }

/// One run. Deterministic: the same seed and inputs give the same result.
public struct Game {
    public static let dt: Float = 1.0 / 120
    public static let radius: Float = 0.6

    public let track: Track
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
    public private(set) var gemsTaken = 0
    public private(set) var zone: Int
    public private(set) var roll: Float = 0  // ball spin, for drawing

    private var obstacleStart = 0
    private var gemStart = 0
    private var taken: Set<Int> = []
    private var lastRow = 0

    public var world: World { World(rawValue: zone % World.allCases.count)! }
    public var lap: Int { zone / World.allCases.count }
    public var distance: Float { s }
    public var score: Int { Int(s) + gemsTaken * 10 }

    public init(seed: UInt64, startZone: Int = 0) {
        track = Track(seed: seed, startZone: startZone)
        zone = startZone
    }

    public func isTaken(_ gem: Int) -> Bool { taken.contains(gem) }

    /// `steer` is -1 (left), 0 or 1 (right). Returns what happened during the step.
    @discardableResult
    public mutating func step(steer: Float, events: inout [Event]) -> Bool {
        if dead { return false }
        let dt = Game.dt
        time += dt
        track.extend(to: s + 320)
        let row = track.row(at: s)

        if row.zone != zone {
            zone = row.zone
            events.append(.world(world))
        }

        // Forward speed climbs with distance, plus whatever the boost strips added.
        let cruise = 20 + 22 * min(1, (s + Float(track.startZone) * Track.zoneLength) / 7000) + Float(lap) * 3
        boost = max(0, boost - dt * 5)
        let target = cruise + boost
        speed += (target - speed) * min(1, dt * 2)

        let here = track.centre(at: s)
        let grounded = h <= 0.001 && !falling
        let grip = grounded ? world.grip : 0.8
        var push = steer * (grounded ? 62 : 38)
        if world == .glacier && grounded { push *= 0.5 }
        push += world.drift(at: s)
        if grounded {
            push -= sin(here.tilt) * 55
            // Curves throw the ball outwards a little.
            let ahead = track.centre(at: s + 4).x
            let bend = track.centre(at: s + 8).x - 2 * ahead + here.x
            push -= bend * speed * speed * 0.004
        }
        vu += push * dt
        vu *= exp(-grip * dt)
        u += vu * dt
        s += speed * dt
        roll += speed * dt / Game.radius

        let now = track.row(at: s)
        if now.walls && !falling {
            let limit = max(0, now.a.hi - Game.radius)
            if u > limit { u = limit; vu = -abs(vu) * 0.35 }
            if u < -limit { u = -limit; vu = abs(vu) * 0.35 }
        }

        // Rows crossed this step can launch or boost the ball.
        let index = track.rowIndex(s)
        if index != lastRow {
            lastRow = index
            if grounded && now.launch > 0 {
                let air = (now.launch + 7) / speed
                vh = world.gravity * air / 2
                h = 0.01
                events.append(.launch)
            }
            if grounded && now.boost && boost < 9 {
                boost = 14
                events.append(.boost)
            }
        }

        if h > 0 || falling || !now.floor(at: u, margin: 0.2) {
            let before = h
            vh -= world.gravity * dt
            h += vh * dt
            if h <= 0 && !falling {
                if before > -0.2 && now.floor(at: u, margin: 0.35) {
                    if vh < -5 { events.append(.land) }
                    h = 0; vh = 0
                } else {
                    falling = true
                    events.append(.fall)
                }
            }
            if h < -9 { dead = true }
        }

        collide(events: &events)
        return !dead
    }

    private mutating func collide(events: inout [Event]) {
        let obstacles = track.obstacles
        while obstacleStart < obstacles.count && obstacles[obstacleStart].s < s - 14 { obstacleStart += 1 }
        var i = obstacleStart
        while i < obstacles.count && obstacles[i].s < s + 14 {
            if !falling && obstacles[i].hits(s: s, u: u, h: h, radius: Game.radius, t: time) {
                dead = true
                events.append(.hit)
                return
            }
            i += 1
        }
        let gems = track.gems
        while gemStart < gems.count && gems[gemStart].s < s - 6 { gemStart += 1 }
        var g = gemStart
        while g < gems.count && gems[g].s < s + 2 {
            if abs(gems[g].s - s) < 1.2 && abs(gems[g].u - u) < 1.2 && !taken.contains(g) {
                taken.insert(g)
                gemsTaken += 1
                events.append(.gem)
            }
            g += 1
        }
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
                    let plan = [(a, 12), (b, 30), (c, 60)]
                    search: for (move, steps) in plan {
                        for _ in 0..<steps {
                            events.removeAll(keepingCapacity: true)
                            sim.step(steer: move, events: &events)
                            if sim.dead || sim.falling { break search }
                            score += 1
                            let row = sim.track.row(at: sim.s + 8)
                            if !row.safe {
                                // Prefer the middle of whichever lane is nearest.
                                var off = abs(sim.u - (row.a.lo + row.a.hi) / 2)
                                if !row.b.isEmpty { off = min(off, abs(sim.u - (row.b.lo + row.b.hi) / 2)) }
                                score -= off * 0.004
                            }
                        }
                    }
                    score += Float(sim.gemsTaken - game.gemsTaken) * 0.5
                    if a == steer { score += 0.3 }
                    if score > best { best = score; steer = a }
                }
            }
        }
        return steer
    }
}
