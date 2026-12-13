import Synchronization

final class PianoSignalMonitor: Sendable {
    let enabled = Atomic<Bool>(false)
    private let strings = Atomic<Float>(0)
    private let bridge = Atomic<Float>(0)
    private let soundboard = Atomic<Float>(0)
    private let spectrum = SpectrumMailbox()

    var stagePeaks: PianoF1SignalPeaks {
        PianoF1SignalPeaks(string_drive: strings.load(ordering: .relaxed),
                          bridge_motion: bridge.load(ordering: .relaxed),
                          soundboard_radiation: soundboard.load(ordering: .relaxed))
    }

    @MainActor func setEnabled(_ value: Bool) {
        enabled.store(value, ordering: .relaxed)
        strings.store(0, ordering: .relaxed)
        bridge.store(0, ordering: .relaxed)
        soundboard.store(0, ordering: .relaxed)
        if value { spectrum.discard() }
    }

    func publish(_ peaks: PianoF1SignalPeaks, falloff: Float) {
        strings.store(max(peaks.string_drive, strings.load(ordering: .relaxed) * falloff), ordering: .relaxed)
        bridge.store(max(peaks.bridge_motion, bridge.load(ordering: .relaxed) * falloff), ordering: .relaxed)
        soundboard.store(max(peaks.soundboard_radiation, soundboard.load(ordering: .relaxed) * falloff), ordering: .relaxed)
    }

    func capture(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frames: Int, rate: Double) {
        spectrum.append(left: left, right: right, frames: frames, rate: rate)
    }

    @MainActor func readSpectrum(using analyzer: OutputSpectrumAnalyzer) -> [Float]? {
        spectrum.read(using: analyzer)
    }
}

/// One buffer trades ownership between the audio callback and the UI.
/// The producer writes only after a request and never waits for the reader.
private final class SpectrumMailbox: @unchecked Sendable {
    private enum Status {
        static let empty: UInt8 = 0
        static let requested: UInt8 = 1
        static let ready: UInt8 = 2
    }

    private let status = Atomic<UInt8>(Status.empty)
    private let length = OutputSpectrumAnalyzer.length
    private let samples: UnsafeMutablePointer<Float>
    private var filled = 0
    private var sampleRate = 0.0

    init() {
        samples = .allocate(capacity: 2 * length)
        samples.initialize(repeating: 0, count: 2 * length)
    }

    deinit { samples.deallocate() }

    func append(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frames: Int, rate: Double) {
        guard status.load(ordering: .acquiring) == Status.requested else { return }
        if sampleRate != rate {
            filled = 0
            sampleRate = rate
        }
        let count = min(frames, length - filled)
        samples.advanced(by: filled).update(from: left, count: count)
        samples.advanced(by: length + filled).update(from: right, count: count)
        filled += count
        if filled == length {
            filled = 0
            status.store(Status.ready, ordering: .releasing)
        }
    }

    @MainActor func discard() {
        if status.load(ordering: .acquiring) == Status.ready {
            status.store(Status.empty, ordering: .releasing)
        }
    }

    @MainActor func read(using analyzer: OutputSpectrumAnalyzer) -> [Float]? {
        switch status.load(ordering: .acquiring) {
        case Status.ready:
            let bands = analyzer.bands(left: samples, right: samples + length, rate: sampleRate)
            status.store(Status.requested, ordering: .releasing)
            return bands
        case Status.empty:
            status.store(Status.requested, ordering: .releasing)
            return nil
        default:
            return nil
        }
    }
}
