/// The ten worlds a run passes through, in order. After the last one they repeat, faster.
public enum World: Int, CaseIterable {
    case neon, glacier, foundry, orbit, abyss, tempest, dunes, clockwork, prism, void

    public var name: String {
        switch self {
        case .neon: return "Neon Causeway"
        case .glacier: return "Glass Glacier"
        case .foundry: return "The Foundry"
        case .orbit: return "Low Orbit"
        case .abyss: return "The Abyss"
        case .tempest: return "Tempest"
        case .dunes: return "Sunken Dunes"
        case .clockwork: return "Clockwork"
        case .prism: return "Prism"
        case .void: return "The Void"
        }
    }
    public var hint: String {
        switch self {
        case .neon: return "Stay on the road"
        case .glacier: return "Ice: the ball slides"
        case .foundry: return "Time the pistons"
        case .orbit: return "Low gravity, long jumps"
        case .abyss: return "Currents drag sideways"
        case .tempest: return "Gusts of wind"
        case .dunes: return "Banked roads"
        case .clockwork: return "Mind the turning arms"
        case .prism: return "Forks and twists"
        case .void: return "The road appears as you go"
        }
    }
    public var grip: Float {
        switch self {
        case .glacier: return 1.1
        case .orbit: return 3.2
        case .abyss: return 4.6
        default: return 4.0
        }
    }
    public var gravity: Float { self == .orbit ? 14 : 30 }
    /// Sideways acceleration from currents and wind, as a function of distance.
    public func drift(at s: Float) -> Float {
        switch self {
        case .abyss: return 7 * sinf32(s * 0.045)
        case .tempest: return 11 * max(0, sinf32(s * 0.06)) * (sinf32(s * 0.0071) > 0 ? 1 : -1)
        default: return 0
        }
    }
}

import Foundation
@inline(__always) private func sinf32(_ x: Float) -> Float { Foundation.sin(x) }
