import AppKit
import ImageIO
import Metal
import SwiftUI
import UniformTypeIdentifiers
import HurtleCore

/// Headless rendering for CI: a picture of every world and screen, plus the app icon.
enum Snapshot {
    static func writePNG(_ image: CGImage, _ path: String) {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let out = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(out, image, nil)
        CGImageDestinationFinalize(out)
    }

    private static func scene(_ renderer: Renderer, _ game: Game, width: Int, height: Int) -> CGImage? {
        func texture(_ format: MTLPixelFormat, samples: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = [.renderTarget]
            d.storageMode = samples > 1 || format == .depth32Float ? .private : .shared
            return renderer.device.makeTexture(descriptor: d)
        }
        guard let colour = texture(.bgra8Unorm, samples: Renderer.samples),
              let resolve = texture(.bgra8Unorm, samples: 1),
              let depth = texture(.depth32Float, samples: Renderer.samples) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colour
        pass.colorAttachments[0].resolveTexture = resolve
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        guard let commands = renderer.render(game, pass: pass, size: CGSize(width: width, height: height), present: nil) else { return nil }
        commands.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        resolve.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        return pixels.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)?.makeImage()
        }
    }

    @MainActor
    private static func compose(_ scene: CGImage, _ model: Model) -> CGImage {
        let w = scene.width, h = scene.height
        let overlay = ImageRenderer(content: Overlay(model: model).frame(width: CGFloat(w), height: CGFloat(h)))
        guard let top = overlay.cgImage,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return scene }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(scene, in: rect)
        ctx.draw(top, in: rect)
        return ctx.makeImage() ?? scene
    }

    /// Lets the autopilot drive to `distance` into the starting world.
    private static func advance(_ renderer: Renderer, world: Int, seed: UInt64, distance: Float) -> Game {
        var game = Game(seed: seed, startZone: world)
        var pilot = Autopilot()
        var events: [Event] = []
        var tick = 0
        renderer.reset()
        while game.s < distance && !game.dead {
            game.step(steer: pilot.drive(game), events: &events)
            tick += 1
            if tick % 2 == 0 && game.s > distance - 80 { renderer.update(game, dt: Game.dt * 2) }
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
            for (n, distance) in [Float(230), 460].enumerated() {
                let game = advance(renderer, world: world.rawValue, seed: 2, distance: distance)
                let start = CACurrentMediaTime()
                guard let image = scene(renderer, game, width: 1100, height: 720) else { fatalError("render failed") }
                timings.append(CACurrentMediaTime() - start)
                model.screen = .playing
                model.score = game.score
                model.banner = n == 0 ? world.name : ""
                model.hint = world.hint
                writePNG(compose(image, model), "\(dir)/world-\(world.rawValue)-\(n).png")
            }
        }
        let game = advance(renderer, world: 0, seed: 4, distance: 200)
        if let image = scene(renderer, game, width: 1100, height: 720) {
            model.record(score: 1234, world: World.neon.name)
            model.score = 1234
            for (screen, name) in [(Screen.menu, "menu"), (.over, "over"), (.settings, "settings"), (.leaderboard, "leaderboard")] {
                model.screen = screen
                writePNG(compose(image, model), "\(dir)/screen-\(name).png")
            }
        }
        print(String(format: "median frame (build + GPU): %.2f ms", timings.sorted()[timings.count / 2] * 1000))
    }

    static func icon(to path: String) {
        let n = 1024
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        func colour(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
        ctx.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
        ctx.clip()
        let space = CGColorSpaceCreateDeviceRGB()
        let sky = CGGradient(colorsSpace: space, colors: [colour(0.25, 0.04, 0.35), colour(0.02, 0.01, 0.09)] as CFArray, locations: nil)!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 512, y: 500), end: CGPoint(x: 512, y: 924), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.setStrokeColor(colour(0.1, 0.95, 0.9))
        ctx.setLineWidth(18)
        for x: CGFloat in [120, 512, 904] {
            ctx.move(to: CGPoint(x: 512 + (x - 512) * 0.18, y: 640))
            ctx.addLine(to: CGPoint(x: 512 + (x - 512) * 1.25, y: 90))
        }
        for y: CGFloat in [150, 290, 420, 520] {
            ctx.move(to: CGPoint(x: 100, y: y))
            ctx.addLine(to: CGPoint(x: 924, y: y))
        }
        ctx.strokePath()
        let ball = CGGradient(colorsSpace: space, colors: [colour(1, 0.92, 0.6), colour(1, 0.55, 0.08), colour(0.4, 0.1, 0.02)] as CFArray, locations: [0, 0.45, 1])!
        ctx.addEllipse(in: CGRect(x: 302, y: 190, width: 420, height: 420))
        ctx.clip()
        ctx.drawRadialGradient(ball, startCenter: CGPoint(x: 440, y: 500), startRadius: 0,
                               endCenter: CGPoint(x: 512, y: 400), endRadius: 290, options: .drawsAfterEndLocation)
        if let image = ctx.makeImage() { writePNG(image, path) }
    }
}
