import Foundation

/// What one run achieved, for missions and the summary screen.
public struct RunStats: Sendable {
    public var score, distance, gems, nearMisses, multiplier, powers, worlds: Int
    public var mode: Mode
    public init(_ game: Game) {
        score = game.score
        distance = Int(game.s)
        gems = game.gems
        nearMisses = game.nearMisses
        multiplier = game.bestMultiplier
        powers = game.powers
        worlds = game.zone - game.track.startZone + 1
        mode = game.config.mode
    }
}

public struct Mission: Codable, Equatable, Sendable {
    public enum Kind: Int, Codable, CaseIterable, Sendable { case distance, gems, near, multiplier, powers, worlds, score }
    public var kind: Kind
    public var tier: Int
    public init(kind: Kind, tier: Int) { self.kind = kind; self.tier = tier }

    public var target: Int {
        switch kind {
        case .distance: return 800 + 600 * tier
        case .gems: return 30 + 20 * tier
        case .near: return 3 + 3 * tier
        case .multiplier: return min(8, 3 + tier)
        case .powers: return 2 + tier
        case .worlds: return min(12, 2 + tier)
        case .score: return 3000 + 4000 * tier
        }
    }
    public var reward: Int { 50 + 25 * tier }
    public var text: String {
        switch kind {
        case .distance: return "Roll \(target) m in one run"
        case .gems: return "Collect \(target) gems in one run"
        case .near: return "\(target) near misses in one run"
        case .multiplier: return "Reach a x\(target) combo"
        case .powers: return "Grab \(target) power-ups in one run"
        case .worlds: return "Visit \(target) worlds in one run"
        case .score: return "Score \(target) points"
        }
    }
    public func value(_ r: RunStats) -> Int {
        switch kind {
        case .distance: return r.distance
        case .gems: return r.gems
        case .near: return r.nearMisses
        case .multiplier: return r.multiplier
        case .powers: return r.powers
        case .worlds: return r.worlds
        case .score: return r.score
        }
    }
}

public struct Skin: Sendable {
    public let name: String
    public let price: Int
    public let color: SIMD3<Float>
    public let stripe: SIMD3<Float>
    public let pattern: Int
}

/// Everything that carries over between runs.
public struct Progress: Codable, Equatable, Sendable {
    public static let skins: [Skin] = [
        Skin(name: "Ember", price: 0, color: [1.0, 0.55, 0.08], stripe: [0.14, 0.05, 0.02], pattern: 0),
        Skin(name: "Frost", price: 120, color: [0.65, 0.9, 1.0], stripe: [0.1, 0.25, 0.6], pattern: 1),
        Skin(name: "Lime Soda", price: 250, color: [0.55, 1.0, 0.25], stripe: [0.02, 0.2, 0.08], pattern: 2),
        Skin(name: "Eight Ball", price: 400, color: [0.06, 0.06, 0.07], stripe: [0.95, 0.95, 0.9], pattern: 3),
        Skin(name: "Bubblegum", price: 600, color: [1.0, 0.45, 0.75], stripe: [1.0, 0.95, 0.98], pattern: 0),
        Skin(name: "Chrome", price: 900, color: [0.85, 0.87, 0.92], stripe: [0.85, 0.87, 0.92], pattern: 4),
        Skin(name: "Magma", price: 1300, color: [0.12, 0.02, 0.0], stripe: [1.6, 0.45, 0.02], pattern: 5),
        Skin(name: "Galaxy", price: 1800, color: [0.12, 0.05, 0.3], stripe: [0.8, 0.6, 1.4], pattern: 6),
        Skin(name: "Gold", price: 3000, color: [1.0, 0.76, 0.22], stripe: [1.3, 1.05, 0.45], pattern: 4),
    ]

    public var bank = 0
    public var owned: Set<Int> = [0]
    public var skin = 0
    public var missions = [Mission(kind: .gems, tier: 0), Mission(kind: .near, tier: 0), Mission(kind: .distance, tier: 0)]
    public var furthestWorld = 0
    public var runs = 0
    public var totalDistance = 0
    public var totalGems = 0
    public var totalNear = 0
    public var next = 3  // which mission kind comes after

    public init() {}

    /// Banks a finished run and returns the missions it completed.
    public mutating func finish(_ run: RunStats, furthest: Int) -> [Mission] {
        runs += 1
        totalDistance += run.distance
        totalGems += run.gems
        totalNear += run.nearMisses
        bank += run.gems
        furthestWorld = max(furthestWorld, min(World.allCases.count - 1, furthest))
        if run.mode == .zen { return [] }
        var done: [Mission] = []
        for i in missions.indices where missions[i].value(run) >= missions[i].target {
            let m = missions[i]
            done.append(m)
            bank += m.reward
            var kind = Mission.Kind.allCases[next % Mission.Kind.allCases.count]
            while missions.contains(where: { $0.kind == kind }) {
                next += 1
                kind = Mission.Kind.allCases[next % Mission.Kind.allCases.count]
            }
            next += 1
            missions[i] = Mission(kind: kind, tier: m.tier + (m.kind.rawValue % 2 == 0 ? 1 : 0))
        }
        return done
    }

    public mutating func buy(_ index: Int) -> Bool {
        guard Progress.skins.indices.contains(index) else { return false }
        if !owned.contains(index) {
            guard bank >= Progress.skins[index].price else { return false }
            bank -= Progress.skins[index].price
            owned.insert(index)
        }
        skin = index
        return true
    }
}
