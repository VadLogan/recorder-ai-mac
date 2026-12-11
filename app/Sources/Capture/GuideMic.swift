@preconcurrency import AVFoundation
import os

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "guide")

/// Spec 016: the microphone, on only while a guide mark listens. One audio file per take.
@MainActor
protocol GuideMic: AnyObject {
    func start(_ file: URL) throws
    func stop()
    /// 011's voice check on the take so far.
    var voice: Set<VoiceProblem> { get }
}

/// The real microphone: AVAudioEngine's input written to a file as it comes.
@MainActor
final class MicRecorder: GuideMic {
    private var engine: AVAudioEngine?
    private var meter: Meter?

    var voice: Set<VoiceProblem> { meter?.voice ?? [] }

    func start(_ url: URL) throws {
        stop()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let meter = Meter()
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: Self.tap(file, meter))
        try engine.start()
        self.engine = engine
        self.meter = meter
    }

    /// Removing the tap releases the file, which closes it.
    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        meter = nil
    }

    /// Built outside the main actor: the block runs on the audio thread.
    nonisolated private static func tap(_ file: AVAudioFile, _ meter: Meter) -> AVAudioNodeTapBlock {
        { buffer, _ in
            do { try file.write(from: buffer) } catch { log.error("Mic write: \(error.localizedDescription, privacy: .public)") }
            guard let samples = buffer.floatChannelData?[0] else { return }
            meter.add(UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
        }
    }

    private final class Meter: @unchecked Sendable {
        private let lock = NSLock()
        private let start = Date()
        private var check = VoiceCheck()
        private var _voice: Set<VoiceProblem> = []

        var voice: Set<VoiceProblem> { lock.withLock { _voice } }

        func add(_ samples: UnsafeBufferPointer<Float>) {
            guard let (rms, peak) = VoiceCheck.measure(samples) else { return }
            let time = Date().timeIntervalSince(start)
            lock.withLock { _voice = check.add(time: time, rmsDb: rms, peakDb: peak) }
        }
    }
}
