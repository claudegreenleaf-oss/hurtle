import SwiftUI
import HurtleCore

struct HUDView: View {
    @ObservedObject var hud: HUD
    let showSpeed: Bool
    let showFPS: Bool

    var body: some View {
        let s = hud.state
        ZStack(alignment: .top) {
            // how far through this world
            Bar(value: s.progress, color: s.world.color, height: 4)

            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("\(s.gems)", systemImage: "diamond.fill")
                        .font(.game(20, .heavy)).foregroundStyle(.yellow)
                    Text(s.world.name.uppercased() + (s.lap > 0 ? "  ·  LAP \(s.lap + 1)" : ""))
                        .font(.game(10, .heavy)).tracking(2).foregroundStyle(.white.opacity(0.7))
                }
                .shadow(color: .black, radius: 3)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if showSpeed {
                        Text("\(s.speed)").font(.game(26, .black)).monospacedDigit() + Text(" km/h").font(.game(11, .bold))
                    }
                    if showFPS {
                        Text("\(s.fps) fps · \(String(format: "%.1f", s.gpu)) ms gpu").font(.game(10, .semibold)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 3)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            VStack(spacing: 6) {
                Heading(text: "\(s.score)", size: 40, glow: s.world.color)
                    .monospacedDigit()
                if s.multiplier > 1 {
                    VStack(spacing: 3) {
                        Text("×\(s.multiplier)")
                            .font(.game(18 + CGFloat(s.multiplier), .black))
                            .foregroundStyle(s.multiplier >= 6 ? Color.pink : s.multiplier >= 3 ? Color.orange : Color.white)
                            .shadow(color: .orange, radius: CGFloat(s.multiplier))
                        Bar(value: s.chain, color: .orange, height: 4).frame(width: 70)
                    }
                }
            }
            .padding(.top, 12)

            VStack {
                Spacer().frame(height: 140)
                if s.banner {
                    Heading(text: s.world.name.uppercased(), size: 34, glow: s.world.color)
                    Text(s.world.hint).font(.game(15, .semibold)).foregroundStyle(.white.opacity(0.9)).shadow(color: .black, radius: 3)
                }
                Spacer()
                VStack(spacing: 4) {
                    ForEach(hud.toasts) { t in
                        Text(t.text)
                            .font(.game(17, .black)).tracking(2)
                            .foregroundStyle(Color(t.color))
                            .shadow(color: .black.opacity(0.8), radius: 3)
                            .opacity(Double(min(1, t.left * 3)))
                    }
                }
                .padding(.bottom, 8)
                HStack(spacing: 10) {
                    if s.shield { chip("shield.fill", "SHIELD", .blue, nil) }
                    if s.magnet > 0 { chip("dot.radiowaves.left.and.right", "MAGNET", .red, Double(s.magnet) / 90) }
                    if s.slow > 0 { chip("hourglass", "SLOW", .teal, Double(s.slow) / 60) }
                    if s.ghost > 0 { chip("eye.slash.fill", "GHOST", .purple, Double(s.ghost) / 50) }
                    if s.double > 0 { chip("multiply.circle.fill", "DOUBLE", .orange, Double(s.double) / 100) }
                }
                .frame(height: 44)
                .padding(.bottom, 16)
            }
        }
        .allowsHitTesting(false)
    }

    private func chip(_ icon: String, _ name: String, _ color: Color, _ left: Double?) -> some View {
        VStack(spacing: 4) {
            Label(name, systemImage: icon).font(.game(11, .heavy)).foregroundStyle(.white)
            if let left { Bar(value: left, color: color, height: 3).frame(width: 66) }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.ink.opacity(0.8)))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(color.opacity(0.9), lineWidth: 1.5))
    }
}
