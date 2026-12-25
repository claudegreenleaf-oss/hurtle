import Metal
import QuartzCore
import simd
import HurtleCore

typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>

struct Palette { var top, low, fog, road, danger, accent: V3 }

extension World {
    var palette: Palette {
        func p(_ a: V3, _ b: V3, _ c: V3, _ d: V3, _ e: V3, _ f: V3) -> Palette {
            Palette(top: a, low: b, fog: c, road: d, danger: e, accent: f)
        }
        switch self {
        case .neon: return p([0.02, 0.01, 0.09], [0.20, 0.03, 0.28], [0.10, 0.02, 0.18], [0.10, 0.95, 0.90], [1.0, 0.16, 0.42], [1.0, 0.85, 0.2])
        case .glacier: return p([0.03, 0.10, 0.22], [0.35, 0.55, 0.70], [0.25, 0.43, 0.58], [0.70, 0.92, 1.0], [0.20, 0.30, 0.95], [1.0, 1.0, 1.0])
        case .foundry: return p([0.05, 0.01, 0.01], [0.25, 0.07, 0.02], [0.17, 0.05, 0.02], [1.0, 0.55, 0.12], [1.0, 0.90, 0.20], [1.0, 0.35, 0.05])
        case .orbit: return p([0.0, 0.0, 0.015], [0.01, 0.02, 0.07], [0.01, 0.015, 0.05], [0.55, 0.62, 1.0], [1.0, 0.45, 0.15], [0.6, 0.9, 1.0])
        case .abyss: return p([0.0, 0.16, 0.20], [0.0, 0.03, 0.07], [0.0, 0.07, 0.10], [0.15, 1.0, 0.62], [1.0, 0.35, 0.60], [0.6, 1.0, 1.0])
        case .tempest: return p([0.04, 0.05, 0.09], [0.14, 0.16, 0.22], [0.10, 0.12, 0.17], [0.72, 0.70, 1.0], [1.0, 0.75, 0.10], [0.8, 0.85, 1.0])
        case .dunes: return p([0.16, 0.08, 0.25], [0.95, 0.45, 0.22], [0.62, 0.30, 0.22], [1.0, 0.78, 0.40], [0.10, 0.85, 0.75], [1.0, 0.9, 0.6])
        case .clockwork: return p([0.07, 0.05, 0.03], [0.22, 0.15, 0.07], [0.14, 0.10, 0.05], [0.95, 0.72, 0.30], [0.95, 0.20, 0.12], [0.4, 0.9, 0.7])
        case .prism: return p([0.05, 0.0, 0.10], [0.14, 0.02, 0.16], [0.08, 0.01, 0.12], [1.0, 0.35, 0.75], [0.95, 0.95, 0.30], [0.3, 0.9, 1.0])
        case .void: return p([0.0, 0.0, 0.0], [0.02, 0.02, 0.025], [0.0, 0.0, 0.0], [0.92, 0.94, 0.96], [1.0, 0.10, 0.12], [0.9, 0.9, 1.0])
        }
    }
}

private struct Uniforms {
    var viewProj: float4x4
    var invViewProj: float4x4
    var camera, fog, skyTop, skyLow, accent: V4
    var time, world, flash, fade: Float
}

private enum Mode: Float { case flat = 0, floor, solid, glow, boost, ball }

/// Writes vertices straight into a shared GPU buffer; nothing is allocated per frame.
private struct Mesh {
    static let stride = 12
    static let capacity = 60_000
    var data: UnsafeMutablePointer<Float>
    var count = 0

    mutating func add(_ p: V3, _ c: V4, _ edge: SIMD2<Float>, _ st: SIMD2<Float>, _ mode: Mode) {
        if count >= Mesh.capacity { return }
        let o = data + count * Mesh.stride
        o[0] = p.x; o[1] = p.y; o[2] = p.z
        o[3] = c.x; o[4] = c.y; o[5] = c.z; o[6] = c.w
        o[7] = edge.x; o[8] = edge.y
        o[9] = st.x; o[10] = st.y
        o[11] = mode.rawValue
        count += 1
    }

