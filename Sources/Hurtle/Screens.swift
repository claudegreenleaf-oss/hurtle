import SwiftUI
import HurtleCore

struct Overlay: View {
    @ObservedObject var model: Model

    var body: some View {
        ZStack {
            switch model.screen {
            case .playing: HUDView(hud: model.hud, showSpeed: model.settings.showSpeed, showFPS: model.settings.video.showFPS)
            case .menu: MainMenu(model: model)
            case .paused: PauseView(model: model)
            case .over: OverView(model: model)
            case .settings: SettingsView(model: model)
            case .balls: BallsView(model: model)
            case .missions: MissionsView(model: model)
            case .records: RecordsView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.colorScheme, .dark)
    }
}

private struct MissionRow: View {
    let mission: Mission
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "target").foregroundStyle(.orange)
            Text(mission.text).font(.game(12, .semibold)).foregroundStyle(.white)
            Spacer()
            Label("\(mission.reward)", systemImage: "diamond.fill").font(.game(11, .heavy)).foregroundStyle(.yellow)
        }
    }
}

struct MainMenu: View {
    @ObservedObject var model: Model

    private var world: World { World(rawValue: model.startWorld) ?? .neon }
    private var sound: (Sfx) -> Void { { model.onSound?($0) } }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Heading(text: "HURTLE", size: 66, glow: world.color)
                Text("Twelve worlds. One ball. No brakes.")
                    .font(.game(14, .semibold)).foregroundStyle(.white.opacity(0.85)).shadow(color: .black, radius: 3)
                Card(padding: 16) {
                    VStack(spacing: 11) {
                        Segments(options: Mode.allCases.map { ($0.name.uppercased(), $0) }, value: $model.mode, tint: world.color, sound: sound)
                        Text(blurb).font(.game(11, .medium)).foregroundStyle(.white.opacity(0.65))
                            .frame(height: 28, alignment: .center).multilineTextAlignment(.center)
                        GameButton(title: "PLAY", icon: "play.fill", primary: true, tint: world.color, width: nil, height: 54, sound: sound) {
                            model.onPlay?()
                        }
                        HStack(spacing: 8) {
                            GameButton(title: "BALLS", icon: "circle.circle.fill", width: nil, sound: sound) { model.open(.balls) }
                            GameButton(title: "MISSIONS", icon: "target", width: nil, sound: sound) { model.open(.missions) }
                        }
                        HStack(spacing: 8) {
                            GameButton(title: "RECORDS", icon: "trophy.fill", width: nil, sound: sound) { model.open(.records) }
                            GameButton(title: "SETTINGS", icon: "gearshape.fill", width: nil, sound: sound) { model.open(.settings) }
                        }
                    }
                }
                .frame(width: 330)
                Text("← →  or  A D  to steer     M  sound     F  full screen")
                    .font(.game(10, .bold)).foregroundStyle(.white.opacity(0.6)).shadow(color: .black, radius: 3)
            }
            Spacer(minLength: 20)
            VStack(alignment: .trailing, spacing: 12) {
                Card(padding: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            BallPreview(skin: Progress.skins[model.progress.skin], size: 40)
                            VStack(alignment: .leading) {
                                Text("BEST \(model.best(model.mode))").font(.game(18, .black)).foregroundStyle(.white)
                                Label("\(model.progress.bank) gems banked", systemImage: "diamond.fill")
                                    .font(.game(11, .bold)).foregroundStyle(.yellow)
                            }
                            Spacer()
                        }
                        Divider()
                        ForEach(Array(model.progress.missions.enumerated()), id: \.offset) { _, m in MissionRow(mission: m) }
                    }
                }
                .frame(width: 320)
                if model.mode == .endless {
                    Card(padding: 14) {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("START IN · \(world.name.uppercased())").font(.game(11, .heavy)).tracking(1.5).foregroundStyle(.white)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 6), spacing: 7) {
                                ForEach(World.allCases, id: \.rawValue) { w in worldChip(w) }
                            }
                            Text(model.unlockedWorlds < World.allCases.count ? "Reach a world to start from it" : "All worlds open")
                                .font(.game(10, .medium)).foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    .frame(width: 320)
                }
            }
        }
        .padding(.horizontal, 36)
    }

    private var blurb: String {
        switch model.mode {
        case .endless: return "Ride through world after world. It only gets faster."
        case .daily: return "Today's course, the same for every try. Beat your best."
        case .zen: return "No falling, no crashing. Just roll, collect and listen."
        }
    }

    private func worldChip(_ w: World) -> some View {
        let open = w.rawValue < model.unlockedWorlds
        let chosen = w.rawValue == model.startWorld
        return Button {
            if open {
                model.onSound?(.click)
                model.startWorld = w.rawValue
                model.onMenu?()
            }
        } label: {
            RoundedRectangle(cornerRadius: 8)
                .fill(open ? AnyShapeStyle(LinearGradient(colors: [w.color, Color(w.palette.low)], startPoint: .top, endPoint: .bottom))
                           : AnyShapeStyle(Color.white.opacity(0.07)))
                .frame(height: 30)
                .overlay {
                    if open { Text("\(w.rawValue + 1)").font(.game(12, .black)).foregroundStyle(.white).shadow(color: .black, radius: 2) }
                    else { Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(.white.opacity(0.35)) }
                }
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white, lineWidth: chosen ? 2 : 0))
        }
        .buttonStyle(.plain)
        .help(open ? w.name : "Not reached yet")
    }
}

