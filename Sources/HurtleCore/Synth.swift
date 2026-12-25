import Foundation

public enum Sfx: Int, CaseIterable, Sendable {
    case gem, near, boost, launch, land, power, shieldBreak, rescue, bump, wall, shatter, fall,
         portal, multiplier, hover, click, mission, steer, count, start
}

public struct Mix: Sendable {
    public var master: Float = 0.8
    public var music: Float = 0.6
    public var effects: Float = 0.9
    public var rolling: Float = 0.7
    public var ambience: Float = 0.7
    public init() {}
}

/// Every sound in the game, generated sample by sample: soft mallets, glass, wood, water and rain.
/// `render` runs on the audio thread and never allocates; other threads talk to it through `post`.
public final class Synth: @unchecked Sendable {
    public static let rate: Float = 44100
    private static let voiceCount = 72

    private struct Partial {
        var re: Float = 0, im: Float = 0, c: Float = 1, s: Float = 0, decay: Float = 1
    }
    private struct Voice {
        var live = false
        var isNoise = false
        var bus = 0                 // 0 effects, 1 music, 2 ambience
        var wait = 0, age = 0, life = 0
        var attack: Float = 1
        var left: Float = 0, right: Float = 0, send: Float = 0
        var count = 0               // partials in use
        var freq: Float = 0, glide: Float = 1
        // noise voices: a swept state-variable filter
        var gain: Float = 0, decay: Float = 1
        var f: Float = 0, fMul: Float = 1, damp: Float = 1
        var low: Float = 0, band: Float = 0
        var shape = 0               // 0 low pass, 1 band pass, 2 high pass
    }

    private struct Command { var kind: Int; var a: Float; var b: Float; var c: Float }
    private enum CommandKind: Int { case sfx, world, mix, intensity, playing }

    private let lock = NSLock()
    private let inbox = UnsafeMutablePointer<Command>.allocate(capacity: 96)
    private var inboxCount = 0
    private var rollTarget = (speed: Float(0), level: Float(0), pan: Float(0))
    private var mixTarget = Mix()

    private let voices = UnsafeMutablePointer<Voice>.allocate(capacity: Synth.voiceCount)
    private let partials = UnsafeMutablePointer<Partial>.allocate(capacity: Synth.voiceCount * 4)
    private let reverb = Reverb()
    private var noiseState: UInt32 = 0x1234_5678
    private var rng = Rng(7)
    private var mix = Mix()

    private var world = 0
    private var intensity: Float = 0
    private var playing = false
    private var clock = 0, step = 0
    private var ambientClock = 0

    // rolling marble
    private var rollSpeed: Float = 0, rollLevel: Float = 0, rollPan: Float = 0
    private var rumble: Float = 0, rumble2: Float = 0
    private var grainLeft = 0, seam: Float = 0
    private var res1: Float = 0, res2: Float = 0, hit: Float = 0
    // ambient bed
    private var bed: Float = 0, bed2: Float = 0, bedLevel: Float = 0, lfo: Float = 0

    /// Beats since the music began, for the visuals to pulse with.
    public private(set) var beat: Float = 0
    public var voicesInUse: Int { (0..<Synth.voiceCount).reduce(0) { $0 + (voices[$1].live ? 1 : 0) } }

    public init() {
        voices.initialize(repeating: Voice(), count: Synth.voiceCount)
        partials.initialize(repeating: Partial(), count: Synth.voiceCount * 4)
        inbox.initialize(repeating: Command(kind: 0, a: 0, b: 0, c: 0), count: 96)
    }

    deinit {
        voices.deallocate()
        partials.deallocate()
        inbox.deallocate()
    }

    // MARK: control, called from the game thread

    private func post(_ kind: CommandKind, _ a: Float, _ b: Float = 0, _ c: Float = 0) {
        lock.lock()
        if inboxCount < 96 {
            inbox[inboxCount] = Command(kind: kind.rawValue, a: a, b: b, c: c)
            inboxCount += 1
        }
        lock.unlock()
    }

