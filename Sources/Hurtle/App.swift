import AppKit
import MetalKit
import SwiftUI
import HurtleCore

private enum Key {
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126, a: UInt16 = 0, d: UInt16 = 2
    static let space: UInt16 = 49, ret: UInt16 = 36, enter: UInt16 = 76, esc: UInt16 = 53
    static let m: UInt16 = 46, f: UInt16 = 3, p: UInt16 = 35, r: UInt16 = 15
}

final class App: NSObject, NSApplicationDelegate, MTKViewDelegate, NSWindowDelegate {
    private let model: Model
    private let renderer: Renderer
    private let audio: Audio?
    private var synth: Synth? { audio?.synth }
    private var window: NSWindow!
    private var view: MTKView!
    private var game: Game
    private var pilot = Autopilot()
    private var held: Set<UInt16> = []
    private var last = CACurrentMediaTime()
    private var lag: Float = 0
    private var bannerLeft: Float = 0
    private var overIn: Float = -1
    private var events: [Event] = []
    private var hidden = false
    private var stale = true  // a still screen needs drawing once
    private var lastSteer: Float = 0
    private var toasts: [Toast] = []
    private var toastID = 0
    private var hudIn: Float = 0
    private var frames = 0
    private var frameClock: Float = 0
    private var fps = 0
    private var announced: Set<Int> = []
    private var demoBeat: Float = 0

    private let autoplay: Bool
    private let quitAfter: Double
    private let selfTest: String?
    private let coast: Bool       // for measuring: a run with nobody steering and no autopilot
    private let background: Bool  // for testing: silent, never takes focus, never pauses itself

