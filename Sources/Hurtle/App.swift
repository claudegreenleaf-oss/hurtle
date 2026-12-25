import AppKit
import MetalKit
import SwiftUI
import HurtleCore

private enum Key {
    static let left: UInt16 = 123, right: UInt16 = 124, a: UInt16 = 0, d: UInt16 = 2
    static let space: UInt16 = 49, ret: UInt16 = 36, enter: UInt16 = 76, esc: UInt16 = 53
    static let m: UInt16 = 46, f: UInt16 = 3, p: UInt16 = 35, r: UInt16 = 15
}

final class App: NSObject, NSApplicationDelegate, MTKViewDelegate, NSWindowDelegate {
    private let model: Model
    private let renderer: Renderer
    private let audio = Audio()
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

    private let autoplay: Bool
    private let startWorld: Int
    private let quitAfter: Double
    private let selfTest: String?
    private let background: Bool  // for testing: silent, never takes focus, never pauses itself
    private var stale = true  // a still screen needs drawing once

    init(renderer: Renderer, arguments: [String]) {
        self.renderer = renderer
        model = Model(persist: !arguments.contains("--autoplay") && !arguments.contains("--selftest"))
        func value(_ flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        autoplay = arguments.contains("--autoplay")
        startWorld = max(0, Int(value("--world") ?? "") ?? 0)
        quitAfter = Double(value("--quit-after") ?? "") ?? 0
        selfTest = value("--selftest")
        background = arguments.contains("--background")
        game = Game(seed: 1, startZone: startWorld)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = NSRect(x: 0, y: 0, width: 1100, height: 720)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Hurtle"
        window.contentMinSize = NSSize(width: 640, height: 520)
        window.collectionBehavior = .fullScreenPrimary
        window.delegate = self
        window.center()

        view = MTKView(frame: frame, device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.autoResizeDrawable = false
        view.delegate = self
        let overlay = NSHostingView(rootView: Overlay(model: model))
        overlay.frame = frame
        overlay.autoresizingMask = [.width, .height]
        view.addSubview(overlay)
        window.contentView = view
        resize()
        if background {
            window.orderBack(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        model.onPlay = { [weak self] in self?.play() }
        model.onMenu = { [weak self] in self?.showMenu() }
        model.onResume = { [weak self] in self?.resume() }
        model.onSound = { [weak self] in self?.applySound() }
        applySound()
        audio.setWorld(game.world)

        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.intercept(event)
        }
        if autoplay { play() }
        if let selfTest { Task { @MainActor in await self.runSelfTest(into: selfTest) } }
        if quitAfter > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + quitAfter) { NSApp.terminate(nil) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func applySound() {
        if background { audio.enabled = false; return }
        audio.volume = Float(min(100, max(0, model.volume))) / 100
        if audio.enabled != model.sound { audio.enabled = model.sound } else if model.sound && !hidden { audio.resume() }
    }

    /// Render at no more than 1.5x the window's point size: sharp enough, far fewer pixels than full Retina.
    private func resize() {
        let scale = min(1.5, window.backingScaleFactor)
        view.drawableSize = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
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
        if on { audio.suspend() } else { last = CACurrentMediaTime(); audio.resume() }
    }

    private func play() {
        game = Game(seed: autoplay ? 1 : UInt64.random(in: 1...UInt64.max), startZone: startWorld)
        renderer.reset()
        overIn = -1
        lag = 0
        model.score = 0
        model.gems = 0
        model.lap = game.lap
        showBanner()
        model.screen = .playing
        audio.resume()
        audio.setWorld(game.world)
        window.makeFirstResponder(view)
    }

    private func showMenu() {
        game = Game(seed: UInt64.random(in: 1...UInt64.max), startZone: Int.random(in: 0..<10))
        renderer.reset()
        model.screen = .menu
        audio.setWorld(game.world)
    }

    private func resume() {
        model.screen = .playing
        last = CACurrentMediaTime()
        window.makeFirstResponder(view)
    }

    private func showBanner() {
        model.banner = game.world.name
        model.hint = game.world.hint
        bannerLeft = 3
    }

    /// What the app passes on to macOS. Anything it passes on that nothing else wants is answered with the alert beep.
    private func intercept(_ event: NSEvent) -> NSEvent? { key(event) }

    private func key(_ event: NSEvent) -> NSEvent? {
        if event.modifierFlags.contains(.command) { return event }
        if window.firstResponder is NSTextView { return event }  // typing a name or volume
        let code = event.keyCode
        if event.type == .keyUp { held.remove(code); return nil }
        held.insert(code)
        if event.isARepeat { return nil }
        let confirm = code == Key.space || code == Key.ret || code == Key.enter
        switch model.screen {
        case .playing:
            if code == Key.esc || code == Key.p { model.screen = .paused }
            if code == Key.r { play() }
        case .paused:
            if code == Key.esc || code == Key.p || confirm { resume() }
        case .menu:
            if confirm { play() }
        case .over:
            if confirm || code == Key.r { play() }
            if code == Key.esc { showMenu() }
        case .settings, .leaderboard:
            if code == Key.esc || confirm { model.screen = model.back }
        }
        if code == Key.m { model.sound.toggle() }
        if code == Key.f { window.toggleFullScreen(nil) }
        return nil
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, now - last))
        last = now

        let playing = model.screen == .playing
        // The background demo behind the menus runs at half rate to stay cool.
        let demo = model.screen == .menu || (model.back == .menu && (model.screen == .settings || model.screen == .leaderboard))
        let dying = model.screen == .over && overIn >= 0
        let fps = playing || dying ? 60 : 30
        if view.preferredFramesPerSecond != fps { view.preferredFramesPerSecond = fps }

        if playing || demo || dying {
            lag += dt
            while lag >= Game.dt {
                lag -= Game.dt
                var steer: Float = 0
                if demo || autoplay {
                    steer = pilot.drive(game)
                } else if playing {
                    if held.contains(Key.left) || held.contains(Key.a) { steer -= 1 }
                    if held.contains(Key.right) || held.contains(Key.d) { steer += 1 }
                }
                events.removeAll(keepingCapacity: true)
                game.step(steer: steer, events: &events)
                handle(events, sound: !demo)
                if demo && (game.dead || game.s > 1500) {
                    game = Game(seed: UInt64.random(in: 1...UInt64.max), startZone: Int.random(in: 0..<10))
                    renderer.reset()
                }
            }
            renderer.update(game, dt: dt)
        }

        if playing {
            if game.score != model.score { model.score = game.score }
            if game.gemsTaken != model.gems { model.gems = game.gemsTaken }
            if bannerLeft > 0 {
                bannerLeft -= dt
                if bannerLeft <= 0 { model.banner = "" }
            }
            if game.dead || game.falling {
                model.record(score: game.score, world: game.world.name)
                model.screen = .over
                overIn = 1.2  // let the crash play out behind the panel
            }
        } else if overIn >= 0 {
            overIn -= dt
        }

        // Paused and finished screens hold their last frame instead of redrawing it.
        guard playing || demo || dying || stale else { return }
        if let drawable = view.currentDrawable, let pass = renderer.pass(into: drawable.texture) {
            stale = false
            _ = renderer.render(game, pass: pass, size: view.drawableSize, present: drawable)
        }
    }

    /// Presses real keys in the running app and checks what happens.
    @MainActor
    private func runSelfTest(into dir: String) async {
        var failures = 0
        func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        func send(_ code: UInt16, down: Bool) {
            if let e = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, characters: "",
                                        charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
        func tap(_ code: UInt16) async { send(code, down: true); send(code, down: false); await wait(0.3) }
        func check(_ label: String, _ ok: Bool) {
            print("\(ok ? "ok  " : "FAIL") \(label)")
            if !ok { failures += 1 }
        }
        func capture(_ name: String) {
            guard let content = window.contentView?.subviews.last,
                  let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
            content.cacheDisplay(in: content.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }

        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await wait(2)
        check("starts on the menu", model.screen == .menu)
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
        await tap(Key.esc)
        check("esc pauses", model.screen == .paused)
        let frozen = game.s
        await wait(0.5)
        check("nothing moves while paused", game.s == frozen)
        await tap(Key.space)
        check("space resumes", model.screen == .playing)
        // Hold right until the ball leaves the road or hits a wall for good.
        await tap(Key.r)
        for _ in 0..<60 where model.screen == .playing {
            send(Key.right, down: true)
            await wait(0.5)
        }
        send(Key.right, down: false)
        check("a bad run ends in game over", model.screen == .over)
        await wait(1.5)
        await tap(Key.space)
        check("space plays again", model.screen == .playing && game.s < 40)
        showMenu()
        model.open(.settings)
        await wait(1)
        capture("ui-settings")
        model.screen = .menu
        model.record(score: 4321, world: World.foundry.name)
        model.open(.leaderboard)
        await wait(1)
        capture("ui-leaderboard")
        model.screen = .menu
        await wait(0.5)
        await tap(Key.space)
        check("keys still work after visiting settings", model.screen == .playing)
        let passed = [Key.left, Key.right, Key.a, Key.d, Key.space, Key.esc].filter { code in
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, characters: "",
                                           charactersIgnoringModifiers: "", isARepeat: true, keyCode: code) else { return true }
            return intercept(e) != nil
        }
        check("game keys are not passed on to macOS, which would beep (\(passed.count) were)", passed.isEmpty)
        print("\(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }

    private func handle(_ events: [Event], sound: Bool) {
        for e in events {
            let pal = game.world.palette
            var name: String?
            switch e {
            case .boost: name = "boost"
            case .launch: name = "launch"
            case .land: name = "land"; renderer.shake = 0.5; renderer.burst(game, color: pal.road, count: 25, force: 5)
            case .gem: name = "gem"; renderer.burst(game, color: V3(1, 0.85, 0.3), count: 14, force: 4)
            case .hit: name = "hit"; renderer.shake = 1; renderer.flash = 0.8; renderer.burst(game, color: V3(1, 0.6, 0.15), count: 200, force: 11)
            case .fall: name = "fall"
            case .world(let w):
                name = "world"
                renderer.flash = 1
                audio.setWorld(w)
                if model.screen == .playing { model.lap = game.lap; showBanner() }
            }
            if sound, let name { audio.play(name) }
        }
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
