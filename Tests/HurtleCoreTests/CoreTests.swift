import XCTest
@testable import HurtleCore

final class CoreTests: XCTestCase {
    private func play(_ game: inout Game, seconds: Float, bot: Bool) {
        var pilot = Autopilot()
        var events: [Event] = []
        for _ in 0..<Int(seconds / Game.dt) {
            let steer = bot ? pilot.drive(game) : 0
            if !game.step(steer: steer, events: &events) { break }
        }
    }

    func testSameSeedSameRun() {
        var a = Game(seed: 7), b = Game(seed: 7)
        play(&a, seconds: 20, bot: false)
        play(&b, seconds: 20, bot: false)
        XCTAssertEqual(a.s, b.s)
        XCTAssertEqual(a.u, b.u)
        XCTAssertEqual(a.score, b.score)
    }

    func testOpeningNeedsNoSteering() {
        var g = Game(seed: 3)
        play(&g, seconds: 7, bot: false)
        XCTAssertFalse(g.dead)
        XCTAssertGreaterThan(g.s, 80)
        XCTAssertGreaterThan(g.gems, 0)
    }

    func testDoingNothingEventuallyDies() {
        var g = Game(seed: 11)
        play(&g, seconds: 120, bot: false)
        XCTAssertTrue(g.dead)
    }

    func testZenNeverEnds() {
        var g = Game(seed: 11, config: Config(mode: .zen))
        play(&g, seconds: 90, bot: false)
        XCTAssertFalse(g.dead)
        XCTAssertGreaterThan(g.s, 1500)
    }

    /// Curves and banks must not move the ball: only steering, wind, currents and bumpers do.
    func testCurvesDoNotPushTheBall() {
        for world in World.allCases where ![.abyss, .tempest, .overgrowth].contains(world) {
            for seed in 1...4 {
                var g = Game(seed: UInt64(seed), startZone: world.rawValue)
                var events: [Event] = []
                while g.s < 600 && g.step(steer: 0, events: &events) { if g.falling { break } }
                XCTAssertEqual(g.u, 0, "\(world.name) seed \(seed)")
            }
        }
    }

    func testReleasingTheKeyStopsTheBallQuickly() {
        var g = Game(seed: 2)
        var events: [Event] = []
        for _ in 0..<60 { g.step(steer: 1, events: &events) }
        let released = g.u
        for _ in 0..<120 { g.step(steer: 0, events: &events) }
        XCTAssertLessThan(g.u - released, 1.6, "overshoot after letting go")
    }

    func testObstacleHitAndClear() {
        let o = Obstacle(kind: .block, s: 10, u: 0, halfW: 1, halfL: 1)
        XCTAssertLessThan(o.clearance(s: 10, u: 0, h: 0, radius: 0.6, t: 0), 0)
        XCTAssertGreaterThan(o.clearance(s: 10, u: 3, h: 0, radius: 0.6, t: 0), 0)
        XCTAssertGreaterThan(o.clearance(s: 10, u: 0, h: 3, radius: 0.6, t: 0), 0)
    }

    func testMissionsPayAndAdvance() {
        var p = Progress()
        var g = Game(seed: 3)
        var run = RunStats(g)
        play(&g, seconds: 1, bot: false)
        run.gems = 40; run.nearMisses = 5; run.distance = 900
        let done = p.finish(run, furthest: 2)
        XCTAssertEqual(done.count, 3)
        XCTAssertGreaterThan(p.bank, 40)
        XCTAssertEqual(Set(p.missions.map(\.kind)).count, 3)
        XCTAssertTrue(p.buy(1))
        XCTAssertEqual(p.skin, 1)
        XCTAssertFalse(p.buy(8))
    }

    /// Every world must be passable: from each starting world the autopilot has to
    /// get through most of it on most seeds. Prints a table for tuning.
    func testEveryWorldIsPassable() {
        for world in World.allCases {
            var reached: [Int] = []
            for seed in 1...6 {
                var g = Game(seed: UInt64(seed), startZone: world.rawValue)
                var pilot = Autopilot()
                var events: [Event] = []
                while g.s < 900 && g.step(steer: pilot.drive(g), events: &events) {}
                reached.append(Int(g.s))
            }
            print("\(world.name): \(reached)")
            XCTAssertGreaterThanOrEqual(reached.filter { $0 >= 800 }.count, 4, "\(world.name) \(reached)")
        }
    }

    /// Renders every sound and every world's soundscape, and checks none of it is harsh:
    /// no clipping, no invalid samples, no hard edges. WAVs go to $HURTLE_WAV if set.
    func testSoundIsSoft() {
        let dir = ProcessInfo.processInfo.environment["HURTLE_WAV"]
        func render(_ synth: Synth, _ seconds: Float, _ name: String, maxStep: Float, _ during: (Int) -> Void = { _ in }) {
            let n = Int(seconds * Synth.rate)
            var l = [Float](repeating: 0, count: n), r = l
            l.withUnsafeMutableBufferPointer { lb in
                r.withUnsafeMutableBufferPointer { rb in
                    var at = 0
                    while at < n {
                        during(at)
                        let c = min(512, n - at)
                        synth.render(lb.baseAddress! + at, rb.baseAddress! + at, frames: c)
                        at += c
                    }
                }
            }
            var peak: Float = 0, jump: Float = 0, sum: Float = 0
            for i in 0..<n {
                XCTAssertTrue(l[i].isFinite && r[i].isFinite, name)
                peak = max(peak, abs(l[i]), abs(r[i]))
                if i > 0 { jump = max(jump, abs(l[i] - l[i - 1])) }
                sum += l[i] * l[i]
            }
            print(String(format: "%@ peak %.2f step %.3f rms %.3f", name, peak, jump, (sum / Float(n)).squareRoot()))
            XCTAssertLessThan(peak, 0.97, name)
            XCTAssertGreaterThan(peak, 0.01, name)
            XCTAssertLessThan(jump, maxStep, "\(name) has a click or harsh edge")
            if let dir { writeWAV("\(dir)/\(name).wav", l, r) }
        }
        var mix = Mix()
        for sfx in Sfx.allCases {
            let s = Synth()
            var quiet = mix
            quiet.music = 0; quiet.ambience = 0
            s.setMix(quiet)
            s.play(sfx, value: 3)
            render(s, 2, "sfx-\(sfx)", maxStep: 0.3)
        }
        for w in World.allCases {
            let s = Synth()
            mix = Mix()
            s.setMix(mix)
            s.setWorld(w)
            s.setPlaying(true)
            s.setIntensity(1)
            var gems: Float = 0
            render(s, 8, "world-\(w.rawValue)", maxStep: 0.4) { at in
                s.setRoll(speed: 32, level: 1, pan: 0)
                if at % (512 * 40) == 0 { s.play(.gem, value: gems); gems += 1 }
            }
        }
    }

    private func writeWAV(_ path: String, _ l: [Float], _ r: [Float]) {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + l.count * 4))
        d.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(2))
        put(UInt32(44100)); put(UInt32(44100 * 4)); put(UInt16(4)); put(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); put(UInt32(l.count * 4))
        for i in 0..<l.count {
            put(Int16(max(-1, min(1, l[i])) * 32767))
            put(Int16(max(-1, min(1, r[i])) * 32767))
        }
        FileManager.default.createFile(atPath: path, contents: d)
    }
}
