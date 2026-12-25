import AppKit
import ImageIO
import Metal
import SwiftUI
import UniformTypeIdentifiers
import HurtleCore

/// Headless rendering: a picture of every world and screen, plus the app icon.
enum Snapshot {
    static func writePNG(_ image: CGImage, _ path: String) {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let out = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(out, image, nil)
        CGImageDestinationFinalize(out)
    }

    private static let width = 1200, height = 780

    private static func scene(_ renderer: Renderer, _ game: Game) -> (CGImage, Double)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .shared
        guard let target = renderer.device.makeTexture(descriptor: d),
              let commands = renderer.render(game, into: target, present: nil, beat: 0.1) else { return nil }
        commands.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let image = pixels.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)?.makeImage()
        }
        return image.map { ($0, commands.gpuEndTime - commands.gpuStartTime) }
    }

    @MainActor
    private static func compose(_ scene: CGImage, _ model: Model) -> CGImage {
        let overlay = ImageRenderer(content: Overlay(model: model).frame(width: CGFloat(width), height: CGFloat(height)))
        guard let top = overlay.cgImage,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return scene }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(scene, in: rect)
        ctx.draw(top, in: rect)
        return ctx.makeImage() ?? scene
    }

    /// Lets the autopilot drive `distance` into a world.
    private static func advance(_ renderer: Renderer, world: Int, seed: UInt64, distance: Float,
                                until: ((Game) -> Bool)? = nil) -> Game {
        var game = Game(seed: seed, startZone: world)
        var pilot = Autopilot()
        var events: [Event] = []
        var tick = 0
        renderer.reset()
        while game.s < distance + 400 && !game.dead && !game.falling {
            events.removeAll(keepingCapacity: true)
            game.step(steer: pilot.drive(game), events: &events)
            tick += 1
            if tick % 2 == 0 && game.s > distance - 90 { renderer.update(game, dt: Game.dt * 2) }
            if game.s >= distance && game.grounded && until?(game) != false { break }
        }
        renderer.flash = 0
        return game
    }

    @MainActor
    static func run(_ renderer: Renderer, into dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = Model(persist: false)
        var timings: [Double] = []
        for world in World.allCases {
            for (n, distance) in [Float(230), 520].enumerated() {
                let game = advance(renderer, world: world.rawValue, seed: 2, distance: distance)
                guard let (image, gpu) = scene(renderer, game) else { fatalError("render failed") }
                timings.append(gpu)
                model.screen = .playing
                var s = HUD.State()
                s.score = game.score * 3; s.gems = game.gems; s.world = world; s.banner = n == 0
                s.speed = Int(game.speed * 3.6); s.progress = Double(game.zoneProgress)
                s.multiplier = n == 0 ? 1 : 4; s.chain = 0.7; s.shield = n == 1; s.magnet = n == 1 ? 60 : 0
                model.hud.state = s
                writePNG(compose(image, model), "\(dir)/world-\(world.rawValue)-\(n).png")
            }
        }
        // Every skin in one place, and the menus over a live scene.
        model.progress.bank = 700
        model.progress.owned = [0, 1, 2]
        model.progress.furthestWorld = 4
        model.record(Entry(name: "Player", score: 12840, distance: 2900, world: .orbit, mode: .endless, difficulty: .normal, date: Date()))
        model.record(Entry(name: "Player", score: 6120, distance: 1700, world: .foundry, mode: .endless, difficulty: .fierce, date: Date()))
        var game = advance(renderer, world: 0, seed: 4, distance: 260)
        model.summary = Summary(stats: RunStats(game), world: .neon, best: true,
                                completed: [Mission(kind: .gems, tier: 0)], recorded: true)
        if let (image, _) = scene(renderer, game) {
            for (screen, name) in [(Screen.menu, "menu"), (.paused, "paused"), (.over, "over"), (.settings, "settings"),
                                   (.balls, "balls"), (.missions, "missions"), (.records, "records")] {
                model.screen = screen
                writePNG(compose(image, model), "\(dir)/screen-\(name).png")
            }
        }
        for (i, skin) in Progress.skins.enumerated() {
            renderer.skin = skin
            game = advance(renderer, world: (i * 5) % 12, seed: 6, distance: 150)
            if let (image, _) = scene(renderer, game) { writePNG(image, "\(dir)/skin-\(i).png") }
        }
        // A crash, a moment after impact: nobody steers until the ball hits something.
        renderer.skin = Progress.skins[0]
        for seed in UInt64(1)...40 {
            var crash = Game(seed: seed, startZone: 0)
            var events: [Event] = []
            renderer.reset()
            while !crash.dead && !crash.falling && crash.s < 700 {
                events.removeAll(keepingCapacity: true)
                crash.step(steer: 0, events: &events)
            }
            if !crash.dead { continue }
            renderer.burst(crash, color: renderer.skin.color, count: 70, force: 10, shards: true)
            renderer.burst(crash, color: crash.world.palette.accent * 1.5, count: 90, force: 13)
            renderer.shockwave(crash, color: renderer.skin.color, size: 2)
            renderer.shake = 1
            for _ in 0..<9 { renderer.update(crash, dt: 1.0 / 60) }
            if let (image, _) = scene(renderer, crash) { writePNG(image, "\(dir)/crash.png") }
            break
        }
        print(String(format: "median GPU time per frame: %.2f ms", timings.sorted()[timings.count / 2] * 1000))
    }

    static func icon(to path: String) {
        let n = 1024
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        func colour(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        let space = CGColorSpaceCreateDeviceRGB()
        func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient {
            CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops)!
        }
        ctx.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(gradient([colour(0.5, 0.05, 0.45), colour(0.02, 0.01, 0.1)], [0, 1]),
                               start: CGPoint(x: 512, y: 520), end: CGPoint(x: 512, y: 924), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // setting sun
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: 262, y: 420, width: 500, height: 500))
        ctx.clip()
        ctx.drawLinearGradient(gradient([colour(1, 0.15, 0.6), colour(1, 0.85, 0.2)], [0, 1]),
                               start: CGPoint(x: 512, y: 480), end: CGPoint(x: 512, y: 920), options: [])
        ctx.setFillColor(colour(0.3, 0.03, 0.35))
        for k in 0..<6 { ctx.fill(CGRect(x: 250, y: 600 - CGFloat(k) * 34, width: 520, height: 6 + CGFloat(k) * 4)) }
        ctx.restoreGState()
        // road
        let road = CGMutablePath()
        road.move(to: CGPoint(x: 446, y: 600)); road.addLine(to: CGPoint(x: 578, y: 600))
        road.addLine(to: CGPoint(x: 1010, y: 90)); road.addLine(to: CGPoint(x: 14, y: 90)); road.closeSubpath()
        ctx.setFillColor(colour(0.02, 0.09, 0.14))
        ctx.addPath(road); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 36, color: colour(0.1, 1, 0.95))
        ctx.setStrokeColor(colour(0.55, 1, 0.98))
        ctx.setLineWidth(16)
        for (a, b) in [(CGPoint(x: 446, y: 600), CGPoint(x: 14, y: 90)), (CGPoint(x: 578, y: 600), CGPoint(x: 1010, y: 90))] {
            ctx.move(to: a); ctx.addLine(to: b)
        }
        ctx.strokePath()
        ctx.setLineWidth(6)
        for y: CGFloat in [190, 340, 450, 530] {
            let half = 66 + (600 - y) * 0.847
            ctx.move(to: CGPoint(x: 512 - half, y: y)); ctx.addLine(to: CGPoint(x: 512 + half, y: y))
        }
        ctx.strokePath()
        // ball
        ctx.setShadow(offset: .zero, blur: 70, color: colour(1, 0.55, 0.1))
        let frame = CGRect(x: 312, y: 180, width: 400, height: 400)
        ctx.setFillColor(colour(1, 0.55, 0.08))
        ctx.fillEllipse(in: frame)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addEllipse(in: frame)
        ctx.clip()
        ctx.setStrokeColor(colour(0.18, 0.05, 0.02))
        ctx.setLineWidth(52)
        for k in -1...1 {
            ctx.addEllipse(in: CGRect(x: 312 - 40, y: 340 + CGFloat(k) * 130, width: 480, height: 130))
        }
        ctx.strokePath()
        ctx.drawRadialGradient(gradient([colour(1, 1, 0.9, 0.9), colour(1, 0.8, 0.4, 0), colour(0.15, 0, 0, 0.8)], [0, 0.36, 1]),
                               startCenter: CGPoint(x: 432, y: 490), startRadius: 0, endCenter: CGPoint(x: 512, y: 380), endRadius: 290,
                               options: .drawsAfterEndLocation)
        if let image = ctx.makeImage() { writePNG(image, path) }
    }
}
