import AVFoundation
import HurtleCore

/// Connects the synthesiser to the speakers.
final class Audio {
    let synth = Synth()
    private let engine = AVAudioEngine()
    private var wanted = false

    init() {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(Synth.rate), channels: 2)!
        let synth = self.synth
        let node = AVAudioSourceNode(format: format) { _, _, frames, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard buffers.count >= 2, let l = buffers[0].mData, let r = buffers[1].mData else { return noErr }
            synth.render(l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self), frames: Int(frames))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // headphones plugged in or out
            guard let self, self.wanted else { return }
            self.running(true)
        }
    }

    /// Stops the audio hardware when nothing should be heard, so silence costs nothing.
    func running(_ on: Bool) {
        wanted = on
        if on {
            if !engine.isRunning {
                do { try engine.start() } catch { NSLog("audio unavailable: \(error)") }
            }
        } else if engine.isRunning {
            engine.stop()
        }
    }
}
