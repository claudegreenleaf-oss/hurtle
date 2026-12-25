import SwiftUI
import HurtleCore

extension Font {
    static func game(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font { .system(size: size, weight: weight, design: .rounded) }
}

extension Color {
    init(_ c: V3) { self.init(red: Double(min(1, c.x)), green: Double(min(1, c.y)), blue: Double(min(1, c.z))) }
    static let ink = Color(red: 0.04, green: 0.035, blue: 0.075)
}

/// A dark glass card. Solid rather than blurred: a live blur would be recomputed every frame.
struct Card<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color.ink.opacity(0.82)))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(
                LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }
}

struct GameButton: View {
    let title: String
    var icon: String?
    var primary = false
    var tint: Color = .orange
    var width: CGFloat? = 240
    var height: CGFloat = 44
    var sound: ((Sfx) -> Void)?
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button {
            sound?(.click)
            action()
        } label: {
            HStack(spacing: 9) {
                if let icon { Image(systemName: icon) }
                Text(title).tracking(2)
            }
            .font(.game(primary ? 20 : 14, .heavy))
            .frame(maxWidth: width ?? .infinity)
            .frame(height: height)
            .foregroundStyle(primary ? Color.ink : Color.white)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(primary ? AnyShapeStyle(LinearGradient(colors: [tint, tint.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                                  : AnyShapeStyle(Color.white.opacity(over ? 0.18 : 0.08)))
            }
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(over ? 0.7 : 0.2), lineWidth: 1))
            .shadow(color: primary ? tint.opacity(over ? 0.8 : 0.4) : .clear, radius: over ? 18 : 10)
            .scaleEffect(over ? 1.025 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: over)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            over = inside
            if inside { sound?(.hover) }
        }
    }
}

struct Segments<T: Hashable>: View {
    let options: [(String, T)]
    @Binding var value: T
    var tint: Color = .orange
    var sound: ((Sfx) -> Void)?

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.1) { label, option in
                Button {
                    sound?(.click)
                    value = option
                } label: {
                    Text(label)
                        .font(.game(12, .heavy))
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .foregroundStyle(value == option ? Color.ink : Color.white.opacity(0.8))
                        .background(RoundedRectangle(cornerRadius: 8).fill(value == option ? tint : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11).fill(.white.opacity(0.08)))
    }
}

struct Switch: View {
    let title: String
    var note: String?
    @Binding var on: Bool
    var sound: ((Sfx) -> Void)?
    var body: some View {
        Button {
            sound?(.click)
            on.toggle()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.game(13, .semibold)).foregroundStyle(.white)
                    if let note { Text(note).font(.game(10, .medium)).foregroundStyle(.white.opacity(0.5)) }
                }
                Spacer()
                Capsule().fill(on ? Color.orange : Color.white.opacity(0.16))
                    .frame(width: 40, height: 22)
                    .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).padding(3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A slider paired with a number you can type.
struct Dial: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...100
    var decimals = 0
    var sound: ((Sfx) -> Void)?
    @State private var lastTick = 0

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.game(13, .semibold)).foregroundStyle(.white).frame(width: 92, alignment: .leading)
            GeometryReader { geo in
                let span = range.upperBound - range.lowerBound
                let f = CGFloat((min(range.upperBound, max(range.lowerBound, value)) - range.lowerBound) / span)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14)).frame(height: 6)
                    Capsule().fill(Color.orange).frame(width: max(6, geo.size.width * f), height: 6)
                    Circle().fill(.white).frame(width: 15, height: 15).offset(x: (geo.size.width - 15) * f)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let x = Double(max(0, min(1, g.location.x / geo.size.width)))
                    var v = range.lowerBound + x * span
                    let unit = pow(10.0, Double(decimals))
                    v = (v * unit).rounded() / unit
                    value = v
                    let tick = Int(x * 16)
                    if tick != lastTick { lastTick = tick; sound?(.count) }
                })
            }
            .frame(height: 22)
            TextField("", value: $value, format: .number.precision(.fractionLength(decimals)))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.game(12, .semibold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.1)))
                .onChange(of: value) { v in
                    if v < range.lowerBound || v > range.upperBound { value = min(range.upperBound, max(range.lowerBound, v)) }
                }
        }
    }
}