    public func play(_ sfx: Sfx, value: Float = 0, pan: Float = 0) { post(.sfx, Float(sfx.rawValue), value, pan) }
    public func setWorld(_ w: World) { post(.world, Float(w.rawValue)) }
    public func setIntensity(_ x: Float) { post(.intensity, x) }
    public func setPlaying(_ on: Bool) { post(.playing, on ? 1 : 0) }
    public func setMix(_ m: Mix) {
        lock.lock(); mixTarget = m; lock.unlock()
        post(.mix, 0)
    }
    /// Speed in metres a second, `level` 0 when airborne or stopped, `pan` -1...1.
    public func setRoll(speed: Float, level: Float, pan: Float) {
        lock.lock(); rollTarget = (speed, level, pan); lock.unlock()
    }

    // MARK: building voices (audio thread)

    private func free() -> Int {
        var oldest = 0, age = -1
        for i in 0..<Synth.voiceCount {
            if !voices[i].live { return i }
            if voices[i].age > age { age = voices[i].age; oldest = i }
        }
        return oldest
    }

    private func pan(_ p: Float) -> (Float, Float) {
        let x = max(-1, min(1, p))
        return (min(1, 1 - x), min(1, 1 + x))
    }

    /// A struck object: up to four decaying sine partials.
    private func strike(_ freq: Float, _ gain: Float, decay: Float, ratios: (Float, Float, Float, Float) = (1, 0, 0, 0),
                        gains: (Float, Float, Float, Float) = (1, 0, 0, 0), attack: Float = 0.003, at delay: Float = 0,
                        pan p: Float = 0, send: Float = 0.25, bus: Int = 0, glide: Float = 0) {
        let i = free()
        var v = Voice()
        v.live = true
        v.bus = bus
        v.wait = Int(delay * Synth.rate)
        v.life = Int(decay * 6.5 * Synth.rate)
        v.attack = max(1, attack * Synth.rate)
        (v.left, v.right) = pan(p)
        v.send = send
        v.freq = freq
        v.glide = glide == 0 ? 1 : pow(2, glide / Synth.rate * 32)  // octaves per second
        let r = [ratios.0, ratios.1, ratios.2, ratios.3], g = [gains.0, gains.1, gains.2, gains.3]
        for k in 0..<4 where r[k] > 0 && freq * r[k] < 15000 {
            let w = 2 * Float.pi * freq * r[k] / Synth.rate
            // higher partials die faster, as in real wood and glass
            partials[i * 4 + v.count] = Partial(re: gain * g[k], im: 0, c: cos(w), s: sin(w),
                                                decay: exp(-(1 + Float(k) * 0.9) / (decay * Synth.rate)))
            v.count += 1
        }
        voices[i] = v
    }

    /// A puff of filtered noise whose pitch can sweep.
    private func puff(_ from: Float, _ to: Float, _ gain: Float, length: Float, attack: Float = 0.004, q: Float = 1,
                      shape: Int = 1, at delay: Float = 0, pan p: Float = 0, send: Float = 0.2, bus: Int = 0) {
        let i = free()
        var v = Voice()
        v.live = true
        v.isNoise = true
        v.bus = bus
        v.wait = Int(delay * Synth.rate)
        v.life = Int(length * Synth.rate)
        v.attack = max(1, attack * Synth.rate)
        (v.left, v.right) = pan(p)
        v.send = send
        v.gain = gain
        v.decay = exp(-4.5 / max(1, Float(v.life) - v.attack))
        v.f = 2 * sin(.pi * min(from, 7000) / Synth.rate)
        v.fMul = pow(min(to, 7000) / min(from, 7000), 1 / Float(max(1, v.life)))
        v.damp = 1 / q
        v.shape = shape
        voices[i] = v
    }

