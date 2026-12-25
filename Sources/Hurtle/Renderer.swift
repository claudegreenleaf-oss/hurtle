import Metal
import QuartzCore
import simd
import HurtleCore

struct Video: Codable, Equatable {
    var bloom = true
    var scale = 1.5        // pixels per point, at most
    var fps = 60
    var particles = 1.0    // 0...1
    var shake = 1.0
    var lens = true        // colour fringing and speed lines
    var calm = false       // fewer flashes
    var showFPS = false
}

private struct Uniforms {
    var viewProj: float4x4
    var invViewProj: float4x4
    var camera, fog, skyTop, skyLow, accent, ball, ballColor, stripe: V4
    var time, world, beat, hue: Float
}

private struct Grade {
    var bloom, chroma, speed, flash, time, desaturate, slow, aspect: Float
    var tint: V4
}

private struct Particle {
    var p: V3, v: V3
    var color: V4
    var size: Float, life: Float, stretch: Float, gravity: Float
    var shard: Bool
}

private struct Ring {
    var p: V3
    var age: Float
    var color: V3
    var size: Float
}

private func noise(_ n: Int) -> Float {
    var x = UInt64(bitPattern: Int64(n)) &* 0x9E37_79B9_7F4A_7C15
    x ^= x >> 29
    x = x &* 0xBF58_476D_1CE4_E5B9
    return Float(x >> 40) / Float(1 << 24)
}

private func blend(_ a: V3, _ b: V3, _ t: Float) -> V3 { a + (b - a) * t }

final class Renderer {
    static let samples = 4
    private static let hdr: MTLPixelFormat = .rg11b10Float
    private static let levels = 4

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let solid, glow, sky, down, upAdd, composite: MTLRenderPipelineState
    private let depthWrite, depthRead, depthNone: MTLDepthStencilState
    private var buffers: [MTLBuffer] = []
    private var frame = 0
    private let inFlight = DispatchSemaphore(value: 2)
    private var msaa: MTLTexture?
    private var depth: MTLTexture?
    private var scene: MTLTexture?
    private var bloom: [MTLTexture] = []