    init(renderer: Renderer, arguments: [String]) {
        self.renderer = renderer
        func value(_ flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        autoplay = arguments.contains("--autoplay")
        selfTest = value("--selftest")
        background = arguments.contains("--background")
        coast = arguments.contains("--coast")
        quitAfter = Double(value("--quit-after") ?? "") ?? 0
        model = Model(persist: !autoplay && selfTest == nil && !arguments.contains("--coast"))
        model.startWorld = max(0, min(11, Int(value("--world") ?? "") ?? 0))
        audio = background ? nil : Audio()
        game = Game(seed: 1, startZone: model.startWorld)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = NSRect(x: 0, y: 0, width: 1200, height: 780)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Hurtle"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .black
        window.contentMinSize = NSSize(width: 860, height: 640)
        window.collectionBehavior = .fullScreenPrimary
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("main")

        view = MTKView(frame: window.contentLayoutRect, device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.autoResizeDrawable = false
        (view.layer as? CAMetalLayer)?.maximumDrawableCount = 2  // one fewer full-screen buffer
        view.delegate = self
        let overlay = NSHostingView(rootView: Overlay(model: model))
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.width, .height]
        view.addSubview(overlay)
        window.contentView = view
        if background {
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        model.onPlay = { [weak self] in self?.play() }
        model.onMenu = { [weak self] in self?.showMenu() }
        model.onResume = { [weak self] in self?.resume() }
        model.onSound = { [weak self] in self?.synth?.play($0) }
        model.onSettings = { [weak self] in DispatchQueue.main.async { self?.apply() } }
        apply()
        synth?.setWorld(game.world)

        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.intercept(event)
        }
        if coast { model.mode = .zen }
        if autoplay || coast { play() }
        if let selfTest { Task { @MainActor in await self.runSelfTest(into: selfTest) } }
        if quitAfter > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + quitAfter) { NSApp.terminate(nil) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Pushes saved settings into the renderer, the synthesiser and the window.
    private func apply() {
        renderer.video = model.settings.video
        renderer.skin = Progress.skins[min(model.progress.skin, Progress.skins.count - 1)]
        synth?.setMix(model.settings.mix)
        audio?.running(model.settings.sound && model.settings.master > 0 && !hidden)
        resize()
    }

    /// Never render more pixels than the sharpness setting asks for.
    private func resize() {
        guard let window, let view else { return }
        let scale = min(CGFloat(model.settings.video.scale), window.backingScaleFactor)
        let size = CGSize(width: max(64, view.bounds.width * scale), height: max(64, view.bounds.height * scale))
        if view.drawableSize != size { view.drawableSize = size }
        stale = true
    }
    func windowDidResize(_ notification: Notification) { resize() }
    func windowDidChangeBackingProperties(_ notification: Notification) { resize() }

    // Stop drawing and sound whenever nobody is looking.
    func applicationDidResignActive(_ notification: Notification) {
        if autoplay || selfTest != nil || background { return }
        held.removeAll()
        if model.screen == .playing { model.screen = .paused }
        sleep(true)
    }
    func applicationDidBecomeActive(_ notification: Notification) { sleep(false) }
    func windowDidMiniaturize(_ notification: Notification) { sleep(true) }
    func windowDidDeminiaturize(_ notification: Notification) { sleep(false) }

    private func sleep(_ on: Bool) {
        hidden = on
        view?.isPaused = on
        if !on { last = CACurrentMediaTime() }
        audio?.running(!on && model.settings.sound && model.settings.master > 0)
    }

    // MARK: runs

    private static func dailySeed() -> UInt64 {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let year: Int = c.year ?? 0, month: Int = c.month ?? 0, day: Int = c.day ?? 0
        let stamp: Int = year * 10000 + month * 100 + day
        return UInt64(stamp)
    }

    private func play() {
        finishZen()
        let mode = model.mode
        let start = mode == .endless ? min(model.startWorld, model.unlockedWorlds - 1) : 0
        let seed = mode == .daily ? App.dailySeed() : autoplay ? 1 : UInt64.random(in: 1...UInt64.max)
        let config = Config(mode: mode, difficulty: mode == .daily ? .normal : model.settings.difficulty,
                            sensitivity: Float(model.settings.sensitivity / 100))
        game = Game(seed: seed, startZone: start, config: config)
        renderer.reset()
        overIn = -1
        lag = 0
        toasts = []
        announced = []
        model.hud.toasts = []
        model.summary = nil
        showBanner()
        publishHUD()
        model.screen = .playing
        synth?.setWorld(game.world)
        synth?.play(.start)
        window.makeFirstResponder(view)
    }

    private func showMenu() {
        finishZen()
        let world = model.startWorld
        game = Game(seed: UInt64.random(in: 1...UInt64.max), startZone: world)
        renderer.reset()
        model.screen = .menu
        synth?.setWorld(game.world)
        window.makeFirstResponder(view)
    }

    /// A Zen run only ends when you leave it, so bank it then.
    private func finishZen() {
        if game.config.mode == .zen && (model.screen == .paused || model.screen == .playing) && game.s > 50 { finish() }
    }

    private func resume() {
        model.screen = .playing
        last = CACurrentMediaTime()
        window.makeFirstResponder(view)
    }

    private func showBanner() {
        bannerLeft = 3.2
    }

    /// Banks the run: records, missions and gems.
    private func finish() {
        let stats = RunStats(game)
        let practice = game.track.startZone > model.progress.furthestWorld
        var progress = model.progress
        let furthest = practice ? progress.furthestWorld : game.zone
        let completed = practice ? [] : progress.finish(stats, furthest: furthest)
        let recorded = !practice && stats.mode != .zen && stats.score > 0
        let best = recorded && stats.score > model.best(stats.mode)
        if recorded {
            model.record(Entry(name: model.settings.name.isEmpty ? "Player" : model.settings.name, score: stats.score,
                               distance: stats.distance, world: game.world, mode: stats.mode,
                               difficulty: game.config.difficulty, date: Date()))
        }
        if progress != model.progress { model.progress = progress }
        model.summary = Summary(stats: stats, world: game.world, best: best, completed: completed, recorded: recorded)
    }

    // MARK: keys

    /// What the app passes on to macOS. Anything it passes on that nothing else wants is answered with the alert beep.
    private func intercept(_ event: NSEvent) -> NSEvent? { key(event) }

    private func key(_ event: NSEvent) -> NSEvent? {
        if event.modifierFlags.contains(.command) { return event }
        if window.firstResponder is NSTextView {  // typing a name or a number
            if event.keyCode == Key.ret || event.keyCode == Key.esc {
                if event.type == .keyDown { window.makeFirstResponder(view) }
                return nil
            }
            return event
        }
        let code = event.keyCode
        if event.type == .keyUp { held.remove(code); return nil }
        held.insert(code)
        if event.isARepeat { return nil }
        let confirm = code == Key.space || code == Key.ret || code == Key.enter
        switch model.screen {
        case .playing:
            if code == Key.esc || code == Key.p { model.screen = .paused; synth?.play(.click) }
            if code == Key.r { play() }
        case .paused:
            if code == Key.esc || code == Key.p || confirm { synth?.play(.click); resume() }
            if code == Key.r { play() }
        case .menu:
            if confirm { play() }
            let modes = Mode.allCases.count
            if code == Key.left || code == Key.a { model.mode = Mode(rawValue: (model.mode.rawValue + modes - 1) % modes)!; synth?.play(.hover) }
            if code == Key.right || code == Key.d { model.mode = Mode(rawValue: (model.mode.rawValue + 1) % modes)!; synth?.play(.hover) }
        case .over:
            if confirm || code == Key.r { play() }
            if code == Key.esc { synth?.play(.click); showMenu() }
        case .settings, .balls, .missions, .records:
            if code == Key.esc || confirm { model.close() }
        }
        if code == Key.m { model.settings.sound.toggle() }
        if code == Key.f { window.toggleFullScreen(nil) }
        return nil
    }

    // MARK: frame

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, now - last))
        last = now