    /// The key of each world, and a five-note scale in it.
    private static let roots: [Float] = [220, 246.9, 196, 207.7, 174.6, 185, 233.1, 196, 261.6, 277.2, 164.8, 220]
    private static let scales: [[Float]] = [
        [0, 3, 5, 7, 10], [0, 2, 4, 7, 9], [0, 3, 5, 7, 10], [0, 2, 4, 7, 11], [0, 3, 5, 7, 10], [0, 3, 5, 7, 8],
        [0, 2, 5, 7, 9], [0, 2, 4, 7, 9], [0, 2, 3, 7, 9], [0, 2, 4, 7, 9], [0, 2, 5, 7, 10], [0, 2, 4, 7, 9]]
    private static let tempos: [Float] = [92, 72, 96, 66, 64, 100, 84, 88, 90, 104, 60, 112]
    private static let progressions: [[Int]] = [
        [0, 3, 1, 2], [0, 2, 3, 1], [0, 0, 3, 2], [0, 3, 0, 1], [0, 1, 0, 2], [0, 2, 1, 3],
        [0, 3, 2, 1], [0, 1, 3, 2], [0, 2, 0, 3], [0, 3, 1, 2], [0, 1, 0, 1], [0, 2, 3, 1]]

    private func note(_ degree: Int, octave: Float = 0) -> Float {
        let scale = Synth.scales[world]
        let n = scale.count
        let o = Float(degree >= 0 ? degree / n : (degree - n + 1) / n)
        let d = ((degree % n) + n) % n
        return Synth.roots[world] * pow(2, scale[d] / 12 + o + octave)
    }

    private func jitter(_ x: Float, _ amount: Float = 0.006) -> Float { x * (1 + rng.range(-amount, amount)) }