struct PauseView: View {
    @ObservedObject var model: Model
    var body: some View {
        Card(padding: 30) {
            VStack(spacing: 12) {
                Heading(text: "PAUSED", size: 36)
                GameButton(title: "RESUME", icon: "play.fill", primary: true, sound: model.onSound) { model.onResume?() }
                GameButton(title: "RESTART", icon: "arrow.counterclockwise", sound: model.onSound) { model.onPlay?() }
                GameButton(title: "SETTINGS", icon: "gearshape.fill", sound: model.onSound) { model.open(.settings) }
                GameButton(title: model.mode == .zen ? "END RUN" : "MENU", icon: "house.fill", sound: model.onSound) { model.onMenu?() }
            }
        }
    }
}

struct OverView: View {
    @ObservedObject var model: Model
    @State private var shown: Int?  // while the score is counting up

    var body: some View {
        if let s = model.summary {
            Card(padding: 26) {
                VStack(spacing: 10) {
                    Heading(text: s.stats.mode == .zen ? "REST" : "GAME OVER", size: 32, glow: s.world.color)
                    Text(s.world.name.uppercased()).font(.game(11, .heavy)).tracking(3).foregroundStyle(s.world.color)
                    Heading(text: "\(shown ?? s.stats.score)", size: 58, glow: .orange)
                    Text(!s.recorded ? "Practice run, not recorded" : s.best ? "★ NEW BEST ★" : "Best \(model.best(s.stats.mode))")
                        .font(.game(13, .heavy)).foregroundStyle(s.best ? Color.yellow : Color.white.opacity(0.6))
                    HStack(spacing: 8) {
                        stat("DISTANCE", "\(s.stats.distance) m")
                        stat("GEMS", "\(s.stats.gems)")
                        stat("NEAR MISSES", "\(s.stats.nearMisses)")
                        stat("BEST COMBO", "×\(s.stats.multiplier)")
                        stat("WORLDS", "\(s.stats.worlds)")
                    }
                    ForEach(Array(s.completed.enumerated()), id: \.offset) { _, m in
                        HStack {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                            Text(m.text).font(.game(12, .bold))
                            Text("+\(m.reward)").font(.game(12, .black)).foregroundStyle(.yellow)
                        }
                        .foregroundStyle(.white)
                    }
                    GameButton(title: "PLAY AGAIN", icon: "arrow.counterclockwise", primary: true, tint: s.world.color,
                               width: 300, height: 50, sound: model.onSound) { model.onPlay?() }
                    HStack(spacing: 8) {
                        GameButton(title: "RECORDS", icon: "trophy.fill", width: 146, sound: model.onSound) { model.open(.records) }
                        GameButton(title: "MENU", icon: "house.fill", width: 146, sound: model.onSound) { model.onMenu?() }
                    }
                    Text("SPACE to play again").font(.game(10, .bold)).foregroundStyle(.white.opacity(0.4))
                }
            }
            .task {
                for step in 1...20 {
                    let left = 1 - Double(step) / 20
                    shown = Int(Double(s.stats.score) * (1 - left * left * left))
                    if step % 2 == 0 { model.onSound?(.count) }
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
                shown = nil
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.game(17, .black)).foregroundStyle(.white)
            Text(title).font(.game(8, .heavy)).foregroundStyle(.white.opacity(0.55))
        }
        .frame(width: 82, height: 48)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.07)))
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    @State private var tab = 0

    var body: some View {
        Card(padding: 24) {
            VStack(spacing: 14) {
                Heading(text: "SETTINGS", size: 28)
                Segments(options: [("VIDEO", 0), ("SOUND", 1), ("PLAY", 2)], value: $tab, sound: model.onSound)
                VStack(alignment: .leading, spacing: 11) {
                    switch tab {
                    case 0: video
                    case 1: audio
                    default: play
                    }
                }
                .frame(height: 320, alignment: .top)
                GameButton(title: "DONE", primary: true, sound: model.onSound) { model.close() }
            }
            .frame(width: 400)
        }
    }

    @ViewBuilder private var video: some View {
        HStack {
            Text("Preset").font(.game(13, .semibold)).foregroundStyle(.white)
            Spacer()
            GameButton(title: "BATTERY", width: 110, height: 28, sound: model.onSound) {
                var v = model.settings.video
                v.bloom = false; v.fps = 30; v.scale = 1; v.particles = 0.3; v.lens = false
                model.settings.video = v
            }
            GameButton(title: "GORGEOUS", width: 110, height: 28, sound: model.onSound) {
                var v = model.settings.video
                v.bloom = true; v.fps = 60; v.scale = 2; v.particles = 1; v.lens = true
                model.settings.video = v
            }
        }
        row("Frame rate") { Segments(options: [("30", 30), ("60", 60), ("120", 120)], value: $model.settings.video.fps, sound: model.onSound) }
        Dial(title: "Sharpness", value: $model.settings.video.scale, range: 0.75...2, decimals: 2, sound: model.onSound)
        Dial(title: "Particles", value: percent($model.settings.video.particles), sound: model.onSound)
        Dial(title: "Shake", value: percent($model.settings.video.shake), sound: model.onSound)
        Switch(title: "Bloom glow", on: $model.settings.video.bloom, sound: model.onSound)
        Switch(title: "Speed lines and lens fringe", on: $model.settings.video.lens, sound: model.onSound)
        Switch(title: "Calm flashes", note: "Softer lightning and impacts", on: $model.settings.video.calm, sound: model.onSound)
        Switch(title: "Show frame rate", on: $model.settings.video.showFPS, sound: model.onSound)
    }

    @ViewBuilder private var audio: some View {
        Switch(title: "Sound", on: $model.settings.sound, sound: model.onSound)
        Dial(title: "Master", value: $model.settings.master, sound: model.onSound)
        Dial(title: "Music", value: $model.settings.music, sound: model.onSound)
        Dial(title: "Effects", value: $model.settings.effects, sound: model.onSound)
        Dial(title: "Rolling", value: $model.settings.rolling, sound: model.onSound)
        Dial(title: "Ambience", value: $model.settings.ambience, sound: model.onSound)
        Text("For pure ASMR: turn Music to 0, keep Rolling and Ambience up, and play Zen with headphones.")
            .font(.game(11, .medium)).foregroundStyle(.white.opacity(0.55))
        HStack(spacing: 8) {
            GameButton(title: "PURE ASMR", width: 140, height: 28, sound: model.onSound) {
                var s = model.settings
                s.music = 0; s.rolling = 100; s.ambience = 90; s.effects = 90
                model.settings = s
            }
            GameButton(title: "DEFAULT MIX", width: 140, height: 28, sound: model.onSound) {
                var s = model.settings
                let d = Settings()
                s.master = d.master; s.music = d.music; s.rolling = d.rolling; s.ambience = d.ambience; s.effects = d.effects
                model.settings = s
            }
        }
    }

    @ViewBuilder private var play: some View {
        row("Difficulty") {
            Segments(options: Difficulty.allCases.map { ($0.name.uppercased(), $0) }, value: $model.settings.difficulty, sound: model.onSound)
        }
        Text(["Slower, a free shield every run, 0.6× score.", "The intended ride.", "Faster, 1.5× score."][model.settings.difficulty.rawValue])
            .font(.game(11, .medium)).foregroundStyle(.white.opacity(0.55))
        Dial(title: "Steering", value: $model.settings.sensitivity, range: 60...150, sound: model.onSound)
        Switch(title: "Speedometer", on: $model.settings.showSpeed, sound: model.onSound)
        Switch(title: "Open every world", note: "Practice starts are not recorded", on: $model.settings.unlockAll, sound: model.onSound)
        row("Your name") {
            TextField("Player", text: $model.settings.name)
                .textFieldStyle(.plain).font(.game(13, .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 10).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.1)))
        }
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.game(13, .semibold)).foregroundStyle(.white).frame(width: 92, alignment: .leading)
            content()
        }
    }

    private func percent(_ b: Binding<Double>) -> Binding<Double> {
        Binding(get: { (b.wrappedValue * 100).rounded() }, set: { b.wrappedValue = $0 / 100 })
    }
}

