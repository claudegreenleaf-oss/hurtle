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
    }

    func testOpeningNeedsNoSteering() {
        var g = Game(seed: 3)
        play(&g, seconds: 4, bot: false)
        XCTAssertFalse(g.dead)
        XCTAssertGreaterThan(g.s, 80)
    }

    func testDoingNothingEventuallyDies() {
        var g = Game(seed: 11)
        play(&g, seconds: 120, bot: false)
        XCTAssertTrue(g.dead)
    }

    /// Curves and banks must not move the ball: only steering, wind and currents do.
    func testCurvesDoNotPushTheBall() {
        for world in World.allCases where world != .abyss && world != .tempest {
            for seed in 1...6 {
                var g = Game(seed: UInt64(seed), startZone: world.rawValue)
                var events: [Event] = []
                while g.s < 700 && g.step(steer: 0, events: &events) {}
                XCTAssertEqual(g.u, 0, "\(world.name) seed \(seed)")
            }
        }
    }

    func testObstacleHitAndClear() {
        let o = Obstacle(kind: .block, s: 10, u: 0, halfW: 1, halfL: 1)
        XCTAssertTrue(o.hits(s: 10, u: 0, h: 0, radius: 0.6, t: 0))
        XCTAssertFalse(o.hits(s: 10, u: 3, h: 0, radius: 0.6, t: 0))
        XCTAssertFalse(o.hits(s: 10, u: 0, h: 3, radius: 0.6, t: 0))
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
}