    private func trigger(_ sfx: Sfx, _ value: Float, _ p: Float) {
        switch sfx {
        case .gem:
            // A glass marimba that climbs with the combo and wraps every two octaves.
            let f = jitter(note(Int(value) % 11, octave: 1))
            strike(f, 0.13, decay: 0.24, ratios: (1, 2.0, 3.99, 0), gains: (1, 0.22, 0.12, 0), pan: p, send: 0.4)
            puff(5200, 4200, 0.022, length: 0.025, attack: 0.001, q: 1.4, pan: p)
        case .multiplier:
            for k in 0..<3 {
                strike(note(Int(value) + k * 2, octave: 1), 0.08, decay: 0.3, ratios: (1, 3.0, 0, 0),
                       gains: (1, 0.15, 0, 0), at: Float(k) * 0.055, send: 0.5)
            }
        case .near:
            puff(350, 2400, 0.16, length: 0.34, attack: 0.11, q: 1.6, pan: p * 0.85, send: 0.3)
            strike(note(4, octave: 2), 0.03, decay: 0.3, at: 0.12, pan: p, send: 0.7)
        case .boost:
            puff(200, 2600, 0.14, length: 0.8, attack: 0.18, q: 2.2, send: 0.4)
            strike(note(0, octave: -1), 0.14, decay: 0.45, ratios: (1, 1.5, 2, 0), gains: (1, 0.5, 0.25, 0), attack: 0.09, glide: 0.5)
        case .launch:
            strike(note(0), 0.2, decay: 0.2, ratios: (1, 2.01, 0, 0), gains: (1, 0.2, 0, 0), attack: 0.012, glide: 1.8)
            puff(500, 1600, 0.06, length: 0.3, attack: 0.05)
        case .land:
            strike(92, 0.42, decay: 0.11, attack: 0.002, send: 0.1, glide: -1.2)
            puff(900, 180, 0.2, length: 0.2, attack: 0.002, q: 0.7, shape: 0)
            for _ in 0..<4 {
                strike(rng.range(700, 1900), 0.028, decay: 0.018, ratios: (1, 2.76, 0, 0), gains: (1, 0.4, 0, 0),
                       at: rng.range(0.012, 0.09), pan: rng.range(-0.5, 0.5), send: 0.2)
            }
        case .power:
            let kind = Int(value)
            for k in 0..<5 {
                strike(note(kind + [0, 2, 4, 5, 7][k], octave: 1), 0.085, decay: 0.38, ratios: (1, 2.0, 3.01, 0),
                       gains: (1, 0.25, 0.1, 0), at: Float(k) * 0.062, pan: Float(k - 2) * 0.22, send: 0.55)
            }
        case .shieldBreak:
            for _ in 0..<14 {
                strike(rng.range(1500, 4200), 0.04, decay: rng.range(0.05, 0.16), ratios: (1, 2.32, 0, 0),
                       gains: (1, 0.35, 0, 0), at: rng.range(0, 0.12), pan: rng.range(-0.7, 0.7), send: 0.55)
            }
            strike(150, 0.3, decay: 0.12, glide: -1)
        case .rescue:
            for k in 0..<4 {
                strike(note(k * 2, octave: 0), 0.09, decay: 0.4, attack: 0.05, at: Float(k) * 0.07, send: 0.6)
            }
            puff(300, 1800, 0.08, length: 0.6, attack: 0.25)
        case .bump:
            strike(jitter(150, 0.1), 0.3, decay: 0.13, ratios: (1, 1.6, 0, 0), gains: (1, 0.3, 0, 0), pan: p, glide: 1.4)
        case .wall:
            strike(jitter(380, 0.12), 0.12, decay: 0.04, ratios: (1, 2.76, 5.4, 0), gains: (1, 0.4, 0.15, 0), pan: p * 0.8)
            puff(1600, 600, 0.05, length: 0.07, pan: p * 0.8)
        case .shatter:
            // Glass marbles spilling: a soft body thump, then a long, gentle scatter.
            strike(70, 0.42, decay: 0.16, attack: 0.002, glide: -0.8)
            puff(2600, 500, 0.15, length: 0.5, attack: 0.002, q: 0.8)
            for k in 0..<30 {
                let t = Float(k) * 0.022 + rng.range(0, 0.04) + Float(k * k) * 0.0005
                strike(note(rng.int(10), octave: 2) * rng.range(0.995, 1.005), 0.05 * (1 - Float(k) / 40),
                       decay: rng.range(0.04, 0.13), ratios: (1, 2.41, 0, 0), gains: (1, 0.25, 0, 0),
                       at: t, pan: rng.range(-0.9, 0.9), send: 0.5)
            }
        case .fall:
            puff(1400, 180, 0.17, length: 1.4, attack: 0.3, q: 1.8, send: 0.5)
            for k in 0..<3 {
                strike(note([4, 2, 0][k], octave: 0), 0.08, decay: 0.55, attack: 0.02, at: 0.15 + Float(k) * 0.19, send: 0.7)
            }
        case .portal:
            puff(180, 3000, 0.11, length: 1.3, attack: 0.7, q: 2.5, send: 0.6)
            strike(note(0, octave: -1), 0.22, decay: 0.9, ratios: (1, 2.0, 2.99, 4.2), gains: (1, 0.35, 0.2, 0.1),
                   attack: 0.02, at: 0.55, send: 0.6)
            for k in 0..<4 { strike(note(k * 2, octave: 1), 0.05, decay: 0.6, at: 0.6 + Float(k) * 0.09, send: 0.8) }
        case .hover:
            strike(jitter(1450, 0.02), 0.035, decay: 0.012, ratios: (1, 2.76, 0, 0), gains: (1, 0.35, 0, 0), attack: 0.001, send: 0.08)
        case .click:
            // a bubble popping
            strike(430, 0.22, decay: 0.035, attack: 0.002, send: 0.12, glide: 7)
            puff(2400, 1400, 0.035, length: 0.02, attack: 0.001)
        case .mission:
            for k in 0..<6 {
                strike(note([0, 2, 4, 5, 7, 9][k], octave: 1), 0.09, decay: 0.55, ratios: (1, 3.0, 0, 0),
                       gains: (1, 0.18, 0, 0), at: Float(k) * 0.085, pan: Float(k % 2 == 0 ? -0.4 : 0.4), send: 0.6)
            }
        case .steer:
            strike(jitter(520, 0.08), 0.025, decay: 0.014, ratios: (1, 2.4, 0, 0), gains: (1, 0.3, 0, 0), pan: p * 0.6, send: 0.05)
        case .count:
            strike(jitter(note(Int(value) % 8, octave: 1), 0.003), 0.06, decay: 0.05, send: 0.2)
        case .start:
            puff(300, 1500, 0.09, length: 0.55, attack: 0.3, send: 0.4)
            strike(note(0), 0.14, decay: 0.35, ratios: (1, 2, 3, 0), gains: (1, 0.2, 0.08, 0), at: 0.04)
            strike(note(4), 0.11, decay: 0.35, at: 0.12)
        }
    }