    var video = Video()
    var skin = Progress.skins[0]
    private var particles: [Particle] = []
    private var rings: [Ring] = []
    private var trail: [V3] = []
    private var trailIn: Float = 0
    private var rng = Rng(99)
    private(set) var time: Float = 0
    var flash: Float = 0
    var shake: Float = 0
    private var tint = V4(0, 0, 0, 0)
    private var fov: Float = 68
    private var lightningIn: Float = 2
    private var desaturate: Float = 0
    private var squash: Float = 0
    private var obstacleFrom = 0, itemFrom = 0
    /// Seconds the GPU spent on the last finished frame.
    private(set) var gpuTime: Double = 0

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let lib = try device.makeLibrary(source: shaderSource, options: nil)
            enum Blend { case none, alpha, additive }
            func pipeline(_ vs: String, _ fs: String, _ format: MTLPixelFormat, _ blend: Blend, world: Bool) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = lib.makeFunction(name: vs)
                d.fragmentFunction = lib.makeFunction(name: fs)
                if world {
                    d.rasterSampleCount = Renderer.samples
                    d.depthAttachmentPixelFormat = .depth32Float
                }
                let c = d.colorAttachments[0]!
                c.pixelFormat = format
                if blend != .none {
                    c.isBlendingEnabled = true
                    c.sourceRGBBlendFactor = world ? .sourceAlpha : .one
                    c.destinationRGBBlendFactor = blend == .alpha ? .oneMinusSourceAlpha : .one
                }
                return try device.makeRenderPipelineState(descriptor: d)
            }
            solid = try pipeline("vs", "fs", Renderer.hdr, .alpha, world: true)
            glow = try pipeline("vs", "fs", Renderer.hdr, .additive, world: true)
            sky = try pipeline("skyVS", "skyFS", Renderer.hdr, .none, world: true)
            down = try pipeline("postVS", "downFS", Renderer.hdr, .none, world: false)
            upAdd = try pipeline("postVS", "upFS", Renderer.hdr, .additive, world: false)
            composite = try pipeline("postVS", "compositeFS", .bgra8Unorm, .none, world: false)
        } catch {
            NSLog("shader error: \(error)")
            return nil
        }
        func depthState(_ compare: MTLCompareFunction, _ write: Bool) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: d)!
        }
        depthWrite = depthState(.less, true)
        depthRead = depthState(.less, false)
        depthNone = depthState(.always, false)
        for _ in 0..<2 {
            buffers.append(device.makeBuffer(length: Mesh.capacity * Mesh.stride * 4, options: .storageModeShared)!)
        }
        particles.reserveCapacity(1200)
        trail.reserveCapacity(48)
    }

    /// Off-screen targets for one output size. The multisample and depth buffers
    /// live only on the chip on Apple GPUs, so they take no memory.
    private func targets(_ width: Int, _ height: Int) -> Bool {
        if scene?.width == width && scene?.height == height { return true }
        func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, samples: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, w), height: max(1, h), mipmapped: false)
            if samples > 1 {
                d.textureType = .type2DMultisample
                d.sampleCount = samples
                d.usage = .renderTarget
                d.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
            } else {
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
            }
            return device.makeTexture(descriptor: d)
        }
        msaa = texture(Renderer.hdr, width, height, samples: Renderer.samples)
        depth = texture(.depth32Float, width, height, samples: Renderer.samples)
        scene = texture(Renderer.hdr, width, height, samples: 1)
        bloom = (1...Renderer.levels).compactMap { texture(Renderer.hdr, width >> $0, height >> $0, samples: 1) }
        return msaa != nil && depth != nil && scene != nil && bloom.count == Renderer.levels
    }

    func reset() {
        particles.removeAll(keepingCapacity: true)
        rings.removeAll()
        trail.removeAll(keepingCapacity: true)
        flash = 0; shake = 0; desaturate = 0; squash = 0
        tint = .zero
        obstacleFrom = 0; itemFrom = 0
        fov = 68
    }

    // MARK: effects

    /// Position on the road: distance along, sideways offset, height above.
    private func place(_ track: Track, _ s: Float, _ u: Float, _ h: Float) -> V3 {
        let c = track.centre(at: s)
        let roll = c.twist + c.tilt
        let right = V3(cos(roll), sin(roll), 0), up = V3(-sin(roll), cos(roll), 0)
        return V3(c.x, c.y, -s) + right * u + up * h
    }

    private func spawn(_ p: Particle) {
        if particles.count < Int(1200 * max(0.15, video.particles)) { particles.append(p) }
    }

    func burst(_ game: Game, color: V3, count: Int, force: Float, shards: Bool = false, side: Float = 0) {
        let p = place(game.track, game.s, game.u + side * 0.8, game.h + 0.6)
        for _ in 0..<Int(Float(count) * Float(max(0.3, video.particles))) {
            let v = V3(rng.range(-1, 1) + side, rng.range(-0.3, 1.2), rng.range(-1, 1)) * force + V3(0, 0, -game.speed * (shards ? 0.35 : 0.8))
            spawn(Particle(p: p, v: v, color: V4(color, 1), size: rng.range(0.08, shards ? 0.3 : 0.22),
                           life: rng.range(0.45, shards ? 2.0 : 1.0), stretch: shards ? 0 : 0.02,
                           gravity: shards ? 16 : 6, shard: shards))
        }
    }

    func shockwave(_ game: Game, color: V3, size: Float = 1) {
        rings.append(Ring(p: place(game.track, game.s, game.u, max(0, game.h) + 0.12), age: 0, color: color, size: size))
    }

    /// A coloured glow at the screen edges.
    func pulse(_ color: V3, _ strength: Float) { tint = V4(color, video.calm ? strength * 0.4 : strength) }
    func landed() { squash = 1 }

    private func ambient(_ game: Game, _ dt: Float) {
        let world = game.world
        let accent = world.palette.accent
        let rates: [Float] = [18, 110, 50, 30, 40, 260, 40, 34, 16, 26, 14, 70]
        var n = Int(rates[world.rawValue] * dt * Float(video.particles) + rng.unit())
        while n > 0 {
            n -= 1
            var p = place(game.track, game.s + rng.range(4, 60), rng.range(-18, 18), rng.range(-3, 12))
            var v = V3.zero
            var size: Float = 0.09, life: Float = 2.5, stretch: Float = 0, color = V4(accent * 1.5, 0.75)
            switch world {
            case .glacier: v = [rng.range(-1, 1), -2.5, 0]
            case .tempest: v = [-9, -30, 4]; stretch = 0.05; color = [0.7, 0.8, 1.2, 0.45]; size = 0.04; life = 0.8; p.y += 8
            case .foundry: v = [rng.range(-1, 1), rng.range(2, 6), 0]; color = [2, 0.7, 0.08, 0.9]; p.y -= 7
            case .abyss: v = [0, rng.range(1.5, 3), 0]; size = rng.range(0.08, 0.3); color.w = 0.4; p.y -= 4
            case .dunes: v = [8, 0, 3]; stretch = 0.06
            case .overgrowth: v = [sin(time + p.x) * 1.5, rng.range(-0.3, 0.6), 0]; size = 0.13; color = [1.3, 1.6, 0.4, 0.9]
            case .supernova: v = [0, rng.range(-1, 1), rng.range(18, 34)]; stretch = 0.07; color = [2.2, 1.1, 0.4, 0.8]; life = 1.4
            default: v = [0, rng.range(-0.3, 0.3), 0]
            }
            spawn(Particle(p: p, v: v, color: color, size: size, life: life, stretch: stretch, gravity: 0, shard: false))
        }
    }

    /// Advance the purely visual state.
    func update(_ game: Game, dt: Float) {
        time += dt
        flash = max(0, flash - dt * 2.2)
        shake = max(0, shake - dt * 2.5)
        squash = max(0, squash - dt * 5)
        tint.w = max(0, tint.w - dt * 1.3)
        desaturate += ((game.dead ? 0.55 : 0) - desaturate) * min(1, dt * 2)
        let target: Float = 68 + game.boost * 1.5 + max(0, game.speed - 30) * 0.25 - (game.slow > 0 ? 7 : 0)
        fov += (target - fov) * min(1, dt * 4)
        if game.world == .tempest {
            lightningIn -= dt
            if lightningIn < 0 { flash = video.calm ? 0.08 : 0.45; lightningIn = rng.range(3, 7) }
        }
        ambient(game, dt)

        trailIn -= dt
        if trailIn <= 0 && !game.dead {
            trailIn = 1.0 / 90
            trail.append(place(game.track, game.s - 0.45, game.u, game.h + 0.1))
            if trail.count > 34 { trail.removeFirst() }
        }
        if game.boost > 2 && !game.dead && rng.unit() < 0.8 {
            let p = place(game.track, game.s - 0.5, game.u + rng.range(-0.4, 0.4), game.h + rng.range(0.1, 0.9))
            spawn(Particle(p: p, v: [0, 0, 6], color: V4(game.world.palette.accent * 2, 0.9), size: 0.06, life: 0.35,
                           stretch: 0.05, gravity: 0, shard: false))
        }
        if game.grounded && abs(game.vu) > 6 && !game.dead && rng.unit() < 0.5 {
            let p = place(game.track, game.s, game.u - game.vu * 0.05, 0.1)
            spawn(Particle(p: p, v: [-game.vu * 0.2, rng.range(1, 3), -game.speed * 0.6], color: V4(game.world.palette.road * 2, 1),
                           size: 0.07, life: 0.3, stretch: 0.02, gravity: 12, shard: false))
        }

        var i = 0
        while i < particles.count {
            particles[i].life -= dt
            particles[i].v.y -= particles[i].gravity * dt
            let step = particles[i].v * dt
            particles[i].p += step
            if particles[i].life <= 0 {
                particles[i] = particles[particles.count - 1]
                particles.removeLast()
            } else {
                i += 1
            }
        }
        for k in rings.indices { rings[k].age += dt }
        rings.removeAll { $0.age > 0.6 }
    }

    // MARK: geometry

    private func buildScenery(_ mesh: inout Mesh, _ game: Game, from: Int, to: Int, beat: Float) {
        let track = game.track
        let throb: Float = 1 + 0.07 * pow(1 - beat.truncatingRemainder(dividingBy: 1), 3)
        for i in from..<to where i % 3 == 0 {
            let row = track.rows[i]
            if row.roof { continue }
            let world = World(rawValue: row.zone % World.allCases.count)!
            let pal = world.palette
            let side: Float = (i / 3) % 2 == 0 ? 1 : -1
            let a = noise(i), b = noise(i + 7919), c = noise(i + 104_729)
            let base = V3(row.x + side * (11 + a * 22), row.y, -Float(i) * Track.step)
            let mixed = blend(pal.road, pal.danger, c > 0.7 ? 1 : 0) * 0.65
            let tint = V4(mixed, 1)
            switch world {
            case .neon:
                let h = (3 + b * 14) * (c > 0.5 ? throb : 1)
                mesh.box(base + V3(0, h / 2 - 12, 0), V3(1 + c * 2, 0, 0), V3(0, h / 2 + 5, 0), V3(0, 0, 1 + a * 2), tint)
                if c > 0.8 { mesh.box(base + V3(0, h - 6, 0), V3(0.12, 0, 0), V3(0, 1.6, 0), V3(0, 0, 0.12), V4(pal.accent, 1)) }
            case .glacier:
                mesh.pyramid(base + V3(0, -8, 0), 1.5 + c * 2.5, 6 + b * 12, 3, tint, spin: a * 6, sides: 5)
                mesh.pyramid(base + V3(1.8, -9, 1), 0.7 + c, 3 + b * 5, 2, tint, spin: b * 6, sides: 5)
            case .foundry:
                let h = 6 + b * 9
                mesh.box(base + V3(0, h / 2 - 12, 0), V3(0.9, 0, 0), V3(0, h / 2, 0), V3(0, 0, 0.9), tint)
                mesh.box(base + V3(0, h - 11.6, 0), V3(1.3, 0, 0), V3(0, 0.4, 0), V3(0, 0, 1.3), V4(pal.accent, 1))
                if c > 0.6 {
                    mesh.sprite(base + V3(0, h - 10, 0), V3(2.2, 0, 0), V3(0, 3 + sin(time * 7 + a * 9), 0), V4(1.6, 0.5, 0.05, 0.35))
                }
            case .orbit:
                let p = base + V3(0, -6 + b * 16 + sin(time * 0.5 + a * 6), 0)
                mesh.rock(p, 0.6 + c * 1.8, V4(pal.road * 0.5, 1), axis: simd_normalize(V3(a - 0.5, 1, b - 0.5)), turn: time * (a - 0.5))
            case .abyss:
                var p = base + V3(0, -10, 0)
                for k in 0..<7 {
                    let sway = sin(time * 1.3 + Float(k) * 0.6 + a * 6) * Float(k) * 0.12
                    let q = base + V3(sway, -10 + Float(k + 1) * (1 + b), 0)
                    let wide = V3(0.25, 0, 0), thin = V3(0.2, 0, 0)
                    mesh.quad(p - wide, p + wide, q + thin, q - thin, tint)
                    p = q
                }
                if c > 0.75 {
                    // jellyfish
                    let j = base + V3(-side * 3, 2 + sin(time * 0.8 + a * 9) * 1.5, 0)
                    let body = V4(pal.accent * 0.7, 0.8)
                    mesh.pyramid(j, 0.9, 0.8 + 0.15 * sin(time * 3 + b * 9), 0.05, body, spin: time * 0.2, sides: 7)
                    for k in -1...1 {
                        mesh.box(j + V3(Float(k) * 0.45, -0.8, 0), V3(0.04, 0, 0), V3(0, 0.75, 0), V3(0, 0, 0.04), body)
                    }
                }
            case .tempest:
                mesh.box(base + V3(0, -2, 0), V3(0.18, 0, 0), V3(0, 7 + b * 6, 0), V3(0, 0, 0.18), tint)
                mesh.box(base + V3(0, 3 + b * 6, 0), V3(1.6, 0, 0), V3(0, 0.12, 0), V3(0, 0, 0.12), tint)
                mesh.box(base + V3(0, 1.6 + b * 6, 0), V3(2.2, 0, 0), V3(0, 0.12, 0), V3(0, 0, 0.12), tint)
                if sin(time * 3 + a * 20) > 0.8 {
                    mesh.sprite(base + V3(0, 5.2 + b * 6, 0), V3(1, 0, 0), V3(0, 1, 0), V4(1.5, 1.2, 0.3, 0.7))
                }
            case .dunes:
                mesh.pyramid(base + V3(side * 6, -10, 0), 4 + c * 7, 4 + b * 9, 0.1, tint, spin: 0.78)
            case .overgrowth:
                // giant glowing mushrooms
                let h = 3 + b * 9
                let cap = (1.4 + c * 2.6) * throb
                let top = base + V3(0, -9 + h, 0)
                let stem = 0.3 + c * 0.3
                let capColor = c > 0.5 ? pal.danger : pal.accent * 0.8
                mesh.box(base + V3(0, -11 + h / 2, 0), V3(stem, 0, 0), V3(0, h / 2 + 2, 0), V3(0, 0, stem), V4(pal.road * 0.4, 1))
                mesh.pyramid(top, cap, cap * 0.6, 0.15, V4(capColor, 1), spin: a * 6, sides: 9)
                mesh.sprite(top, V3(cap * 1.6, 0, 0), V3(0, cap, 0), V4(capColor, 0.16))
            case .clockwork:
                let centre = base + V3(0, -3 + b * 9, 0)
                let radius = 2 + c * 3, turn = time * (a - 0.5) * 1.6
                mesh.ring(centre, V3(1, 0, 0), V3(0, 1, 0), radius: radius - 0.5, width: 0.35, tint, segments: 20)
                for k in 0..<10 {
                    let t = turn + Float(k) * .pi / 5
                    let dir = V3(cos(t), sin(t), 0), across = V3(-sin(t), cos(t), 0)
                    mesh.box(centre + dir * radius, dir * 0.45, across * 0.32, V3(0, 0, 0.3), tint)
                }
            case .prism:
                let centre = base + V3(0, b * 8 - 2, 0)
                for k in 0..<3 {
                    let t = time * 0.7 + a * 6 + Float(k) * 2.094
                    let q = t + 2.094, r = (2 + c * 2) * throb
                    let p0 = centre + V3(cos(t), sin(t), 0) * r, p1 = centre + V3(cos(q), sin(q), 0) * r
                    let inner0 = p0 * 0.92 + centre * 0.08, inner1 = p1 * 0.92 + centre * 0.08
                    mesh.quad(p0, p1, inner1, inner0, tint)
                }
            case .void:
                let e = 0.4 + c * 1.4
                let t = time * (a - 0.5) + b * 6
                mesh.box(base + V3(0, -8 + b * 18, 0), V3(cos(t), sin(t), 0) * e, V3(-sin(t), cos(t), 0) * e, V3(0, 0, e),
                         V4(0.3, 0.3, 0.36, 1))
            case .supernova:
                // broken monoliths tumbling
                let p = base + V3(side * 2, -6 + b * 16 + sin(time * 0.7 + a * 6) * 1.5, 0)
                let t = time * (c - 0.5) * 0.9 + a * 6
                mesh.box(p, V3(cos(t), sin(t), 0) * (0.5 + c), V3(-sin(t), cos(t), 0) * (2 + a * 3), V3(0, 0, 0.5), tint)
            }
        }
    }

    private func buildRoad(_ mesh: inout Mesh, _ game: Game, from: Int, to: Int) {
        let track = game.track
        let here = game.s / Track.step
        for i in from..<to {
            let row = track.rows[i], next = track.rows[i + 1]
            let world = World(rawValue: row.zone % World.allCases.count)!
            let pal = world.palette
            let s0 = Float(i) * Track.step, s1 = s0 + Track.step
            // In the void the road rises into place; in the dunes it crumbles away behind.
            // Computed per end of the slab, so neighbouring slabs stay joined.
            func drop(_ at: Float) -> Float {
                if world == .void { return max(0, at - here - 22) * 0.9 }
                if world == .dunes { let back = max(0, here - at - 2); return back * back * 0.35 }
                return 0
            }
            let sink = drop(Float(i)), sink1 = drop(Float(i + 1))
            let color = V4(pal.road, 1)

            func deck(_ lane: Lane, _ ahead: Lane) {
                if lane.isEmpty { return }
                let n = ahead.isEmpty ? lane : ahead
                let a = place(track, s0, lane.lo, -sink), b = place(track, s0, lane.hi, -sink)
                let c = place(track, s1, n.hi, -sink1), d = place(track, s1, n.lo, -sink1)
                let w0 = lane.hi - lane.lo, w1 = n.hi - n.lo
                let mode: Shade = row.boost ? .boost : .floor
                func v(_ p: V3, _ l: Float, _ r: Float, _ u: Float, _ s: Float) {
                    mesh.add(p, color, SIMD2(l, r), SIMD2(u, s), mode)
                }
                // Two halves, so "distance to the nearer edge" stays exact.
                let m0 = (a + b) / 2, m1 = (c + d) / 2
                let c0 = lane.mid, c1 = n.mid
                v(a, 0, w0, lane.lo, s0); v(m0, w0 / 2, w0 / 2, c0, s0); v(m1, w1 / 2, w1 / 2, c1, s1)
                v(a, 0, w0, lane.lo, s0); v(m1, w1 / 2, w1 / 2, c1, s1); v(d, 0, w1, n.lo, s1)
                v(m0, w0 / 2, w0 / 2, c0, s0); v(b, w0, 0, lane.hi, s0); v(c, w1, 0, n.hi, s1)
                v(m0, w0 / 2, w0 / 2, c0, s0); v(c, w1, 0, n.hi, s1); v(m1, w1 / 2, w1 / 2, c1, s1)
                // Sides of the slab.
                let thick = (place(track, s0, 0, -1) - place(track, s0, 0, 0)) * 0.6
                let side = V4(pal.road * 0.28, 1)
                mesh.quad(a, d, d + thick, a + thick, side)
                mesh.quad(b, c, c + thick, b + thick, side)
            }
            deck(row.a, next.a)
            deck(row.b, next.b)

            if row.roof {
                // Hexagonal ribs that light up in turn.
                if i % 3 == 0 {
                    let w = row.a.hi
                    let hex: [(Float, Float)] = [(-w, 0), (-w - 2, 3), (-w, 6), (w, 6), (w + 2, 3), (w, 0)]
                    let wave: Float = 0.5 + 0.5 * sin(Float(i) * 0.33 - time * 6)
                    let lit: Float = 0.55 + 0.75 * pow(wave, 4)
                    let back = V3(0, 0, -0.35)
                    for k in 0..<5 {
                        let a = place(track, s0, hex[k].0, hex[k].1 - sink), b = place(track, s0, hex[k + 1].0, hex[k + 1].1 - sink)
                        mesh.quad(a, b, b + back, a + back, V4(pal.road * lit, 1))
                    }
                }
            } else if row.walls && row.a.hi > row.a.lo {
                for u in [row.a.lo, row.a.hi] {
                    mesh.quad(place(track, s0, u, 0.5), place(track, s1, u, 0.5),
                              place(track, s1, u, 0.66), place(track, s0, u, 0.66), V4(pal.road * 0.55, 0.8), .flat)
                }
            }
            if row.portal {
                let c = place(track, s0, 0, 2.5)
                for k in 0..<3 {
                    mesh.ring(c + V3(0, 0, Float(k) * -1.2), V3(1, 0, 0), V3(0, 1, 0), radius: 8 + Float(k) * 1.4, width: 0.45,
                              V4(pal.accent * 1.8, 1), segments: 28, spin: time * (k % 2 == 0 ? 0.8 : -1.1), dashed: k > 0)
                }
            }
        }
    }

    /// Index of the first entry at or beyond `limit`, continuing from last frame's answer.
    private func start(_ index: inout Int, _ count: Int, _ limit: Float, _ s: (Int) -> Float) -> Int {
        index = min(index, count)
        while index < count && s(index) < limit { index += 1 }
        while index > 0 && s(index - 1) >= limit { index -= 1 }
        return index
    }

    private func buildObjects(_ mesh: inout Mesh, _ game: Game, beat: Float) {
        let track = game.track
        let obstacles = track.obstacles
        var i = start(&obstacleFrom, obstacles.count, game.s - 14) { obstacles[$0].s }
        while i < obstacles.count && obstacles[i].s < game.s + 180 {
            let o = obstacles[i]
            i += 1
            let world = World(rawValue: o.zone % World.allCases.count)!
            let pal = world.palette
            let color = V4(pal.danger, 1), accent = V4(pal.accent, 1)
            let c = track.centre(at: o.s)
            let roll = c.twist + c.tilt
            let right = V3(cos(roll), sin(roll), 0), up = V3(-sin(roll), cos(roll), 0), fwd = V3(0, 0, -1)
            let (slab, second) = o.slabs(at: game.time, player: game.s)

            func block(_ b: Slab, _ color: V4) {
                let h = b.top - b.bottom
                if h < 0.05 || b.halfW < 0.05 { return }
                mesh.box(place(track, b.s, b.u, b.bottom + h / 2), right * b.halfW, up * (h / 2), fwd * b.halfL, color)
            }
            func marker(_ b: Slab, _ color: V4) {
                mesh.quad(place(track, b.s - b.halfL, b.u - b.halfW, 0.03), place(track, b.s - b.halfL, b.u + b.halfW, 0.03),
                          place(track, b.s + b.halfL, b.u + b.halfW, 0.03), place(track, b.s + b.halfL, b.u - b.halfW, 0.03), color)
            }

            switch o.kind {
            case .block:
                block(slab, color)
            case .slider:
                block(slab, color)
                mesh.box(place(track, o.s, o.u, 0.08), right * (o.amp + o.halfW), up * 0.04, fwd * 0.08, V4(pal.danger * 0.6, 1))
            case .piston:
                marker(slab, V4(pal.danger * 0.75, 1))
                block(slab, color)
            case .spinner:
                let t = o.angle(at: game.time)
                let along = right * cos(t) + fwd * sin(t), across = right * -sin(t) + fwd * cos(t)
                let at = place(track, o.s, o.u, 0.6)
                mesh.box(at, along * o.halfW, up * 0.42, across * o.halfL, color)
                mesh.box(at, right * 0.32, up * 0.8, fwd * 0.32, accent)
                for e in [-o.halfW, o.halfW] {
                    mesh.sprite(at + along * e, V3(0.9, 0, 0), V3(0, 0.9, 0), V4(pal.danger * 1.5, 0.5))
                }
            case .hammer:
                let pivot = place(track, o.s, o.u, 9)
                let weight = place(track, o.s, slab.u, (slab.top + slab.bottom) / 2)
                let rope = weight - pivot
                let half = rope / 2
                let across = simd_normalize(simd_cross(fwd, rope)) * 0.09
                mesh.box(pivot + half, across, half, fwd * 0.09, accent)
                mesh.box(weight, right * slab.halfW, up * 0.8, fwd * slab.halfL, color)
                mesh.box(pivot, right * 0.45, up * 0.3, fwd * 0.45, accent)
                let frameColor = V4(pal.road * 0.6, 1)
                for e: Float in [-1, 1] {
                    mesh.box(place(track, o.s, e * (o.amp + 1.4), 4.5), right * 0.14, up * 4.5, fwd * 0.14, frameColor)
                }
                mesh.box(pivot + up * 0.2, right * (o.amp + 1.4), up * 0.14, fwd * 0.14, frameColor)
            case .laser:
                for e: Float in [-1, 1] {
                    mesh.box(place(track, o.s, o.u + e * o.halfW, 0.75), right * 0.14, up * 0.75, fwd * 0.2, color)
                }
                if slab.top > 0.2 {
                    for y: Float in [0.45, 1.0] {
                        mesh.box(place(track, o.s, o.u, y), right * o.halfW, up * 0.05, fwd * 0.05, V4(pal.danger * 2.2, 1))
                    }
                    mesh.sprite(place(track, o.s, o.u, 0.7), right * (o.halfW * 1.15), up, V4(pal.danger, 0.3))
                } else if sin(o.angle(at: game.time + 0.45)) > -0.1 && Int(game.time * 14) % 2 == 0 {
                    // about to fire: a thin flickering warning line
                    mesh.box(place(track, o.s, o.u, 0.45), right * o.halfW, up * 0.015, fwd * 0.015, accent)
                }
            case .boulder:
                let at = place(track, slab.s, o.u, o.halfW)
                mesh.rock(at, o.halfW * 1.08, color, axis: right, turn: -slab.s / o.halfW)
                marker(Slab(s: slab.s, u: o.u, halfW: o.halfW * 0.7, halfL: o.halfW * 0.7, bottom: 0, top: 0), V4(pal.danger * 0.25, 1))
            case .shutter:
                block(slab, color)
                if let second {
                    block(second, color)
                    // bright posts on the edges of the gap
                    let edges: [(Float, Float)] = [(slab.u + slab.halfW, slab.halfW), (second.u - second.halfW, second.halfW)]
                    for (edge, width) in edges where width > 0.1 {
                        mesh.box(place(track, o.s, edge, 1.25), right * 0.08, up * 1.3, fwd * (o.halfL + 0.08), V4(pal.accent * 1.8, 1))
                    }
                }
            case .bumper:
                let throb: Float = 1 + 0.14 * pow(1 - beat.truncatingRemainder(dividingBy: 1), 3)
                mesh.box(place(track, o.s, o.u, 0.3), right * 0.22, up * 0.3, fwd * 0.22, V4(pal.road * 0.6, 1))
                mesh.pyramid(place(track, o.s, o.u, 0.62), o.halfW * 1.25 * throb, 0.55 * throb, 0.12, V4(pal.danger * 1.3, 1),
                             spin: o.s, sides: 10)
                mesh.sprite(place(track, o.s, o.u, 0.8), V3(1.6, 0, 0), V3(0, 1.2, 0), V4(pal.danger, 0.22))
            case .faller:
                // a shadow shows where it will land
                if slab.bottom > 0.1 {
                    marker(slab, V4(pal.danger * (0.25 + 0.2 * sin(game.time * 12)), 1))
                    mesh.sprite(place(track, o.s, o.u, slab.bottom + 2.5), V3(0.5, 0, 0), V3(0, 2.6, 0), V4(pal.danger * 1.5, 0.35))
                }
                block(slab, color)
            }
        }

        let items = track.items
        var k = start(&itemFrom, items.count, game.s - 5) { items[$0].s }
        while k < items.count && items[k].s < game.s + 130 {
            let item = items[k]
            k += 1
            if game.isTaken(k - 1) { continue }
            var at = place(track, item.s, item.u, 0.8 + sin(time * 4 + item.s) * 0.12)
            if item.kind == .gem {
                if game.magnet > 0 && item.s - game.s < 9 {
                    let pull = max(0, 1 - (item.s - game.s) / 9)
                    let ball = place(track, game.s, game.u, game.h + 0.6)
                    at += (ball - at) * pull
                }
                mesh.pyramid(at, 0.3, 0.46, 0.46, V4(1.1, 0.85, 0.2, 1), spin: time * 3 + item.s)
                mesh.sprite(at, V3(0.75, 0, 0), V3(0, 0.75, 0), V4(1.2, 0.8, 0.2, 0.28))
            } else {
                powerIcon(&mesh, item.kind, at + V3(0, 0.25, 0))
            }
        }
    }

    static func powerColor(_ kind: Item.Kind) -> V3 {
        switch kind {
        case .gem: return V3(1, 0.82, 0.25)
        case .shield: return V3(0.3, 0.65, 1.3)
        case .magnet: return V3(1.3, 0.2, 0.25)
        case .slow: return V3(0.3, 1.2, 1.1)
        case .ghost: return V3(0.9, 0.8, 1.3)
        case .double: return V3(1.3, 0.75, 0.1)
        }
    }

    private func powerIcon(_ mesh: inout Mesh, _ kind: Item.Kind, _ at: V3) {
        let color = Renderer.powerColor(kind)
        let c = V4(color, 1)
        let spin = time * 2
        let x = V3(cos(spin), 0, sin(spin)), y = V3(0, 1, 0), z = V3(0, 0, 0.11)
        mesh.sprite(at, V3(2, 0, 0), V3(0, 2, 0), V4(color, 0.35))
        mesh.ring(at, x, y, radius: 0.82, width: 0.12, c, segments: 20)
        switch kind {
        case .shield: mesh.pyramid(at + V3(0, 0.05, 0), 0.42, 0.35, 0.55, c, spin: spin, sides: 6)
        case .magnet:
            for e: Float in [-1, 1] { mesh.box(at + x * (e * 0.3), x * 0.11, y * 0.38, z, c) }
            mesh.box(at - y * 0.38, x * 0.4, y * 0.12, z, c)
        case .slow:
            mesh.pyramid(at + V3(0, 0.45, 0), 0.34, 0.05, 0.45, c, spin: spin)
            mesh.pyramid(at - V3(0, 0.45, 0), 0.34, 0.45, 0.05, c, spin: spin)
        case .ghost: mesh.rock(at, 0.4, V4(color, 0.65), axis: y, turn: spin)
        case .double:
            mesh.pyramid(at + x * 0.22, 0.25, 0.4, 0.4, c, spin: spin)
            mesh.pyramid(at - x * 0.22, 0.25, 0.4, 0.4, c, spin: -spin)
        case .gem: break
        }
    }

    private func buildBall(_ mesh: inout Mesh, _ game: Game) {
        if game.dead && !game.falling { return }
        let c = game.track.centre(at: game.s)
        let roll = c.twist + c.tilt
        let up = V3(-sin(roll), cos(roll), 0)
        let right = V3(cos(roll), sin(roll), 0)
        // squash on landing
        let flat: Float = 1 - 0.28 * squash, wide: Float = 1 + 0.18 * squash
        let centre = place(game.track, game.s, game.u, game.h + Game.radius * flat)
        let spin = simd_quatf(angle: -game.roll, axis: V3(1, 0, 0))
        let light = simd_normalize(up * 1.1 + V3(-0.45, 0, 0.7))
        let toEye = simd_normalize(up * 0.4 + V3(0, 0, 1))
        let flicker = game.ghost < 1.2 && Int(game.time * 10) % 2 == 0
        let alpha: Float = game.ghost > 0 ? (flicker ? 0.85 : 0.4) : 1
        let color = V4(skin.color, alpha)
        let lat = 18, lon = 28
        func vertex(_ i: Int, _ j: Int) {
            let a = Float(i) / Float(lat) * .pi - .pi / 2, b = Float(j) / Float(lon) * 2 * .pi
            // poles on the rolling axis, so the pattern tumbles
            let local = spin.act(V3(sin(a), cos(a) * cos(b), cos(a) * sin(b)))
            let n = right * local.x + up * local.y + V3(0, 0, local.z)
            let vertical = simd_dot(n, up)
            let flattened = (n - up * vertical) * wide + up * (vertical * flat)
            mesh.add(centre + flattened * Game.radius, color,
                     SIMD2(max(0, simd_dot(n, light)), 1 - abs(simd_dot(n, toEye))),
                     SIMD2(Float(j) / Float(lon), Float(i) / Float(lat)), .ball)
        }
        for i in 0..<lat {
            for j in 0..<lon {
                vertex(i, j); vertex(i + 1, j); vertex(i + 1, j + 1)
                vertex(i, j); vertex(i + 1, j + 1); vertex(i, j + 1)
            }
        }
    }

    private func buildGlow(_ mesh: inout Mesh, _ game: Game, right: V3, top: V3, eye: V3) {
        let pal = game.world.palette
        if trail.count > 2 && !game.dead {
            let base = skin.pattern == 3 ? V3(0.9, 0.9, 0.9) : skin.color
            let color = V4(blend(base, pal.accent, 0.3), game.boost > 1 ? 0.85 : 0.45)
            for i in 1..<trail.count {
                let a = trail[i - 1], b = trail[i]
                let direction = b - a + V3(0, 0, -0.001)
                let side = simd_normalize(simd_cross(direction, eye - b))
                let f0 = Float(i - 1) / Float(trail.count), f1 = Float(i) / Float(trail.count)
                let w0 = side * (0.34 * f0), w1 = side * (0.34 * f1)
                func v(_ p: V3, _ f: Float, _ e: Float) { mesh.add(p, color, .zero, SIMD2(f, e), .ribbon) }
                v(a - w0, f0, -1); v(a + w0, f0, 1); v(b + w1, f1, 1)
                v(a - w0, f0, -1); v(b + w1, f1, 1); v(b - w1, f1, -1)
            }
        }
        if !game.dead {
            let centre = place(game.track, game.s, game.u, game.h + Game.radius)
            mesh.sprite(centre, right * 1.5, top * 1.5, V4(skin.color, 0.13))
            if game.shield {
                mesh.ring(centre, right, top, radius: 0.86 + 0.03 * sin(time * 5), width: 0.07, V4(0.5, 1.1, 2.2, 0.85), segments: 32)
                mesh.sprite(centre, right * 1.5, top * 1.5, V4(0.2, 0.5, 1.4, 0.2))
            }
            if game.magnet > 0 {
                for k in 0..<2 {
                    let phase = (time * 2 + Float(k) * 0.5).truncatingRemainder(dividingBy: 1)
                    mesh.ring(centre, V3(1, 0, 0), V3(0, 0, 1), radius: 2.6 - phase * 1.6, width: 0.05, V4(1.8, 0.3, 0.3, 0.6), segments: 28)
                }
            }
        }
        for r in rings {
            let f = r.age / 0.6
            mesh.ring(r.p, V3(1, 0, 0), V3(0, 0, 1), radius: 0.4 + f * 5 * r.size, width: 0.4 * (1 - f) + 0.02,
                      V4(r.color * 1.6, (1 - f) * 0.9), segments: 36)
        }
        for p in particles where !p.shard {
            var color = p.color
            color.w *= min(1, p.life * 2.5)
            let y = p.stretch > 0 ? p.v * p.stretch : top * p.size
            mesh.sprite(p.p, right * p.size, y, color)
        }
    }

    // MARK: frame

    /// Draws one frame into `target` (bgra8). Pass `present` to show it on screen.
    @discardableResult
    func render(_ game: Game, into target: MTLTexture, present: MTLDrawable?, beat: Float) -> MTLCommandBuffer? {
        inFlight.wait()
        guard targets(target.width, target.height), let commands = queue.makeCommandBuffer(),
              let msaa, let depth, let sceneTexture = scene else { inFlight.signal(); return nil }
        let buffer = buffers[frame % 2]
        frame += 1

        let c = game.track.centre(at: game.s)
        let lean = -game.vu * 0.006 * Float(video.shake)
        let roll = c.twist + c.tilt * 0.6 + lean
        let up = V3(-sin(roll), cos(roll), 0)
        let camH = max(-1.5, game.h * 0.55)
        var eye = place(game.track, max(0, game.s - (game.dead ? 8.5 : 7)), game.u * 0.7, 3.3 + camH)
        let goal = place(game.track, game.s + 9, game.u * 0.42, 0.7 + camH * 0.5)
        eye += V3(sin(time * 61), sin(time * 47), 0) * (shake * 0.3 * Float(video.shake))
        let aspect = Float(target.width) / Float(max(1, target.height))
        // Keep the road in view on tall windows too.
        let vertical = 2 * atan(tan(fov * .pi / 360) * max(1, 1.4 / aspect))
        let viewProj = perspective(vertical, aspect, 0.2, 700) * lookAt(eye, goal, up)

        let pal = game.world.palette
        let ballHeight: Float = game.falling || game.dead ? 99 : game.h
        var uniforms = Uniforms(
            viewProj: viewProj, invViewProj: viewProj.inverse,
            camera: V4(eye, 1), fog: V4(pal.fog, 1), skyTop: V4(pal.top, 1), skyLow: V4(pal.low, 1), accent: V4(pal.accent, 1),
            ball: V4(game.u, game.s, ballHeight, Game.radius),
            ballColor: V4(skin.color, Float(skin.pattern)), stripe: V4(skin.stripe, 1),
            time: time, world: Float(game.world.rawValue), beat: beat,
            hue: game.world == .prism ? time * 0.45 : 0)

        var mesh = Mesh(data: buffer.contents().bindMemory(to: Float.self, capacity: Mesh.capacity * Mesh.stride))
        let from = max(0, game.track.rowIndex(game.s) - 8)
        let to = min(game.track.rows.count - 1, from + 98)
        buildRoad(&mesh, game, from: from, to: to)
        buildScenery(&mesh, game, from: from, to: to, beat: beat)
        buildObjects(&mesh, game, beat: beat)
        buildBall(&mesh, game)
        for p in particles where p.shard {
            var color = p.color
            color.w = min(1, p.life * 2)
            mesh.pyramid(p.p, p.size * 0.8, p.size, p.size * 0.5, color, spin: p.life * 11 + p.size * 40, sides: 3)
        }
        let opaque = mesh.count

        let forward = simd_normalize(goal - eye)
        let right = simd_normalize(simd_cross(forward, up))
        let top = simd_cross(right, forward)
        buildGlow(&mesh, game, right: right, top: top, eye: eye)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = msaa
        pass.colorAttachments[0].resolveTexture = sceneTexture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        if let e = commands.makeRenderCommandEncoder(descriptor: pass) {
            e.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            e.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            e.setRenderPipelineState(sky)
            e.setDepthStencilState(depthNone)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.setVertexBuffer(buffer, offset: 0, index: 0)
            e.setRenderPipelineState(solid)
            e.setDepthStencilState(depthWrite)
            if opaque > 0 { e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: opaque) }
            e.setRenderPipelineState(glow)
            e.setDepthStencilState(depthRead)
            if mesh.count > opaque { e.drawPrimitives(type: .triangle, vertexStart: opaque, vertexCount: mesh.count - opaque) }
            e.endEncoding()
        }

        func fullscreen(_ pipeline: MTLRenderPipelineState, into: MTLTexture, load: MTLLoadAction,
                        _ configure: (MTLRenderCommandEncoder) -> Void) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = into
            d.colorAttachments[0].loadAction = load
            d.colorAttachments[0].storeAction = .store
            guard let e = commands.makeRenderCommandEncoder(descriptor: d) else { return }
            e.setRenderPipelineState(pipeline)
            configure(e)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        if video.bloom {
            for level in 0..<Renderer.levels {
                var threshold: Float = level == 0 ? 0.85 : 0
                fullscreen(down, into: bloom[level], load: .dontCare) { e in
                    e.setFragmentTexture(level == 0 ? sceneTexture : bloom[level - 1], index: 0)
                    e.setFragmentBytes(&threshold, length: 4, index: 0)
                }
            }
            for level in stride(from: Renderer.levels - 2, through: 0, by: -1) {
                fullscreen(upAdd, into: bloom[level], load: .load) { $0.setFragmentTexture(bloom[level + 1], index: 0) }
            }
        }
        let fast = max(0, min(1, (game.speed - 31) / 16))
        let fringe = min(1.6, game.boost * 0.09 + shake * 1.2 + (game.slow > 0 ? 0.6 : 0))
        var grade = Grade(bloom: video.bloom ? 0.42 : 0, chroma: video.lens ? fringe : 0,
                          speed: video.lens && !game.dead ? fast : 0,
                          flash: flash * (video.calm ? 0.2 : 0.55), time: time, desaturate: desaturate,
                          slow: game.slow > 0 ? min(1, game.slow) : 0, aspect: aspect, tint: tint)
        fullscreen(composite, into: target, load: .dontCare) { e in
            e.setFragmentTexture(sceneTexture, index: 0)
            e.setFragmentTexture(bloom[0], index: 1)
            e.setFragmentBytes(&grade, length: MemoryLayout<Grade>.stride, index: 0)
        }

        let semaphore = inFlight
        commands.addCompletedHandler { [weak self] done in
            let spent = done.gpuEndTime - done.gpuStartTime
            DispatchQueue.main.async { self?.gpuTime = spent }
            semaphore.signal()
        }
        if let present { commands.present(present) }
        commands.commit()
        return commands
    }
}

private func perspective(_ fovy: Float, _ aspect: Float, _ near: Float, _ far: Float) -> float4x4 {
    let y = 1 / tan(fovy / 2), z = far / (near - far)
    return float4x4(columns: (V4(y / aspect, 0, 0, 0), V4(0, y, 0, 0), V4(0, 0, z, -1), V4(0, 0, z * near, 0)))
}

private func lookAt(_ eye: V3, _ target: V3, _ up: V3) -> float4x4 {
    let z = simd_normalize(eye - target), x = simd_normalize(simd_cross(up, z)), y = simd_cross(z, x)
    return float4x4(columns: (V4(x.x, y.x, z.x, 0), V4(x.y, y.y, z.y, 0), V4(x.z, y.z, z.z, 0),
                              V4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)))
}
