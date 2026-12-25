import simd

typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>

enum Shade: Float { case flat = 0, floor, solid, glow, boost, ball, ribbon }

/// Writes vertices straight into a shared GPU buffer; nothing is allocated per frame.
struct Mesh {
    static let stride = 12
    static let capacity = 90_000
    var data: UnsafeMutablePointer<Float>
    var count = 0

    mutating func add(_ p: V3, _ c: V4, _ edge: SIMD2<Float>, _ st: SIMD2<Float>, _ mode: Shade) {
        if count >= Mesh.capacity { return }
        let o = data + count * Mesh.stride
        o[0] = p.x; o[1] = p.y; o[2] = p.z
        o[3] = c.x; o[4] = c.y; o[5] = c.z; o[6] = c.w
        o[7] = edge.x; o[8] = edge.y
        o[9] = st.x; o[10] = st.y
        o[11] = mode.rawValue
        count += 1
    }

    mutating func triangle(_ a: V3, _ b: V3, _ c: V3, _ color: V4) {
        add(a, color, SIMD2(0, 1), .zero, .solid)
        add(b, color, SIMD2(0, 1), .zero, .solid)
        add(c, color, SIMD2(1, 0), .zero, .solid)
    }

    /// A quad a-b-c-d (in order round the edge) with a lit border.
    mutating func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3, _ color: V4, _ mode: Shade = .solid) {
        let w = simd_length(b - a), h = simd_length(d - a)
        let pa = SIMD2<Float>(0, 0), pb = SIMD2<Float>(w, 0), pc = SIMD2<Float>(w, h), pd = SIMD2<Float>(0, h)
        func v(_ p: V3, _ q: SIMD2<Float>) {
            // edge distance: nearest of left/right and nearest of top/bottom
            add(p, color, SIMD2(min(q.x, w - q.x), min(q.y, h - q.y)), q, mode)
        }
        // Split at the centre so the border distance interpolates correctly.
        let mid = (a + b + c + d) / 4
        let pm = SIMD2<Float>(w / 2, h / 2)
        v(a, pa); v(b, pb); v(mid, pm)
        v(b, pb); v(c, pc); v(mid, pm)
        v(c, pc); v(d, pd); v(mid, pm)
        v(d, pd); v(a, pa); v(mid, pm)
    }

    /// Box from a centre and three half-axes.
    mutating func box(_ c: V3, _ x: V3, _ y: V3, _ z: V3, _ color: V4) {
        for (n, a, b) in [(x, y, z), (-x, z, y), (y, z, x), (-y, x, z), (z, x, y), (-z, y, x)] {
            let m = c + n
            quad(m - a - b, m + a - b, m + a + b, m - a + b, color)
        }
    }

    mutating func pyramid(_ c: V3, _ r: Float, _ up: Float, _ down: Float, _ color: V4, spin: Float, sides: Int = 4) {
        for k in 0..<sides {
            let a0 = spin + Float(k) * 2 * .pi / Float(sides), a1 = spin + Float(k + 1) * 2 * .pi / Float(sides)
            let a = c + V3(cos(a0) * r, 0, sin(a0) * r), b = c + V3(cos(a1) * r, 0, sin(a1) * r)
            triangle(a, b, c + V3(0, up, 0), color)
            triangle(b, a, c - V3(0, down, 0), color)
        }
    }

    /// A lumpy faceted ball, rolled about `axis` by `turn`.
    mutating func rock(_ c: V3, _ r: Float, _ color: V4, axis: V3, turn: Float) {
        let q = simd_quatf(angle: turn, axis: axis)
        let lat = 5, lon = 8
        func point(_ i: Int, _ j: Int) -> V3 {
            let a = Float(i) / Float(lat) * .pi - .pi / 2, b = Float(j % lon) / Float(lon) * 2 * .pi
            let lump: Float = i == 0 || i == lat ? 1 : 1 + 0.13 * sin(Float(i * 7 + (j % lon) * 13))
            return c + q.act(V3(sin(a), cos(a) * cos(b), cos(a) * sin(b))) * (r * lump)
        }
        for i in 0..<lat {
            for j in 0..<lon {
                triangle(point(i, j), point(i + 1, j), point(i + 1, j + 1), color)
                triangle(point(i, j), point(i + 1, j + 1), point(i, j + 1), color)
            }
        }
    }

    /// A flat ring in the plane spanned by `x` and `y`.
    mutating func ring(_ c: V3, _ x: V3, _ y: V3, radius: Float, width: Float, _ color: V4, segments: Int = 24,
                       mode: Shade = .flat, spin: Float = 0, dashed: Bool = false) {
        for k in 0..<segments where !dashed || k % 2 == 0 {
            let a0 = spin + Float(k) / Float(segments) * 2 * .pi, a1 = spin + Float(k + 1) / Float(segments) * 2 * .pi
            let d0 = x * cos(a0) + y * sin(a0), d1 = x * cos(a1) + y * sin(a1)
            let p0 = c + d0 * radius, p1 = c + d1 * radius, q0 = c + d0 * (radius + width), q1 = c + d1 * (radius + width)
            add(p0, color, .zero, .zero, mode); add(q0, color, .zero, .zero, mode); add(q1, color, .zero, .zero, mode)
            add(p0, color, .zero, .zero, mode); add(q1, color, .zero, .zero, mode); add(p1, color, .zero, .zero, mode)
        }
    }

    mutating func sprite(_ p: V3, _ right: V3, _ up: V3, _ color: V4) {
        let corners: [(Float, Float)] = [(-1, -1), (1, -1), (1, 1), (-1, -1), (1, 1), (-1, 1)]
        for (x, y) in corners {
            add(p + right * x + up * y, color, SIMD2(1, 1), SIMD2(x, y), .glow)
        }
    }
}