    // MARK: music and ambience (audio thread)

    private func compose() {
        let bar = step / 16, inBar = step % 16
        let root = Synth.progressions[world][bar % 4]
        let calm = world == 3 || world == 4 || world == 10   // orbit, abyss, void: no drums
        let drums = !calm && playing
        if inBar == 0 {
            for (k, degree) in [root, root + 2, root + 4].enumerated() {
                let f = note(degree, octave: 0)
                // two slightly detuned partials make a slow, warm chorus
                strike(f, 0.033, decay: 0.9, ratios: (1, 1.004, 2.0, 0), gains: (1, 0.8, 0.12, 0), attack: 0.45,
                       pan: Float(k - 1) * 0.5, send: 0.5, bus: 1)
            }
        }
        if inBar == 0 || (inBar == 10 && drums) {
            strike(note(root, octave: -2), 0.2, decay: 0.45, ratios: (1, 2, 0, 0), gains: (1, 0.18, 0, 0), attack: 0.012, send: 0.05, bus: 1)
        }
        if drums {
            if inBar == 0 || inBar == 8 || (intensity > 0.5 && inBar % 4 == 0) {
                strike(95, 0.3, decay: 0.07, attack: 0.002, send: 0.02, bus: 1, glide: -2.5)
            }
            if inBar == 4 || inBar == 12 { puff(1900, 1500, 0.07, length: 0.16, attack: 0.006, q: 0.9, send: 0.25, bus: 1) }
            if inBar % 4 == 2 { puff(6500, 6000, 0.018, length: 0.05, attack: 0.004, q: 0.8, shape: 2, pan: 0.25, bus: 1) }
            if intensity > 0.25 && inBar % 2 == 1 { puff(6800, 6300, 0.009, length: 0.03, shape: 2, pan: -0.3, bus: 1) }
        }
        // Kalimba: a pattern fixed per world, filling in as the combo grows.
        var pattern = Rng(UInt64(world * 31 + 5) &+ UInt64((bar % 2) * 1000 + inBar))
        let chance: Float = (inBar % 2 == 0 ? 0.3 : 0.08) + intensity * 0.35
        if pattern.unit() < chance {
            let degree = root + [0, 2, 4, 5, 7][pattern.int(5)]
            let soft = world == 1 || world == 3 || world == 9
            strike(jitter(note(degree, octave: 1), 0.002), 0.055, decay: soft ? 0.45 : 0.2,
                   ratios: soft ? (1, 2.0, 0, 0) : (1, 5.9, 0, 0), gains: (1, soft ? 0.15 : 0.08, 0, 0),
                   pan: pattern.range(-0.6, 0.6), send: 0.5, bus: 1)
        }
    }

    private func drop(_ lo: Float, _ hi: Float, _ gain: Float, decay: Float, glide: Float = 0, send: Float = 0.3) {
        strike(rng.range(lo, hi), gain * rng.range(0.4, 1), decay: decay, attack: 0.002, pan: rng.range(-1, 1),
               send: send, bus: 2, glide: glide)
    }

