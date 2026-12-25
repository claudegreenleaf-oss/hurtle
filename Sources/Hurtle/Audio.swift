import AVFoundation
import HurtleCore

/// All sound is synthesised: one short loop per world and a handful of effects.
final class Audio {
    private let engine = AVAudioEngine()
    private let music = AVAudioPlayerNode()
    private var voices: [AVAudioPlayerNode] = []
    private var nextVoice = 0
    private let format = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!
    private var effects: [String: AVAudioPCMBuffer] = [:]
    private var loops: [World: AVAudioPCMBuffer] = [:]
    private var playing: World?
    private let worker = DispatchQueue(label: "hurtle.synth", qos: .utility)

    var enabled = true { didSet { if enabled { resume() } else { suspend() } } }
    var volume: Float = 0.7 { didSet { engine.mainMixerNode.outputVolume = volume } }

    init() {
        engine.attach(music)
        engine.connect(music, to: engine.mainMixerNode, format: format)
        for _ in 0..<4 {
            let v = AVAudioPlayerNode()
            engine.attach(v)
            engine.connect(v, to: engine.mainMixerNode, format: format)
            voices.append(v)
        }
        effects["gem"] = tone(0.16) { t in square(t * (t < 0.06 ? 988 : 1319)) * 0.12 * (1 - t / 0.16) }
        effects["boost"] = tone(0.55) { t in saw(t * (180 + 700 * t)) * 0.16 * (1 - t / 0.55) }
        effects["launch"] = tone(0.35) { t in sine(t * (260 + 900 * t)) * 0.3 * (1 - t / 0.35) }
        effects["land"] = tone(0.18) { t in sine(t * (110 - 200 * t)) * 0.5 * (1 - t / 0.18) }
        effects["hit"] = tone(0.7) { t in (hiss(t) * 0.45 + sine(t * (90 - 60 * t)) * 0.5) * exp(-t * 6) }
        effects["fall"] = tone(0.8) { t in square(t * (420 - 230 * t)) * 0.14 * (1 - t / 0.8) }
        effects["world"] = tone(0.9) { t in
            let notes: [Float] = [392, 494, 587, 784]
            return sine(t * notes[min(3, Int(t / 0.12))]) * 0.25 * exp(-t * 2.5)
        }
        engine.mainMixerNode.outputVolume = volume
    }

    func resume() {
        guard enabled, !engine.isRunning else { return }
        do { try engine.start() } catch { NSLog("audio unavailable: \(error)"); return }
        let w = playing
        playing = nil
        if let w { setWorld(w) }
    }

    /// Stops the audio hardware, so an idle or hidden game costs nothing.
    func suspend() {
        music.stop()
        voices.forEach { $0.stop() }
        engine.stop()
    }

    func setWorld(_ w: World) {
        guard playing != w else { return }
        playing = w
        guard engine.isRunning else { return }
        if let loop = loops[w] { start(loop); return }
        worker.async { [weak self] in
            guard let self else { return }
            let loop = self.compose(w)
            DispatchQueue.main.async {
                self.loops[w] = loop
                if self.playing == w && self.engine.isRunning { self.start(loop) }
            }
        }
    }

    private func start(_ loop: AVAudioPCMBuffer) {
        music.stop()
        music.scheduleBuffer(loop, at: nil, options: .loops)
        music.play()
    }

    func play(_ name: String) {
        guard engine.isRunning, let buffer = effects[name] else { return }
        let v = voices[nextVoice]
        nextVoice = (nextVoice + 1) % voices.count
        v.stop()
        v.scheduleBuffer(buffer)
        v.play()
    }

    private func tone(_ seconds: Float, _ f: (Float) -> Float) -> AVAudioPCMBuffer {
        let rate = Float(format.sampleRate)
        let n = AVAudioFrameCount(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
        buffer.frameLength = n
        let out = buffer.floatChannelData![0]
        for i in 0..<Int(n) { out[i] = f(Float(i) / rate) }
        return buffer
    }

    /// Four bars in the world's own key and tempo.
    private func compose(_ w: World) -> AVAudioPCMBuffer {
        let tempos: [Float] = [128, 96, 118, 84, 76, 140, 104, 120, 132, 90]
        let roots: [Float] = [55, 65.4, 49, 58.3, 43.7, 61.7, 73.4, 51.9, 69.3, 41.2]
        let scales: [[Int]] = [[0, 3, 5, 7, 10], [0, 2, 4, 7, 9], [0, 1, 5, 6, 7], [0, 2, 7, 9, 11], [0, 3, 5, 8, 10],
                               [0, 3, 6, 7, 10], [0, 1, 4, 5, 7], [0, 2, 3, 7, 8], [0, 2, 4, 6, 8], [0, 1, 3, 7, 8]]
        let i = w.rawValue
        let beat = 60 / tempos[i], root = roots[i], scale = scales[i]
        var rng = Rng(UInt64(i) + 100)
        let arp = (0..<16).map { _ in scale[rng.int(scale.count)] + 12 * (rng.int(2) + 2) }
        let bass = (0..<4).map { _ in scale[rng.int(3)] }
        let drums = !(w == .orbit || w == .abyss || w == .void)
        return tone(beat * 16) { t in
            let beats = t / beat
            let inBeat = (beats - floor(beats)) * beat
            let bar = Int(beats / 4) % 4
            var s: Float = 0
            let bassNote = root * pow(2, Float(bass[bar]) / 12)
            let pulse = (beats * 2).truncatingRemainder(dividingBy: 1)
            s += (saw(t * bassNote) * 0.6 + sine(t * bassNote) * 0.6) * 0.16 * (1 - pulse * 0.6)
            let step = Int(beats * 4)
            let note = arp[(step + bar * 3) % 16]
            let inStep = (beats * 4 - Float(step)) * beat / 4
            let freq = root * pow(2, Float(note) / 12)
            let lead = (w == .glacier || w == .abyss || w == .orbit) ? sine(t * freq) : square(t * freq) * 0.55
            s += lead * 0.09 * exp(-inStep * (drums ? 18 : 6))
            if drums {
                s += sine(inBeat * (50 + 60 * exp(-inBeat * 40))) * exp(-inBeat * 14) * 0.45
                let off = (beats + 0.5) - floor(beats + 0.5)
                s += hiss(t) * exp(-off * beat * 60) * 0.09
                if Int(beats) % 2 == 1 { s += hiss(t * 1.7) * exp(-inBeat * 25) * 0.14 }
            } else {
                for k in [0, 2, 4] {
                    s += sine(t * root * 4 * pow(2, Float(scale[(k + bar) % scale.count]) / 12)) * 0.035
                }
            }
            return max(-0.9, min(0.9, s))
        }
    }
}

private func sine(_ cycles: Float) -> Float { sin(cycles * 2 * .pi) }
private func saw(_ cycles: Float) -> Float { 2 * (cycles - floor(cycles + 0.5)) }
private func square(_ cycles: Float) -> Float { cycles - floor(cycles) < 0.5 ? 1 : -1 }
private func hiss(_ t: Float) -> Float {
    let x = sin(t * 91_731.13) * 43_758.547
    return (x - floor(x)) * 2 - 1
}
