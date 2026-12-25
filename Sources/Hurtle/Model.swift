import Foundation
import HurtleCore

typealias Progress = HurtleCore.Progress  // Foundation has one too

enum Screen: Equatable { case menu, playing, paused, over, settings, balls, missions, records }

struct Settings: Codable, Equatable {
    var video = Video()
    var sound = true
    var master = 80.0, music = 55.0, effects = 90.0, rolling = 70.0, ambience = 65.0
    var sensitivity = 100.0
    var difficulty = Difficulty.normal
    var showSpeed = true
    var unlockAll = false
    var name = "Player"

    var mix: Mix {
        var m = Mix()
        m.master = Float(master) / 100
        m.music = Float(music) / 100
        m.effects = Float(effects) / 100
        m.rolling = Float(rolling) / 100
        m.ambience = Float(ambience) / 100
        return m
    }
}

struct Entry: Codable, Identifiable {
    var id = UUID()
    var name: String
    var score: Int
    var distance: Int
    var world: World
    var mode: Mode
    var difficulty: Difficulty
    var date: Date
}

struct Summary {
    var stats: RunStats
    var world: World
    var best: Bool
    var completed: [Mission]
    var recorded: Bool
}

struct Toast: Identifiable, Equatable {
    let id: Int
    var text: String
    var color: V3
    var left: Float
}

/// What the in-game display shows. Kept apart from `Model` so menus don't redraw during play.
final class HUD: ObservableObject {
    struct State: Equatable {
        var score = 0, gems = 0, multiplier = 1
        var chain = 0.0         // how much of the combo window is left
        var progress = 0.0      // through the current world
        var speed = 0
        var shield = false
        var magnet = 0, slow = 0, ghost = 0, double = 0  // tenths of a second
        var world = World.neon
        var lap = 0
        var banner = false
        var fps = 0
        var gpu = 0.0
    }
    @Published var state = State()
    @Published var toasts: [Toast] = []
}

/// Everything the menus show, plus what is saved between launches.
final class Model: ObservableObject {
    @Published var screen: Screen = .menu
    @Published var settings: Settings { didSet { save(settings, "settings"); if settings != oldValue { onSettings?() } } }
    @Published var progress: Progress { didSet { save(progress, "progress"); onSettings?() } }
    @Published var entries: [Entry]
    @Published var summary: Summary?
    @Published var mode = Mode.endless
    @Published var startWorld = 0
    let hud = HUD()

    var onSettings: (() -> Void)?
    var onPlay: (() -> Void)?
    var onMenu: (() -> Void)?
    var onResume: (() -> Void)?
    var onSound: ((Sfx) -> Void)?
    var onQuit: (() -> Void)?
    var back: Screen = .menu
    private let store: UserDefaults?

    init(persist: Bool) {
        let store: UserDefaults? = persist ? .standard : nil
        self.store = store
        func load<T: Decodable>(_ key: String) -> T? {
            store?.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        settings = load("settings") ?? Settings()
        progress = load("progress") ?? Progress()
        entries = load("records") ?? []
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { store?.set(data, forKey: key) }
    }

    var unlockedWorlds: Int { settings.unlockAll ? World.allCases.count : progress.furthestWorld + 1 }

    func best(_ mode: Mode) -> Int { entries.first { $0.mode == mode }?.score ?? 0 }

    func record(_ entry: Entry) {
        entries.append(entry)
        entries.sort { $0.score > $1.score }
        // Keep the best of all time and everything recent, so the short tabs stay right.
        let month = Date().addingTimeInterval(-31 * 86400)
        entries = entries.enumerated().filter { $0.offset < 60 || $0.element.date > month }.prefix(400).map(\.element)
        save(entries, "records")
    }

    func open(_ target: Screen) {
        onSound?(.click)
        back = screen
        screen = target
    }

    func close() {
        onSound?(.click)
        screen = back
    }
}