    /// A quad a-b-c-d (in order round the edge) with a lit border.
    mutating func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3, _ color: V4, _ mode: Mode = .solid) {
        let w = simd_length(b - a), h = simd_length(d - a)
        let pa = SIMD2<Float>(0, 0), pb = SIMD2<Float>(w, 0), pc = SIMD2<Float>(w, h), pd = SIMD2<Float>(0, h)
        func v(_ p: V3, _ q: SIMD2<Float>) {
            // edge distance: nearest of left/right and nearest of top/bottom
            add(p, color, SIMD2(min(q.x, w - q.x), min(q.y, h - q.y)), q, mode)
        }
        // Split at the centre so the border distance interpolates correctly.
        let mid = (a + b + c + d) / 4
        let pm = SIMD2<Float>(w / 2, h / 2)
        for (p0, q0, p1, q1) in [(a, pa, b, pb), (b, pb, c, pc), (c, pc, d, pd), (d, pd, a, pa)] {
            v(p0, q0); v(p1, q1); v(mid, pm)
        }
    }

    /// Box from a centre and three half-axes.
    mutating func box(_ c: V3, _ x: V3, _ y: V3, _ z: V3, _ color: V4) {
        for (n, a, b) in [(x, y, z), (-x, z, y), (y, z, x), (-y, x, z), (z, x, y), (-z, y, x)] {
            let m = c + n
            quad(m - a - b, m + a - b, m + a + b, m - a + b, color)
        }
    }

    mutating func pyramid(_ c: V3, _ r: Float, _ up: Float, _ down: Float, _ color: V4, spin: Float) {
        var ring: [V3] = []
        ring.reserveCapacity(4)
        for k in 0..<4 {
            let a = spin + Float(k) * .pi / 2
            ring.append(c + V3(cos(a) * r, 0, sin(a) * r))
        }
        for k in 0..<4 {
            let a = ring[k], b = ring[(k + 1) % 4]
            for tip in [c + V3(0, up, 0), c - V3(0, down, 0)] {
                add(a, color, SIMD2(0, 1), .zero, .solid)
                add(b, color, SIMD2(0, 1), .zero, .solid)
                add(tip, color, SIMD2(1, 0), .zero, .solid)
            }
        }
    }

    mutating func sprite(_ p: V3, _ right: V3, _ up: V3, _ color: V4) {
        let corners: [(Float, Float)] = [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]
        for (x, y) in corners {
            add(p + right * x + up * y, color, SIMD2(1, 1), SIMD2(x, y), .glow)
        }
    }
}

private struct Particle {
    var p: V3, v: V3
    var color: V4
    var size: Float, life: Float, stretch: Float
}

private func noise(_ n: Int) -> Float {
    var x = UInt64(bitPattern: Int64(n)) &* 0x9E37_79B9_7F4A_7C15
    x ^= x >> 29
    x = x &* 0xBF58_476D_1CE4_E5B9
    return Float(x >> 40) / Float(1 << 24)
}

final class Renderer {
    static let samples = 4
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let solid, glow, sky: MTLRenderPipelineState
    private let depthWrite, depthRead, depthNone: MTLDepthStencilState
    private var buffers: [MTLBuffer] = []
    private var frame = 0
    private var msaa: (colour: MTLTexture, depth: MTLTexture)?
    private let inFlight = DispatchSemaphore(value: 3)

    private var particles: [Particle] = []
    private var rng = Rng(99)
    private var time: Float = 0
    var flash: Float = 0
    var shake: Float = 0
    private var fov: Float = 68
    private var lightningIn: Float = 2