        let screen = model.screen
        let playing = screen == .playing
        // Menus sit over a demo run.
        let demo = screen == .menu || (model.back == .menu && [.settings, .balls, .missions, .records].contains(screen))
        let dying = screen == .over && overIn > -1.5
        var target = playing || dying ? model.settings.video.fps : 30
        if ProcessInfo.processInfo.isLowPowerModeEnabled { target = min(target, 30) }
        if view.preferredFramesPerSecond != target { view.preferredFramesPerSecond = target }

        // a heavy slow-motion moment right after a crash
        let scale: Float = dying && game.dead ? 0.45 : 1

        if playing || demo {
            lag += dt * (playing ? game.timeScale : 1)
            while lag >= Game.dt {
                lag -= Game.dt
                var steer: Float = 0
                if demo || autoplay {
                    steer = pilot.drive(game)
                } else {
                    if held.contains(Key.left) || held.contains(Key.a) { steer -= 1 }
                    if held.contains(Key.right) || held.contains(Key.d) { steer += 1 }
                    if steer != lastSteer {
                        if steer != 0 { synth?.play(.steer, pan: steer) }
                        lastSteer = steer
                    }
                }
                events.removeAll(keepingCapacity: true)
                game.step(steer: steer, events: &events)
                if !events.isEmpty { handle(events, sound: !demo) }
                if demo && (game.dead || game.s > 1600 + Float(model.startWorld)) {
                    game = Game(seed: UInt64.random(in: 1...UInt64.max), startZone: model.startWorld)
                    renderer.reset()
                }
                if game.dead { break }
            }
        }
        if playing || demo || dying { renderer.update(game, dt: dt * scale) }

        synth?.setPlaying(playing)
        let rolling = (playing || demo) && game.grounded && !game.dead
        synth?.setRoll(speed: game.speed, level: rolling ? (demo ? 0.25 : 1) : 0, pan: game.u / 6)
        synth?.setIntensity(playing ? min(1, Float(game.multiplier - 1) / 5) : 0)
        demoBeat += dt * 1.5
        let beat = audio != nil && model.settings.sound ? synth!.beat : demoBeat

        if playing {
            updatePlaying(dt)
            if game.dead || (game.falling && !game.shield && game.config.mode != .zen) {
                finish()
                model.screen = .over
                overIn = 1.2
            }
        } else if screen == .over && overIn > -1.5 {
            // the crash plays out behind the results
            overIn -= dt
            if game.falling && !game.dead {
                events.removeAll(keepingCapacity: true)
                for _ in 0..<2 { game.step(steer: 0, events: &events) }
            }
        }