    /// Small random events that make each place sound like itself; called 20 times a second.
    private func sprinkle() {
        let r = rng.unit()
        switch world {
        case 0: if r < 0.04 { drop(2500, 3800, 0.012, decay: 0.2, send: 0.8) }                    // neon blips
        case 1: if r < 0.09 { drop(2600, 5200, 0.02, decay: 0.35, send: 0.9) }                    // ice chimes
        case 2: if r < 0.55 { puff(rng.range(1500, 4500), 900, rng.range(0.01, 0.07), length: rng.range(0.008, 0.03), attack: 0.001, pan: rng.range(-1, 1), bus: 2) } // embers
        case 3: if r < 0.03 { strike(note(rng.int(8), octave: 2), 0.014, decay: 0.7, attack: 0.1, pan: rng.range(-1, 1), send: 0.9, bus: 2) }
        case 4: if r < 0.3 { drop(260, 900, 0.045, decay: 0.035, glide: 4) }                      // bubbles
        case 5:                                                                                   // rain on glass
            for _ in 0..<3 { drop(2200, 6500, 0.016, decay: 0.008, send: 0.15) }
            if r < 0.006 { puff(220, 50, 0.3, length: 2.6, attack: 0.25, q: 0.8, shape: 0, pan: rng.range(-0.6, 0.6), send: 0.6, bus: 2) }
        case 6: if r < 0.2 { puff(rng.range(3000, 5500), 2500, 0.012, length: 0.2, attack: 0.08, pan: rng.range(-1, 1), bus: 2) } // sand
        case 7:                                                                                   // crickets and drips
            if r < 0.14 { for k in 0..<3 { strike(4300 + Float(world), 0.006, decay: 0.008, at: Float(k) * 0.03, pan: rng.range(-0.8, 0.8), bus: 2) } }
            if r > 0.93 { drop(700, 1500, 0.03, decay: 0.05, glide: 3, send: 0.6) }
        case 8:                                                                                   // ticking
            if ambientClock % 10 == 0 {
                let tock = ambientClock % 20 == 0
                strike(tock ? 1250 : 1680, 0.045, decay: 0.014, ratios: (1, 2.76, 0, 0), gains: (1, 0.5, 0, 0), attack: 0.001, pan: tock ? -0.35 : 0.35, send: 0.35, bus: 2)
            }
        case 9: if r < 0.1 { strike(note(rng.int(10), octave: 2), 0.012, decay: 0.4, ratios: (1, 1.003, 0, 0), gains: (1, 1, 0, 0), attack: 0.08, pan: rng.range(-1, 1), send: 0.9, bus: 2) }
        case 10: if r < 0.012 { strike(note(0, octave: -2), 0.09, decay: 1.6, ratios: (1, 1.006, 0, 0), gains: (1, 1, 0, 0), attack: 0.9, send: 0.8, bus: 2) }
        default: if r < 0.2 { puff(rng.range(150, 500), 80, rng.range(0.05, 0.12), length: rng.range(0.2, 0.7), attack: 0.08, shape: 0, pan: rng.range(-1, 1), bus: 2) }
        }
    }

    // MARK: rendering

    private func white() -> Float {
        noiseState ^= noiseState << 13
        noiseState ^= noiseState >> 17
        noiseState ^= noiseState << 5
        return Float(Int32(bitPattern: noiseState)) * (1 / 2_147_483_648)
    }

    private func drain() {
        guard lock.try() else { return }
        for i in 0..<inboxCount {
            let c = inbox[i]
            switch CommandKind(rawValue: c.kind)! {
            case .sfx: trigger(Sfx(rawValue: Int(c.a))!, c.b, c.c)
            case .world:
                if Int(c.a) != world { world = Int(c.a); step = 0; clock = 0 }
            case .mix: mix = mixTarget
            case .intensity: intensity = c.a
            case .playing: playing = c.a > 0
            }
        }
        inboxCount = 0
        rollSpeed += (rollTarget.speed - rollSpeed) * 0.2
        rollLevel += (rollTarget.level - rollLevel) * 0.25
        rollPan += (rollTarget.pan - rollPan) * 0.2
        lock.unlock()
    }

    /// Cut-off, grain rate and grain pitch of the surface in each world.
    private static let surfaces: [(cut: Float, rate: Float, pitch: Float, ring: Float)] = [
        (900, 38, 2100, 0.965), (2300, 14, 3900, 0.992), (700, 55, 1300, 0.95), (600, 16, 2600, 0.99),
        (420, 22, 700, 0.985), (1100, 70, 2600, 0.94), (1900, 120, 3200, 0.9), (650, 45, 950, 0.972),
        (800, 30, 1750, 0.988), (1200, 26, 3000, 0.992), (500, 12, 1500, 0.994), (1000, 80, 1600, 0.95)]

