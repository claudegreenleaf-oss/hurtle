import AppKit

let arguments = CommandLine.arguments

if let i = arguments.firstIndex(of: "--icon"), i + 1 < arguments.count {
    Snapshot.icon(to: arguments[i + 1])
    exit(0)
}

guard let renderer = Renderer(pixelFormat: .bgra8Unorm) else {
    FileHandle.standardError.write(Data("Hurtle needs a Metal GPU.\n".utf8))
    exit(1)
}

if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    MainActor.assumeIsolated { Snapshot.run(renderer, into: arguments[i + 1]) }
    exit(0)
}

let app = NSApplication.shared
let delegate = App(renderer: renderer, arguments: arguments)
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = mainMenu()
app.run()