struct BallsView: View {
    @ObservedObject var model: Model

    var body: some View {
        Card(padding: 24) {
            VStack(spacing: 14) {
                Heading(text: "BALLS", size: 28)
                Label("\(model.progress.bank) gems", systemImage: "diamond.fill").font(.game(15, .heavy)).foregroundStyle(.yellow)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(130), spacing: 10), count: 3), spacing: 10) {
                    ForEach(Progress.skins.indices, id: \.self) { i in tile(i) }
                }
                Text("Every gem you collect is banked. Missions pay extra.").font(.game(11, .medium)).foregroundStyle(.white.opacity(0.55))
                GameButton(title: "DONE", primary: true, sound: model.onSound) { model.close() }
            }
            .frame(width: 420)
        }
    }

    private func tile(_ i: Int) -> some View {
        let skin = Progress.skins[i]
        let owned = model.progress.owned.contains(i)
        let chosen = model.progress.skin == i
        let affordable = owned || model.progress.bank >= skin.price
        return Button {
            var p = model.progress
            if p.buy(i) {
                model.onSound?(owned ? .click : .mission)
                model.progress = p
            } else {
                model.onSound?(.wall)
            }
        } label: {
            VStack(spacing: 6) {
                BallPreview(skin: skin, size: 48).opacity(affordable ? 1 : 0.45)
                Text(skin.name).font(.game(12, .heavy)).foregroundStyle(.white)
                if chosen { Text("ROLLING").font(.game(10, .black)).foregroundStyle(.green) }
                else if owned { Text("OWNED").font(.game(10, .bold)).foregroundStyle(.white.opacity(0.5)) }
                else { Label("\(skin.price)", systemImage: "diamond.fill").font(.game(10, .heavy)).foregroundStyle(affordable ? Color.yellow : Color.white.opacity(0.4)) }
            }
            .frame(width: 130, height: 106)
            .background(RoundedRectangle(cornerRadius: 14).fill(.white.opacity(chosen ? 0.14 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(chosen ? Color.green : Color.white.opacity(0.1), lineWidth: chosen ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct MissionsView: View {
    @ObservedObject var model: Model

    var body: some View {
        let p = model.progress
        Card(padding: 24) {
            VStack(alignment: .leading, spacing: 12) {
                Heading(text: "MISSIONS", size: 28).frame(maxWidth: .infinity)
                ForEach(Array(p.missions.enumerated()), id: \.offset) { _, m in
                    MissionRow(mission: m)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.07)))
                }
                Text("Finish one and a harder one takes its place.").font(.game(11, .medium)).foregroundStyle(.white.opacity(0.55))
                Divider()
                Text("LIFETIME").font(.game(11, .heavy)).tracking(2).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 18) {
                    total("\(p.runs)", "runs")
                    total(String(format: "%.1f", Double(p.totalDistance) / 1000), "km rolled")
                    total("\(p.totalGems)", "gems")
                    total("\(p.totalNear)", "near misses")
                    total("\(p.furthestWorld + 1)/12", "worlds")
                }
                GameButton(title: "DONE", primary: true, sound: model.onSound) { model.close() }.frame(maxWidth: .infinity)
            }
            .frame(width: 420)
        }
    }

    private func total(_ v: String, _ t: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).font(.game(17, .black)).foregroundStyle(.white)
            Text(t).font(.game(9, .bold)).foregroundStyle(.white.opacity(0.5))
        }
    }
}

