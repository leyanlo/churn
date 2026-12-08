import AVFoundation
import QuartzCore

final class Playback {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    private var queued = 0
    private var blocks: [(end: Int, pcm: Data)] = []
    private var lastInput = 0.0
    private var nextReport = 0.0
    private var peak: Float = 0
    private var outputPeak: Float = 0
    private var restarts = 0
    private let diagnostics = CommandLine.arguments.contains("--audio-diagnostics")

    init(queue: DispatchQueue) {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        if diagnostics {
            engine.mainMixerNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
                guard let data = buffer.floatChannelData else { return }
                var level: Float = 0
                for i in 0..<Int(buffer.frameLength) { level = max(level, abs(data[0][i])) }
                let measured = level
                queue.async { [weak self] in
                    guard let self else { return }
                    self.outputPeak = max(self.outputPeak, measured)
                }
            }
        }
    }

    // The phone reports -30...0 dB and a separate mute value (-144).
    func setVolume(_ db: Float) {
        player.volume = db < -30 ? 0 : pow(10, min(0, db) * 1.2 / 20)
    }

    func stop() {
        player.stop()
        engine.stop()
        blocks.removeAll()
        queued = 0
        lastInput = 0
    }

    private var playhead: Double? {
        guard player.isPlaying, let time = player.lastRenderTime,
              let position = player.playerTime(forNodeTime: time) else { return nil }
        return Double(position.sampleTime)
    }

    func enqueue(_ pcm: Data) throws {
        let now = CACurrentMediaTime()
        if let head = playhead, head > Double(queued) || Double(queued) - head > 44100 * 3 {
            restarts += 1
            stop() // Re-prime a starved or excessively delayed stream.
        }
        if now - lastInput > 1.5 && queued > 0 { stop() }
        if !engine.isRunning { try engine.start() }
        lastInput = now
        let count = pcm.count / 4
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = buffer.frameCapacity
        let channels = buffer.floatChannelData!
        pcm.withUnsafeBytes { raw in
            for i in 0..<count {
                channels[0][i] = Float(raw.loadUnaligned(fromByteOffset: 4*i, as: Int16.self)) / 32768
                channels[1][i] = Float(raw.loadUnaligned(fromByteOffset: 4*i+2, as: Int16.self)) / 32768
            }
        }
        if diagnostics {
            for i in 0..<count { peak = max(peak, abs(channels[0][i]), abs(channels[1][i])) }
            if now >= nextReport {
                let route = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }
                print("ChurnAudio route=\(route) input=\(peak) mixer=\(outputPeak) head=\(playhead ?? -1) queued=\(queued) resets=\(restarts)")
                fflush(stdout)
                nextReport = now + 2
                peak = 0
                outputPeak = 0
            }
        }
        player.scheduleBuffer(buffer)
        queued += count
        blocks.append((queued, pcm))
        if !player.isPlaying && queued >= 44100 / 3 { player.play() }
    }

    // Advance projectM only when these samples reach the local output timeline.
    func render(at target: CFTimeInterval, feed: (Data) -> Void) -> Bool {
        guard let time = player.lastRenderTime, time.isHostTimeValid,
              let position = player.playerTime(forNodeTime: time), player.isPlaying else { return false }
        let seconds = target - AVAudioTime.seconds(forHostTime: time.hostTime)
        let frame = Double(position.sampleTime) + seconds * position.sampleRate
        while let block = blocks.first, Double(block.end - 441) <= frame {
            feed(block.pcm)
            blocks.removeFirst()
        }
        if frame >= Double(queued) && CACurrentMediaTime() - lastInput > 0.5 { stop(); return false }
        return true
    }
}
