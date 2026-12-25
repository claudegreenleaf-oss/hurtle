import Foundation

/// The twelve worlds a run passes through, in order. After the last one they repeat, faster.
public enum World: Int, CaseIterable, Codable, Sendable {
    case neon, glacier, foundry, orbit, abyss, tempest, dunes, overgrowth, clockwork, prism, void, supernova

    public var name: String {
        ["Neon Causeway", "Glass Glacier", "The Foundry", "Low Orbit", "The Abyss", "Tempest",
         "Sunken Dunes", "Overgrowth", "Clockwork", "Prism", "The Void", "Supernova"][rawValue]
    }
    public var hint: String {
        ["Ride the light. Grab gems to build your combo",
         "Black ice: the ball keeps sliding",
         "Time the pistons and hammers",
         "Low gravity, long flights",
         "Deep currents drag you sideways",
         "Rain, lightning and hard gusts",
         "Banked roads and rolling boulders",
         "Bounce off the glowing caps",
         "Gears, shutters and turning arms",
         "Forks, lasers and corkscrews",
         "The road assembles as you arrive",
         "Everything at once"][rawValue]
    }
    /// How quickly sideways speed dies away once you stop steering.
    public var grip: Float {
        switch self {
        case .glacier: return 2.0
        case .orbit: return 6
        case .abyss: return 7
        default: return 8
        }
    }
    public var gravity: Float { self == .orbit ? 14 : 30 }
    /// Sideways acceleration from currents and wind, as a function of distance.
    public func drift(at s: Float) -> Float {
        switch self {
        case .abyss: return 12 * sin(s * 0.045)
        case .tempest: return 18 * max(0, sin(s * 0.06)) * (sin(s * 0.0071) > 0 ? 1 : -1)
        default: return 0
        }
    }
}