    /// Fills `frames` stereo samples.
    public func render(_ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>, frames: Int) {
        var done = 0
        while done < frames {
            drain()
            let n = min(64, frames - done)
            block(outL + done, outR + done, n)
            done += n
        }
    }

    private func block(_ outL: UnsafeMutablePointer<Float>, _ outR: UnsafeMutablePointer<Float>, _ n: Int) {
        // Sequencers advance in whole blocks, which is accurate to 1.5 ms.
        let stepLength = Int(Synth.rate * 60 / Synth.tempos[world] / 4)
        clock += n
        if clock >= stepLength {
            clock -= stepLength
            compose()
            step += 1
        }
        beat = Float(step) / 4 + Float(clock) / Float(stepLength) / 4
        ambientClock += n
        if ambientClock % 2240 < n { ambientClock = (ambientClock / 2240) * 2240; sprinkleTick() }

        let surface = Synth.surfaces[world]
        let speed = min(1.6, rollSpeed / 36)
        let cut = 1 - exp(-2 * .pi * surface.cut * (0.45 + speed * 0.7) / Synth.rate)
        let grainW = 2 * Float.pi * surface.pitch / Synth.rate
        let k1 = 2 * surface.ring * cos(grainW), k2 = -surface.ring * surface.ring
        let (rl, rr) = pan(rollPan * 0.55)
        let rollGain = rollLevel * mix.rolling * min(1, speed)

        // the bed of wind, water or rain behind everything
        let bedCut: [Float] = [240, 1500, 320, 180, 260, 2800, 900, 500, 200, 700, 140, 420]
        let bedAmp: [Float] = [0.16, 0.05, 0.2, 0.16, 0.34, 0.09, 0.09, 0.07, 0.07, 0.04, 0.22, 0.22]
        lfo += Float(n) / Synth.rate * 0.13
        let swell = 0.65 + 0.35 * sin(lfo * 2 * .pi) * sin(lfo * 0.77 * 2 * .pi)
        let bedK = 1 - exp(-2 * .pi * bedCut[world] * swell / Synth.rate)
        bedLevel += (bedAmp[world] * swell - bedLevel) * 0.01

        let duck: Float = playing ? 1 : 0.8

        for i in 0..<n {
            var l: Float = 0, r: Float = 0, send: Float = 0

            // rolling: a filtered rumble plus tiny grains ringing in the surface's own pitch
            if rollGain > 0.001 {
                let w = white()
                rumble += (w - rumble) * cut
                rumble2 += (rumble - rumble2) * cut
                grainLeft -= 1
                if grainLeft <= 0 {
                    grainLeft = 1 + Int(Synth.rate / (surface.rate * (0.3 + speed)) * (0.2 + 1.6 * abs(white())))
                    hit = white() * 0.5
                }
                seam += rollSpeed / Synth.rate
                if seam > 8 { seam -= 8; hit += 0.55 }  // a soft clack at each joint in the road
                let ringOut = hit * (1 - surface.ring) * 6 + k1 * res1 + k2 * res2
                res2 = res1
                res1 = ringOut
                hit = 0
                let roll = (rumble2 * 0.85 + ringOut * 0.085) * rollGain * 0.38
                l += roll * rl
                r += roll * rr
                send += roll * 0.06
            }

            let w = white()
            bed += (w - bed) * bedK
            bed2 += (bed - bed2) * bedK
            let air = bed2 * bedLevel * mix.ambience * 2.1
            l += air
            r += air * 0.85 + bed * bedLevel * mix.ambience * 0.085

            outL[i] = l
            outR[i] = r
            reverb.send[i] = send
        }

        for index in 0..<Synth.voiceCount {
            var v = voices[index]
            if !v.live { continue }
            let level = v.bus == 0 ? mix.effects : v.bus == 1 ? mix.music * duck * 0.62 : mix.ambience * 1.4
            var i = min(n, v.wait)
            v.wait -= i
            if v.isNoise {
                while i < n && v.age < v.life {
                    let w = white()
                    v.low += v.f * v.band
                    let high = w - v.low - v.damp * v.band
                    v.band += v.f * high
                    v.f = min(1.1, v.f * v.fMul)
                    let out = v.shape == 0 ? v.low : v.shape == 1 ? v.band : high
                    let env = Float(v.age) < v.attack ? Float(v.age) / v.attack : 1
                    if Float(v.age) >= v.attack { v.gain *= v.decay }
                    let x = out * v.gain * env * level
                    outL[i] += x * v.left
                    outR[i] += x * v.right
                    reverb.send[i] += x * v.send
                    v.age += 1
                    i += 1
                }
            } else {
                if v.glide != 1 && i < n && v.age < Int(Synth.rate * 0.25) {
                    // bend the pitch: recompute the rotation once a block
                    v.freq *= pow(v.glide, Float(n - i) / 32)
                    let w = 2 * Float.pi * min(v.freq, 12000) / Synth.rate
                    partials[index * 4].c = cos(w)
                    partials[index * 4].s = sin(w)
                }
                let base = index * 4
                while i < n && v.age < v.life {
                    var x: Float = 0
                    for k in 0..<v.count {
                        var p = partials[base + k]
                        let re = (p.re * p.c - p.im * p.s) * p.decay
                        p.im = (p.re * p.s + p.im * p.c) * p.decay
                        p.re = re
                        x += p.im
                        partials[base + k] = p
                    }
                    var env = Float(v.age) < v.attack ? Float(v.age) / v.attack : 1
                    let left = v.life - v.age
                    if left < 256 { env *= Float(left) / 256 }
                    x *= env * level
                    outL[i] += x * v.left
                    outR[i] += x * v.right
                    reverb.send[i] += x * v.send
                    v.age += 1
                    i += 1
                }
            }
            if v.age >= v.life { v.live = false }
            voices[index] = v
        }

        for i in 0..<n {
            let (wl, wr) = reverb.process(reverb.send[i])
            outL[i] = soft((outL[i] + wl) * mix.master * 1.7)
            outR[i] = soft((outR[i] + wr) * mix.master * 1.7)
        }
    }