    init?(pixelFormat: MTLPixelFormat) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do {
            let lib = try device.makeLibrary(source: shaderSource, options: nil)
            func pipeline(_ vs: String, _ fs: String, additive: Bool) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = lib.makeFunction(name: vs)
                d.fragmentFunction = lib.makeFunction(name: fs)
                d.rasterSampleCount = Renderer.samples
                d.depthAttachmentPixelFormat = .depth32Float
                let c = d.colorAttachments[0]!
                c.pixelFormat = pixelFormat
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .sourceAlpha
                c.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try device.makeRenderPipelineState(descriptor: d)
            }
            solid = try pipeline("vs", "fs", additive: false)
            glow = try pipeline("vs", "fs", additive: true)
            sky = try pipeline("skyVS", "skyFS", additive: false)
        } catch {
            NSLog("shader error: \(error)")
            return nil
        }
        func depth(_ compare: MTLCompareFunction, _ write: Bool) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: d)!
        }
        depthWrite = depth(.less, true)
        depthRead = depth(.less, false)
        depthNone = depth(.always, false)
        for _ in 0..<3 {
            buffers.append(device.makeBuffer(length: Mesh.capacity * Mesh.stride * 4, options: .storageModeShared)!)
        }
        particles.reserveCapacity(900)
    }

    /// A pass that draws into `target`. On Apple GPUs the anti-aliasing and depth
    /// buffers live only on the chip, so they take no memory.
    func pass(into target: MTLTexture) -> MTLRenderPassDescriptor? {
        if msaa?.colour.width != target.width || msaa?.colour.height != target.height {
            func texture(_ format: MTLPixelFormat) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: target.width,
                                                                 height: target.height, mipmapped: false)
                d.textureType = .type2DMultisample
                d.sampleCount = Renderer.samples
                d.usage = .renderTarget
                d.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
                return device.makeTexture(descriptor: d)
            }
            guard let colour = texture(target.pixelFormat), let depth = texture(.depth32Float) else { return nil }
            msaa = (colour, depth)
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = msaa?.colour
        pass.colorAttachments[0].resolveTexture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = msaa?.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        return pass
    }

    func reset() {
        particles.removeAll(keepingCapacity: true)
        flash = 0
        shake = 0
    }

    /// Position on the road: distance along, sideways offset, height above.
    private func place(_ track: Track, _ s: Float, _ u: Float, _ h: Float) -> V3 {
        let c = track.centre(at: s)
        let roll = c.twist + c.tilt
        let right = V3(cos(roll), sin(roll), 0), up = V3(-sin(roll), cos(roll), 0)
        return V3(c.x, c.y, -s) + right * u + up * h
    }

    func burst(_ game: Game, color: V3, count: Int, force: Float) {
        let p = place(game.track, game.s, game.u, game.h + 0.6)
        for _ in 0..<count {
            let v = V3(rng.range(-1, 1), rng.range(-0.4, 1.2), rng.range(-1, 1)) * force + V3(0, 0, -game.speed * 0.5)
            spawn(Particle(p: p, v: v, color: V4(color, 1), size: rng.range(0.1, 0.35), life: rng.range(0.4, 1.1), stretch: 0))
        }
    }

    private func spawn(_ p: Particle) { if particles.count < 900 { particles.append(p) } }

    private func ambient(_ game: Game, _ dt: Float) {
        let world = game.world
        let accent = world.palette.accent
        let rate: Float
        switch world {
        case .glacier: rate = 90
        case .tempest: rate = 220
        case .foundry, .abyss: rate = 40
        case .orbit: rate = 30
        default: rate = 14
        }
        var n = Int(rate * dt + rng.unit())
        while n > 0 {
            n -= 1
            var p = place(game.track, game.s + rng.range(4, 60), rng.range(-18, 18), rng.range(-3, 12))
            var v = V3.zero
            var size: Float = 0.09, life: Float = 2.5, stretch: Float = 0, color = V4(accent, 0.7)
            switch world {
            case .glacier: v = [rng.range(-1, 1), -2.5, 0]
            case .tempest: v = [-9, -30, 4]; stretch = 0.05; color = [0.6, 0.7, 1, 0.45]; size = 0.04; life = 0.8; p.y += 8
            case .foundry: v = [rng.range(-1, 1), rng.range(2, 6), 0]; color = [1, 0.45, 0.05, 0.9]; p.y -= 7
            case .abyss: v = [0, rng.range(1.5, 3), 0]; size = rng.range(0.08, 0.3); color.w = 0.35; p.y -= 4
            case .dunes: v = [8, 0, 3]; stretch = 0.06
            default: v = [0, rng.range(-0.3, 0.3), 0]
            }
            spawn(Particle(p: p, v: v, color: color, size: size, life: life, stretch: stretch))
        }
    }

    /// Advance the purely visual state.
    func update(_ game: Game, dt: Float) {
        time += dt
        flash = max(0, flash - dt * 2.5)
        shake = max(0, shake - dt * 2.5)
        fov += (68 + game.boost * 1.4 - fov) * min(1, dt * 4)
        if game.world == .tempest {
            lightningIn -= dt
            if lightningIn < 0 { flash = 0.7; lightningIn = rng.range(2.5, 6) }
        }
        ambient(game, dt)
        if !game.dead {
            let pal = game.world.palette
            spawn(Particle(p: place(game.track, game.s - 0.6, game.u, game.h + 0.45), v: .zero,
                           color: V4(pal.accent, 0.5), size: game.boost > 1 ? 0.5 : 0.3, life: 0.28, stretch: 0))
        }
        var i = 0
        while i < particles.count {
            particles[i].life -= dt
            particles[i].p += particles[i].v * dt
            if particles[i].life <= 0 {
                particles[i] = particles[particles.count - 1]
                particles.removeLast()
            } else {
                i += 1
            }
        }
    }

    private func buildScenery(_ mesh: inout Mesh, _ game: Game, from: Int, to: Int) {
        let track = game.track
        for i in from..<to where i % 3 == 0 {
            let row = track.rows[i]
            if row.roof { continue }
            let world = World(rawValue: row.zone % World.allCases.count)!
            let pal = world.palette
            let side: Float = (i / 3) % 2 == 0 ? 1 : -1
            let a = noise(i), b = noise(i + 7919), c = noise(i + 104_729)
            let base = V3(row.x + side * (11 + a * 22), row.y, -Float(i) * Track.step)
            let tint = V4(mix(pal.road, pal.danger, t: c > 0.7 ? 1 : 0) * 0.75, 1)
            switch world {
            case .neon:
                let h = 3 + b * 14
                mesh.box(base + [0, h / 2 - 12, 0], [1 + c * 2, 0, 0], [0, h / 2 + 5, 0], [0, 0, 1 + a * 2], tint)
            case .glacier:
                mesh.pyramid(base + [0, -8, 0], 1.5 + c * 2.5, 6 + b * 12, 3, tint, spin: a * 6)
            case .foundry:
                let h = 6 + b * 9
                mesh.box(base + [0, h / 2 - 12, 0], [0.9, 0, 0], [0, h / 2, 0], [0, 0, 0.9], tint)
                mesh.box(base + [0, h - 11.6, 0], [1.3, 0, 0], [0, 0.4, 0], [0, 0, 1.3], V4(pal.accent, 1))
            case .orbit:
                mesh.pyramid(base + [0, -6 + b * 16 + sin(time * 0.5 + a * 6), 0], 0.8 + c * 2, 1 + c * 1.6, 1 + c, tint, spin: time * (a - 0.5))
            case .abyss:
                var p = base + [0, -10, 0]
                for k in 0..<7 {
                    let sway = sin(time * 1.3 + Float(k) * 0.6 + a * 6) * Float(k) * 0.12
                    let q = base + V3(sway, -10 + Float(k + 1) * (1 + b), 0)
                    mesh.quad(p - [0.25, 0, 0], p + [0.25, 0, 0], q + [0.2, 0, 0], q - [0.2, 0, 0], tint)
                    p = q
                }
            case .tempest:
                mesh.box(base + [0, -2, 0], [0.18, 0, 0], [0, 7 + b * 6, 0], [0, 0, 0.18], tint)
                mesh.box(base + [0, 3 + b * 6, 0], [1.6, 0, 0], [0, 0.12, 0], [0, 0, 0.12], tint)
                mesh.box(base + [0, 1.6 + b * 6, 0], [2.2, 0, 0], [0, 0.12, 0], [0, 0, 0.12], tint)
            case .dunes:
                mesh.pyramid(base + [side * 6, -10, 0], 4 + c * 7, 4 + b * 9, 0.1, tint, spin: 0.78)
            case .clockwork:
                let centre = base + [0, -3 + b * 9, 0]
                let radius = 2 + c * 3, turn = time * (a - 0.5) * 1.6
                for k in 0..<10 {
                    let t = turn + Float(k) * .pi / 5
                    let dir = V3(cos(t), sin(t), 0), across = V3(-sin(t), cos(t), 0)
                    mesh.box(centre + dir * radius, dir * 0.5, across * 0.4, [0, 0, 0.3], tint)
                }
            case .prism:
                let centre = base + [0, b * 8 - 2, 0]
                for k in 0..<3 {
                    let t = time * 0.7 + a * 6 + Float(k) * 2.094
                    let q = t + 2.094, r = 2 + c * 2
                    let p0 = centre + V3(cos(t), sin(t), 0) * r, p1 = centre + V3(cos(q), sin(q), 0) * r
                    mesh.quad(p0, p1, p1 * 0.92 + centre * 0.08, p0 * 0.92 + centre * 0.08, tint)
                }
            case .void:
                let e = 0.4 + c * 1.4
                let t = time * (a - 0.5) + b * 6
                mesh.box(base + [0, -8 + b * 18, 0], V3(cos(t), sin(t), 0) * e, V3(-sin(t), cos(t), 0) * e, [0, 0, e], V4(0.35, 0.35, 0.4, 1))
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
                let mode: Mode = row.boost ? .boost : .floor
                func v(_ p: V3, _ l: Float, _ r: Float, _ u: Float, _ s: Float) {
                    mesh.add(p, color, SIMD2(l, r), SIMD2(u, s), mode)
                }
                // Two halves, so "distance to the nearer edge" stays exact.
                let m0 = (a + b) / 2, m1 = (c + d) / 2
                let c0 = (lane.lo + lane.hi) / 2, c1 = (n.lo + n.hi) / 2
                v(a, 0, w0, lane.lo, s0); v(m0, w0 / 2, w0 / 2, c0, s0); v(m1, w1 / 2, w1 / 2, c1, s1)
                v(a, 0, w0, lane.lo, s0); v(m1, w1 / 2, w1 / 2, c1, s1); v(d, 0, w1, n.lo, s1)
                v(m0, w0 / 2, w0 / 2, c0, s0); v(b, w0, 0, lane.hi, s0); v(c, w1, 0, n.hi, s1)
                v(m0, w0 / 2, w0 / 2, c0, s0); v(c, w1, 0, n.hi, s1); v(m1, w1 / 2, w1 / 2, c1, s1)
                // Sides of the slab.
                let drop = place(track, s0, 0, -1) - place(track, s0, 0, 0)
                let side = V4(pal.road * 0.35, 1)
                mesh.quad(a, d, d + drop * 0.6, a + drop * 0.6, side)
                mesh.quad(b, c, c + drop * 0.6, b + drop * 0.6, side)
            }
            deck(row.a, next.a)
            deck(row.b, next.b)

            if row.roof {
                // Hexagonal ribs.
                if i % 3 == 0 {
                    let w = row.a.hi
                    let hex: [(Float, Float)] = [(-w, 0), (-w - 2, 3), (-w, 6), (w, 6), (w + 2, 3), (w, 0)]
                    for k in 0..<5 {
                        let a = place(track, s0, hex[k].0, hex[k].1 - sink), b = place(track, s0, hex[k + 1].0, hex[k + 1].1 - sink)
                        mesh.quad(a, b, b + [0, 0, -0.35], a + [0, 0, -0.35], V4(pal.road, 1))
                    }
                }
            } else if row.walls {
                for u in [row.a.lo, row.a.hi] {
                    mesh.quad(place(track, s0, u, 0), place(track, s1, u, 0),
                              place(track, s1, u, 1.3), place(track, s0, u, 1.3), color)
                }
            }
        }
    }

    private func buildObjects(_ mesh: inout Mesh, _ game: Game) {
        let track = game.track
        for o in track.obstacles where o.s > game.s - 10 && o.s < game.s + 170 {
            let world = World(rawValue: o.zone % World.allCases.count)!
            let color = V4(world.palette.danger, 1)
            let h = o.height(at: game.time)
            let c = track.centre(at: o.s)
            let roll = c.twist + c.tilt
            let right = V3(cos(roll), sin(roll), 0), up = V3(-sin(roll), cos(roll), 0), fwd = V3(0, 0, -1)
            if o.kind == .spinner {
                let t = o.angle(at: game.time)
                let along = right * cos(t) + fwd * sin(t), across = right * -sin(t) + fwd * cos(t)
                let at = place(track, o.s, o.u, 0.6)
                mesh.box(at, along * o.halfW, up * 0.45, across * o.halfL, color)
                mesh.box(at, right * 0.35, up * 0.8, fwd * 0.35, V4(world.palette.accent, 1))
            } else {
                let u = o.u(at: game.time)
                if o.kind == .piston {
                    mesh.quad(place(track, o.s - o.halfL, u - o.halfW, 0.03), place(track, o.s - o.halfL, u + o.halfW, 0.03),
                              place(track, o.s + o.halfL, u + o.halfW, 0.03), place(track, o.s + o.halfL, u - o.halfW, 0.03),
                              V4(world.palette.danger * 0.8, 1))
                }
                if h > 0.05 {
                    mesh.box(place(track, o.s, u, h / 2), right * o.halfW, up * (h / 2), fwd * o.halfL, color)
                }
            }
        }
        for (i, gem) in track.gems.enumerated() where gem.s > game.s - 4 && gem.s < game.s + 120 && !game.isTaken(i) {
            mesh.pyramid(place(track, gem.s, gem.u, 0.8 + sin(time * 4 + gem.s) * 0.12), 0.32, 0.5, 0.5,
                         V4(1, 0.82, 0.25, 1), spin: time * 3)
        }
    }

    private func buildBall(_ mesh: inout Mesh, _ game: Game) {
        if game.dead && !game.falling { return }
        let c = game.track.centre(at: game.s)
        let roll = c.twist + c.tilt
        let up = V3(-sin(roll), cos(roll), 0)
        let centre = place(game.track, game.s, game.u, game.h + Game.radius)
        let spin = simd_quatf(angle: -game.roll, axis: V3(cos(roll), sin(roll), 0))
        let light = simd_normalize(up + V3(-0.3, 0, 0.6))
        let color = V4(1.0, 0.62, 0.12, 1)
        let lat = 12, lon = 18
        func vertex(_ i: Int, _ j: Int) {
            let a = Float(i) / Float(lat) * .pi - .pi / 2, b = Float(j) / Float(lon) * 2 * .pi
            // poles on the rolling axis, so the stripes tumble
            let n = spin.act(V3(sin(a), cos(a) * cos(b), cos(a) * sin(b)))
            mesh.add(centre + n * Game.radius, color, SIMD2(max(0, simd_dot(n, light)), 1),
                     SIMD2(Float(j) / Float(lon), 0), .ball)
        }
        for i in 0..<lat {
            for j in 0..<lon {
                vertex(i, j); vertex(i + 1, j); vertex(i + 1, j + 1)
                vertex(i, j); vertex(i + 1, j + 1); vertex(i, j + 1)
            }
        }
    }

    /// Draw one frame into `pass`. `present` is nil when rendering offscreen.
    func render(_ game: Game, pass: MTLRenderPassDescriptor, size: CGSize, present: MTLDrawable?) -> MTLCommandBuffer? {
        inFlight.wait()
        guard let commands = queue.makeCommandBuffer() else { inFlight.signal(); return nil }
        let buffer = buffers[frame % 3]
        frame += 1

        let c = game.track.centre(at: game.s)
        let roll = c.twist + c.tilt * 0.6
        let up = V3(-sin(roll), cos(roll), 0)
        let camH = max(-1.5, game.h * 0.6)
        var eye = place(game.track, max(0, game.s - 7), game.u * 0.65, 3.4 + camH)
        let target = place(game.track, game.s + 9, game.u * 0.35, 0.6 + camH * 0.5)
        eye += V3(sin(time * 61), sin(time * 47), 0) * shake * 0.35
        let aspect = Float(size.width / max(1, size.height))
        // Keep the road in view on tall windows too.
        let vertical = 2 * atan(tan(fov * .pi / 360) * max(1, 1.4 / aspect))
        let viewProj = perspective(vertical, aspect, 0.2, 600) * lookAt(eye, target, up)

        let pal = game.world.palette
        var uniforms = Uniforms(viewProj: viewProj, invViewProj: viewProj.inverse,
                                camera: V4(eye, 1), fog: V4(pal.fog, 1), skyTop: V4(pal.top, 1), skyLow: V4(pal.low, 1),
                                accent: V4(pal.accent, 1), time: time, world: Float(game.world.rawValue), flash: flash, fade: 0)

        var mesh = Mesh(data: buffer.contents().bindMemory(to: Float.self, capacity: Mesh.capacity * Mesh.stride))
        let from = max(0, game.track.rowIndex(game.s) - 8)
        let to = min(game.track.rows.count - 1, from + 95)
        buildRoad(&mesh, game, from: from, to: to)
        buildScenery(&mesh, game, from: from, to: to)
        buildObjects(&mesh, game)
        buildBall(&mesh, game)
        let opaque = mesh.count

        let forward = simd_normalize(target - eye)
        let right = simd_normalize(simd_cross(forward, up))
        let top = simd_cross(right, forward)
        for p in particles {
            let fade = min(1, p.life * 2.5)
            var color = p.color
            color.w *= fade
            let y = p.stretch > 0 ? p.v * p.stretch : top * p.size
            mesh.sprite(p.p, right * p.size, y, color)
        }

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
        let semaphore = inFlight
        commands.addCompletedHandler { _ in semaphore.signal() }
        if let present { commands.present(present) }
        commands.commit()
        return commands
    }
}

private func mix(_ a: V3, _ b: V3, t: Float) -> V3 { a + (b - a) * t }

private func perspective(_ fovy: Float, _ aspect: Float, _ near: Float, _ far: Float) -> float4x4 {
    let y = 1 / tan(fovy / 2), z = far / (near - far)
    return float4x4(columns: (V4(y / aspect, 0, 0, 0), V4(0, y, 0, 0), V4(0, 0, z, -1), V4(0, 0, z * near, 0)))
}

private func lookAt(_ eye: V3, _ target: V3, _ up: V3) -> float4x4 {
    let z = simd_normalize(eye - target), x = simd_normalize(simd_cross(up, z)), y = simd_cross(z, x)
    return float4x4(columns: (V4(x.x, y.x, z.x, 0), V4(x.y, y.y, z.y, 0), V4(x.z, y.z, z.z, 0),
                              V4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)))
}