struct RecordsView: View {
    @ObservedObject var model: Model
    @State private var period = 3
    @State private var mode = Mode.endless

    var body: some View {
        let since: [Date] = [Calendar.current.startOfDay(for: Date()), Date().addingTimeInterval(-7 * 86400),
                             Date().addingTimeInterval(-31 * 86400), .distantPast]
        let rows = Array(model.entries.filter { $0.mode == mode && $0.date >= since[period] }.prefix(10).enumerated())
        Card(padding: 24) {
            VStack(spacing: 12) {
                Heading(text: "RECORDS", size: 28)
                Segments(options: [("ENDLESS", Mode.endless), ("DAILY RUN", Mode.daily)], value: $mode, sound: model.onSound)
                Segments(options: [("TODAY", 0), ("WEEK", 1), ("MONTH", 2), ("ALL TIME", 3)], value: $period, sound: model.onSound)
                VStack(spacing: 4) {
                    if rows.isEmpty {
                        Text("No runs yet. Go set one.").font(.game(13, .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.top, 40)
                    }
                    ForEach(rows, id: \.element.id) { i, e in
                        HStack(spacing: 10) {
                            Text("\(i + 1)").font(.game(13, .black)).frame(width: 24)
                                .foregroundStyle(i == 0 ? Color.yellow : i == 1 ? Color(white: 0.8) : i == 2 ? Color.orange : Color.white.opacity(0.5))
                            Text(e.name).font(.game(13, .bold)).lineLimit(1)
                            Spacer()
                            Text(e.world.name).font(.game(10, .semibold)).foregroundStyle(e.world.color)
                            Text(e.difficulty.name).font(.game(10, .semibold)).foregroundStyle(.white.opacity(0.45)).frame(width: 44)
                            Text("\(e.score)").font(.game(14, .black)).monospacedDigit().frame(width: 70, alignment: .trailing)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(i % 2 == 0 ? 0.06 : 0)))
                    }
                }
                .frame(height: 250, alignment: .top)
                GameButton(title: "DONE", primary: true, sound: model.onSound) { model.close() }
            }
            .frame(width: 440)
        }
    }
}