    private func sprinkleTick() {
        ambientClock += 2240
        sprinkle()
        ambientClock -= 2240
        if ambientClock > 2240 * 1000 { ambientClock = 0 }
        ambientTicks += 1
    }
    private var ambientTicks = 0

    /// Gentle saturation: transparent when quiet, never beyond full scale.
    private func soft(_ x: Float) -> Float {
        let c = max(-3, min(3, x))
        return c * (27 + c * c) / (27 + 9 * c * c)
    }
}

/// A small room: four damped combs and two all-passes a side.
private final class Reverb {
    private struct Line {
        let data: UnsafeMutablePointer<Float>
        let size: Int
        var at = 0
        var store: Float = 0
        init(_ size: Int) {
            self.size = size
            data = .allocate(capacity: size)
            data.initialize(repeating: 0, count: size)
        }
        mutating func comb(_ x: Float) -> Float {
            let y = data[at]
            store = y * 0.68 + store * 0.32
            data[at] = x + store * 0.81
            at += 1
            if at == size { at = 0 }
            return y
        }
        mutating func allpass(_ x: Float) -> Float {
            let y = data[at]
            data[at] = x + y * 0.5
            at += 1
            if at == size { at = 0 }
            return y - x * 0.5
        }
    }

    let send = UnsafeMutablePointer<Float>.allocate(capacity: 64)
    private var a = Line(1116), b = Line(1277), c = Line(1422), d = Line(1617)
    private var e = Line(1139), f = Line(1300), g = Line(1445), h = Line(1640)
    private var p = Line(556), q = Line(225), r = Line(579), s = Line(248)

    init() { send.initialize(repeating: 0, count: 64) }

    func process(_ x: Float) -> (Float, Float) {
        let input = x * 0.22 + 1e-18  // the tiny offset keeps the tails out of denormals
        let l = a.comb(input) + b.comb(input) + c.comb(input) + d.comb(input)
        let rr = e.comb(input) + f.comb(input) + g.comb(input) + h.comb(input)
        return (q.allpass(p.allpass(l)) * 0.55, s.allpass(r.allpass(rr)) * 0.55)
    }
}