struct Bar: View {
    var value: Double
    var color: Color
    var height: CGFloat = 5
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule().fill(color).frame(width: max(0, geo.size.width * CGFloat(min(1, value))))
            }
        }
        .frame(height: height)
    }
}

struct Heading: View {
    let text: String
    var size: CGFloat = 30
    var glow: Color = .orange
    var body: some View {
        Text(text)
            .font(.game(size, .black))
            .tracking(size / 8)
            .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.78)], startPoint: .top, endPoint: .bottom))
            .shadow(color: glow.opacity(0.85), radius: size / 3)
    }
}

/// A ball as it looks in play, for the shop.
struct BallPreview: View {
    let skin: Skin
    var size: CGFloat = 54

    var body: some View {
        Canvas { ctx, canvas in
            let r = canvas.width / 2
            let circle = Path(ellipseIn: CGRect(origin: .zero, size: canvas))
            ctx.clip(to: circle)
            ctx.fill(circle, with: .color(Color(skin.color)))
            let stripe = GraphicsContext.Shading.color(Color(skin.stripe))
            switch skin.pattern {
            case 0:
                for i in 0..<3 { ctx.fill(Path(CGRect(x: 0, y: r * (0.25 + CGFloat(i) * 0.65), width: r * 2, height: r * 0.26)), with: stripe) }
            case 1:
                for i in -3...6 {
                    var p = Path()
                    p.move(to: CGPoint(x: CGFloat(i) * r * 0.5, y: 0))
                    p.addLine(to: CGPoint(x: CGFloat(i) * r * 0.5 + r, y: r * 2))
                    ctx.stroke(p, with: stripe, lineWidth: r * 0.12)
                }
            case 2:
                for x in 0..<5 {
                    for y in 0..<5 where (x + y) % 2 == 0 {
                        ctx.fill(Path(CGRect(x: CGFloat(x) * r * 0.4, y: CGFloat(y) * r * 0.4, width: r * 0.4, height: r * 0.4)), with: stripe)
                    }
                }
            case 3:
                ctx.fill(Path(ellipseIn: CGRect(x: r * 0.55, y: r * 0.35, width: r * 0.9, height: r * 0.9)), with: stripe)
                ctx.draw(Text("8").font(.game(r * 0.66, .black)).foregroundColor(.black), at: CGPoint(x: r, y: r * 0.8))
            case 5:
                for i in 0..<7 {
                    var p = Path()
                    let a = CGFloat(i) * 0.9
                    p.move(to: CGPoint(x: r + cos(a) * r, y: r + sin(a) * r))
                    p.addLine(to: CGPoint(x: r + cos(a + 1.3) * r * 0.3, y: r + sin(a + 1.3) * r * 0.3))
                    p.addLine(to: CGPoint(x: r + cos(a + 2.6) * r, y: r + sin(a + 2.6) * r))
                    ctx.stroke(p, with: stripe, lineWidth: r * 0.09)
                }
            case 6:
                for i in 0..<26 {
                    let x = CGFloat((i * 73) % 97) / 97 * r * 2, y = CGFloat((i * 41) % 89) / 89 * r * 2
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 0.09, height: r * 0.09)), with: stripe)
                }
            default: break
            }
            // shading to make it round
            ctx.fill(circle, with: .radialGradient(
                Gradient(stops: [.init(color: .white.opacity(skin.pattern == 4 ? 0.95 : 0.7), location: 0), .init(color: .clear, location: 0.35),
                                 .init(color: .black.opacity(0.65), location: 1)]),
                center: CGPoint(x: r * 0.65, y: r * 0.55), startRadius: 0, endRadius: r * 1.6))
        }
        .frame(width: size, height: size)
        .shadow(color: Color(skin.color).opacity(0.55), radius: size * 0.18)
    }
}
