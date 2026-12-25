import SwiftUI
import HurtleCore

enum Screen: Equatable { case menu, playing, paused, over, settings, leaderboard }

struct Entry: Codable, Identifiable {
    var id = UUID()
    var name: String
    var score: Int
    var world: String
    var date: Date
}

/// Everything the overlay shows, plus the saved settings and scores.
final class Model: ObservableObject {
    @Published var screen: Screen = .menu
    @Published var score = 0
    @Published var gems = 0
    @Published var banner = ""
    @Published var hint = ""
    @Published var lap = 0
    @Published var entries: [Entry] = []
    @Published var sound: Bool { didSet { save(sound, "sound"); onSound?() } }
    @Published var volume: Double { didSet { save(volume, "volume"); onSound?() } }
    @Published var name: String { didSet { save(name, "name") } }

    var onSound: (() -> Void)?
    var onPlay: (() -> Void)?
    var onMenu: (() -> Void)?
    var onResume: (() -> Void)?
    var back: Screen = .menu
    private let store: UserDefaults?

    init(persist: Bool = true) {
        store = persist ? .standard : nil
        sound = store?.object(forKey: "sound") as? Bool ?? true
        volume = store?.object(forKey: "volume") as? Double ?? 70
        name = store?.string(forKey: "name") ?? "Player"
        if let data = store?.data(forKey: "scores"), let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        }
    }

    private func save(_ value: Any, _ key: String) { store?.set(value, forKey: key) }

    var best: Int { entries.first?.score ?? 0 }

    func record(score: Int, world: String) {
        let entry = Entry(name: name.isEmpty ? "Player" : name, score: score, world: world, date: Date())
        entries.append(entry)
        entries.sort { $0.score > $1.score }
        // Keep the best of all time and everything recent, so the short tabs stay right.
        let month = Date().addingTimeInterval(-31 * 86400)
        entries = entries.enumerated().filter { $0.offset < 50 || $0.element.date > month }.prefix(500).map(\.element)
        if let data = try? JSONEncoder().encode(entries) { save(data, "scores") }
    }

    func open(_ target: Screen) {
        back = screen
        screen = target
    }
}

private struct Button3D: View {
    let title: String
    var primary = false
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .heavy, design: .rounded))
                .tracking(3)
                .frame(width: 240, height: 46)
                .foregroundStyle(primary ? Color.black : Color.white)
                .background(RoundedRectangle(cornerRadius: 12)
                    .fill(primary ? Color.orange.opacity(over ? 1 : 0.92) : Color.white.opacity(over ? 0.22 : 0.10)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.35), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
    }
}

private struct Title: View {
    let text: String
    var size: CGFloat = 40
    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .black, design: .rounded))
            .tracking(size / 6)
            .foregroundStyle(.white)
            .shadow(color: .orange.opacity(0.8), radius: 14)
    }
}

struct Overlay: View {
    @ObservedObject var model: Model
    @State private var period = 3

    var body: some View {
        ZStack {
            switch model.screen {
            case .playing: hud
            case .menu:
                panel {
                    Title(text: "HURTLE", size: 72)
                    Text("Ten worlds. One ball. No brakes.").foregroundStyle(.white.opacity(0.75))
                    Spacer().frame(height: 10)
                    Button3D(title: "PLAY", primary: true) { model.onPlay?() }
                    Button3D(title: "SETTINGS") { model.open(.settings) }
                    Button3D(title: "LEADERBOARD") { model.open(.leaderboard) }
                    Button3D(title: "QUIT") { NSApp.terminate(nil) }
                    Text("← →  or  A D to steer").font(.callout).foregroundStyle(.white.opacity(0.6))
                }
            case .paused:
                panel {
                    Title(text: "PAUSED")
                    Button3D(title: "RESUME", primary: true) { model.onResume?() }
                    Button3D(title: "RESTART") { model.onPlay?() }
                    Button3D(title: "MENU") { model.onMenu?() }
                }
            case .over:
                panel {
                    Title(text: "GAME OVER")
                    Text("YOUR SCORE").font(.headline).foregroundStyle(.white.opacity(0.7))
                    Title(text: "\(model.score)", size: 56)
                    Text(model.score >= model.best && model.score > 0 ? "New best" : "Best \(model.best)")
                        .foregroundStyle(.orange)
                    Button3D(title: "PLAY AGAIN", primary: true) { model.onPlay?() }
                    Button3D(title: "LEADERBOARD") { model.open(.leaderboard) }
                    Button3D(title: "BACK") { model.onMenu?() }
                }
            case .settings:
                panel {
                    Title(text: "SETTINGS")
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("Sound", isOn: $model.sound).toggleStyle(.switch)
                        HStack {
                            Text("Volume")
                            Slider(value: $model.volume, in: 0...100)
                            TextField("", value: $model.volume, format: .number.precision(.fractionLength(0)))
                                .frame(width: 48)
                        }
                        HStack {
                            Text("Name")
                            TextField("Player", text: $model.name)
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(width: 300)
                    Button3D(title: "BACK", primary: true) { model.screen = model.back }
                }
            case .leaderboard:
                panel {
                    Title(text: "LEADERBOARD")
                    Picker("", selection: $period) {
                        ForEach(Array(["TODAY", "WEEK", "MONTH", "ALL TIME"].enumerated()), id: \.offset) {
                            Text($0.element).tag($0.offset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 340)
                    table
                    Button3D(title: "BACK", primary: true) { model.screen = model.back }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }

    private var table: some View {
        let since: [Date] = [Calendar.current.startOfDay(for: Date()), Date().addingTimeInterval(-7 * 86400),
                             Date().addingTimeInterval(-31 * 86400), .distantPast]
        let rows = Array(model.entries.filter { $0.date >= since[period] }.prefix(10).enumerated())
        return VStack(spacing: 5) {
            if rows.isEmpty { Text("No runs yet").foregroundStyle(.white.opacity(0.6)) }
            ForEach(rows, id: \.element.id) { i, e in
                HStack {
                    Text("\(i + 1)").frame(width: 28, alignment: .trailing)
                    Text(e.name).lineLimit(1)
                    Spacer()
                    Text(e.world).font(.caption).foregroundStyle(.white.opacity(0.55))
                    Text("\(e.score)").bold().monospacedDigit().frame(width: 64, alignment: .trailing)
                }
                .foregroundStyle(.white)
            }
        }
        .frame(width: 360, height: 230, alignment: .top)
    }

    private var hud: some View {
        VStack {
            HStack(alignment: .top) {
                Label("\(model.gems)", systemImage: "diamond.fill").foregroundStyle(.yellow)
                Spacer()
                VStack(spacing: 0) {
                    Title(text: "\(model.score)", size: 40)
                    if model.lap > 0 { Text("LAP \(model.lap + 1)").font(.caption.bold()).foregroundStyle(.orange) }
                }
                Spacer()
                Text("BEST \(model.best)").foregroundStyle(.white.opacity(0.7))
            }
            .font(.system(size: 16, weight: .bold, design: .rounded))
            .padding(18)
            Spacer().frame(height: 30)
            if !model.banner.isEmpty {
                Title(text: model.banner.uppercased(), size: 34)
                Text(model.hint).font(.title3).foregroundStyle(.white.opacity(0.85))
            }
            Spacer()
        }
    }

    private func panel<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 12, content: content)
            .padding(32)
            .background(RoundedRectangle(cornerRadius: 24).fill(.black.opacity(0.55)))
    }
}