        // Paused and finished screens hold their last frame instead of redrawing it.
        guard playing || demo || dying || stale else { return }
        if let drawable = view.currentDrawable {
            stale = false
            renderer.render(game, into: drawable.texture, present: drawable, beat: beat)
        }
    }

    private func updatePlaying(_ dt: Float) {
        if bannerLeft > 0 { bannerLeft -= dt }
        for i in toasts.indices { toasts[i].left -= dt }
        frames += 1
        frameClock += dt
        if frameClock >= 0.5 {
            fps = Int((Float(frames) / frameClock).rounded())
            frames = 0
            frameClock = 0
        }
        // Tell the player the moment a mission is met.
        let stats = RunStats(game)
        for (i, m) in model.progress.missions.enumerated() where game.config.mode != .zen && !announced.contains(i) && m.value(stats) >= m.target {
            announced.insert(i)
            toast("MISSION COMPLETE  +\(m.reward)", V3(0.4, 1, 0.5), 2.5)
            synth?.play(.mission)
        }
        hudIn -= dt
        if hudIn <= 0 {
            hudIn = 1.0 / 15
            publishHUD()
        }
    }

    private func publishHUD() {
        var s = HUD.State()
        s.score = game.score
        s.gems = game.gems
        s.multiplier = game.multiplier
        s.chain = game.chain > 0 ? Double((game.chainLeft / Game.comboTime * 25).rounded() / 25) : 0
        s.progress = Double((game.zoneProgress * 200).rounded() / 200)
        s.speed = Int(game.speed * 3.6)
        s.shield = game.shield
        s.magnet = Int((game.magnet * 10).rounded(.up))
        s.slow = Int((game.slow * 10).rounded(.up))
        s.ghost = Int((game.ghost * 10).rounded(.up))
        s.double = Int((game.double * 10).rounded(.up))
        s.world = game.world
        s.lap = game.lap
        s.banner = bannerLeft > 0
        if model.settings.video.showFPS {
            s.fps = fps
            s.gpu = (renderer.gpuTime * 10000).rounded() / 10
        }
        if s != model.hud.state { model.hud.state = s }
        toasts.removeAll { $0.left <= 0 }
        if toasts != model.hud.toasts { model.hud.toasts = toasts }
    }

    private func toast(_ text: String, _ color: V3, _ time: Float = 1.1) {
        toastID += 1
        toasts.append(Toast(id: toastID, text: text, color: color, left: time))
        if toasts.count > 3 { toasts.removeFirst() }
        hudIn = 0
    }

    private func handle(_ events: [Event], sound: Bool) {
        for e in events {
            let pal = game.world.palette
            let loud: Synth? = sound ? synth : nil
            let pan = game.u / 7
            switch e {
            case .boost:
                loud?.play(.boost)
                renderer.shockwave(game, color: pal.accent, size: 1.4)
            case .launch:
                loud?.play(.launch)
                renderer.shockwave(game, color: pal.road, size: 0.8)
            case .land:
                loud?.play(.land, pan: pan)
                renderer.shake = 0.45
                renderer.landed()
                renderer.shockwave(game, color: pal.road)
                renderer.burst(game, color: pal.road, count: 22, force: 5)
            case .gem(let combo):
                loud?.play(.gem, value: Float(combo - 1), pan: pan)
                renderer.burst(game, color: V3(1.6, 1.2, 0.3), count: 10, force: 4)
            case .near(let side):
                loud?.play(.near, pan: side)
                renderer.burst(game, color: V3(1.8, 1.8, 2), count: 26, force: 5, side: side)
                renderer.pulse(pal.accent, 0.35)
                if sound { toast("CLOSE CALL  +\(25 * game.multiplier)", V3(0.75, 0.95, 1)) }
            case .multiplier(let m):
                loud?.play(.multiplier, value: Float(m))
                renderer.shockwave(game, color: V3(1.2, 0.7, 0.15), size: 1.2)
            case .power(let kind):
                loud?.play(.power, value: Float(kind.rawValue))
                let color = Renderer.powerColor(kind)
                renderer.pulse(color, 0.55)
                renderer.shockwave(game, color: color, size: 1.6)
                renderer.burst(game, color: color, count: 30, force: 6)
                let names = ["", "SHIELD", "GEM MAGNET", "SLOW MOTION", "GHOST", "DOUBLE SCORE"]
                if sound { toast(names[kind.rawValue], color, 1.4) }
            case .shieldBreak:
                loud?.play(.shieldBreak)
                renderer.shake = 0.8
                renderer.flash = 0.4
                renderer.burst(game, color: V3(0.5, 1.1, 2.2), count: 60, force: 9, shards: true)
                renderer.pulse(V3(0.3, 0.6, 1.4), 0.7)
                if sound { toast("SHIELD BROKEN", V3(0.5, 0.8, 1), 1.4) }
            case .rescue:
                loud?.play(.rescue)
                renderer.shockwave(game, color: V3(0.6, 1.2, 2), size: 1.5)
                if sound && game.config.mode != .zen { toast("SAVED!", V3(0.6, 0.9, 1), 1.4) }
            case .bump(let side):
                loud?.play(.bump, pan: pan)
                renderer.shake = 0.3
                renderer.landed()
                renderer.shockwave(game, color: pal.danger, size: 0.8)
                renderer.burst(game, color: pal.danger, count: 14, force: 4, side: side)
            case .wall(let side):
                loud?.play(.wall, pan: side)
                renderer.burst(game, color: pal.accent, count: 12, force: 4, side: -side)
            case .hit:
                loud?.play(.shatter, pan: pan)
                renderer.shake = 1
                renderer.flash = 0.7
                renderer.burst(game, color: renderer.skin.color, count: 70, force: 10, shards: true)
                renderer.burst(game, color: pal.accent * 1.5, count: 90, force: 13)
                renderer.shockwave(game, color: renderer.skin.color, size: 2)
            case .fall:
                loud?.play(.fall, pan: pan)
            case .world(let w):
                loud?.play(.portal)
                renderer.flash = 0.6
                renderer.pulse(w.palette.accent, 0.8)
                synth?.setWorld(w)
                if model.screen == .playing { showBanner() }
            }
        }
    }

    // MARK: self-test

    /// Presses real keys in the running app and checks what happens.
    @MainActor
    private func runSelfTest(into dir: String) async {
        var failures = 0
        func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func event(_ code: UInt16, down: Bool, repeating: Bool = false) -> NSEvent? {
            NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
                             windowNumber: window.windowNumber, context: nil, characters: "",
                             charactersIgnoringModifiers: "", isARepeat: repeating, keyCode: code)
        }
        func send(_ code: UInt16, down: Bool) {
            if let e = event(code, down: down) { NSApp.postEvent(e, atStart: false) }
        }
        func tap(_ code: UInt16) async { send(code, down: true); send(code, down: false); await wait(0.3) }
        func check(_ label: String, _ ok: Bool) {
            print("\(ok ? "ok  " : "FAIL") \(label)")
            if !ok { failures += 1 }
        }
        func capture(_ name: String) async {
            await wait(0.8)
            guard let content = window.contentView?.subviews.last,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
            content.cacheDisplay(in: content.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }

        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await wait(1.5)
        check("starts on the menu", model.screen == .menu)
        await capture("ui-menu")
        await tap(Key.space)
        check("space starts a run", model.screen == .playing)
        for (label, code, sign) in [("right arrow", Key.right, Float(1)), ("left arrow", Key.left, -1),
                                    ("D", Key.d, 1), ("A", Key.a, -1)] {
            let before = game.u
            send(code, down: true)
            await wait(0.25)
            send(code, down: false)
            check("\(label) steers", (game.u - before) * sign > 0.3)
            await wait(0.1)
        }
        check("ball rolls forward", game.s > 20)
        await capture("ui-hud")
        await tap(Key.esc)
        check("esc pauses", model.screen == .paused)
        let frozen = game.s
        await wait(0.5)
        check("nothing moves while paused", game.s == frozen)
        await tap(Key.space)
        check("space resumes", model.screen == .playing)
        await tap(Key.r)
        for _ in 0..<80 where model.screen == .playing {
            send(Key.right, down: true)
            await wait(0.5)
        }
        send(Key.right, down: false)
        check("a bad run ends in game over", model.screen == .over)
        await capture("ui-over")
        check("the run was recorded", model.entries.count >= 1 && model.progress.runs >= 1)
        await tap(Key.space)
        check("space plays again", model.screen == .playing && game.s < 60)
        showMenu()
        model.progress.bank = 700
        for (screen, name) in [(Screen.settings, "ui-settings"), (.balls, "ui-balls"), (.missions, "ui-missions"), (.records, "ui-records")] {
            model.screen = .menu
            model.open(screen)
            await capture(name)
            await tap(Key.esc)
            check("esc closes \(name)", model.screen == .menu)
        }
        await tap(Key.right)
        check("arrows pick the mode on the menu", model.mode == .daily)
        await tap(Key.right)
        await tap(Key.space)
        check("zen starts", model.screen == .playing && game.config.mode == .zen)
        await tap(Key.space)
        let passed = [Key.left, Key.right, Key.a, Key.d, Key.space, Key.esc].filter { code in
            guard let e = event(code, down: true, repeating: true) else { return true }
            return intercept(e) != nil
        }
        check("game keys are not passed on to macOS, which would beep (\(passed.count) were)", passed.isEmpty)
        print("\(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}

func mainMenu() -> NSMenu {
    let bar = NSMenu()
    func add(_ title: String, _ items: [(String, Selector, String)]) {
        let item = NSMenuItem()
        let menu = NSMenu(title: title)
        for (t, action, key) in items { menu.addItem(withTitle: t, action: action, keyEquivalent: key) }
        item.submenu = menu
        bar.addItem(item)
    }
    add("Hurtle", [("Hide Hurtle", #selector(NSApplication.hide(_:)), "h"),
                   ("Quit Hurtle", #selector(NSApplication.terminate(_:)), "q")])
    add("Edit", [("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                 ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
    add("Window", [("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                   ("Close", #selector(NSWindow.performClose(_:)), "w"),
                   ("Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f")])
    return bar
}
