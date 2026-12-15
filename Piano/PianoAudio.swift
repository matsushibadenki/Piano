import Accelerate
import AVFoundation
import Synchronization
import OSLog

/// The render thread publishes held peaks; only the meter view polls them.
private final class OutputMeter: Sendable {
    private let left = Atomic<Float>(0)
    private let right = Atomic<Float>(0)

    var levels: (Float, Float) {
        (left.load(ordering: .relaxed), right.load(ordering: .relaxed))
    }

    func measure(left samplesL: UnsafePointer<Float>, right samplesR: UnsafePointer<Float>,
                 frames: UInt32, falloff: Float) {
        guard frames > 0 else { return }
        var l: Float = 0
        var r: Float = 0
        vDSP_maxmgv(samplesL, 1, &l, vDSP_Length(frames))
        vDSP_maxmgv(samplesR, 1, &r, vDSP_Length(frames))
        left.store(max(l, left.load(ordering: .relaxed) * falloff), ordering: .relaxed)
        right.store(max(r, right.load(ordering: .relaxed) * falloff), ordering: .relaxed)
    }
}

@MainActor
final class PianoAudio: ObservableObject {
    @Published private(set) var unavailable = false
    @Published private(set) var ready = false
    private let worker = AudioEngineWorker()
    private var queue: PianoEventQueue?
    private var generation = 0
    private var starting = false

    var sampleRate: Double { worker.modelRate.load(ordering: .relaxed) }
    var outputLevels: (Float, Float) { ready ? worker.meter.levels : (0, 0) }
    var stagePeaks: PianoF1SignalPeaks { ready ? worker.monitor.stagePeaks : PianoF1SignalPeaks() }

    func setMonitoring(_ value: Bool) { worker.monitor.setEnabled(value) }

    func readSpectrum(using analyzer: OutputSpectrumAnalyzer) -> [Float]? {
        ready ? worker.monitor.readSpectrum(using: analyzer) : nil
    }

    func start(damper: Float) {
        guard !starting else { return }
        starting = true
        let request = generation
        let events = queue ?? PianoEventQueue(initialDamper: damper)
        queue = events
        worker.start(events: events, damper: damper) { [weak self] available in
            guard let self, self.generation == request else { return }
            self.starting = false
            self.unavailable = !available
            self.ready = available
            if !available { self.queue = nil }
        }
    }

    func stop() {
        generation += 1
        ready = false
        starting = false
        queue = nil
        worker.stop()
    }

    func send(_ event: PianoEvent) {
        queue?.push(event)
    }

    func sendFilePedal(_ event: PianoEvent, keysHeld: Bool) {
        queue?.pushFilePedal(event, keysHeld: keysHeld)
    }

    func prepareFile(_ file: MIDIFile, at time: TimeInterval, speed: MIDIFile.Speed,
                     tone: PianoToneSettings) async -> Set<Int>? {
        await worker.fileAudio.start(file, at: time, speed: speed, tone: tone)
    }

    func stopFile() { worker.fileAudio.stop() }

    func setLivePedals(_ pedals: PianoPedals) { worker.fileAudio.setLivePedals(pedals) }

    func setKeyLevel(_ note: Int, db: Float) {
        worker.parameters.setKeyLevel(note, db: db)
    }

    func setParameter(_ parameter: PianoParameter, percent: Int) {
        worker.parameters.set(parameter, Float(percent))
    }

    func applyTone(_ tone: PianoToneSettings) {
        worker.applyTone(tone)
    }
}

/// Serializes engine and session lifecycle work away from the UI and render threads.
private final class AudioEngineWorker: @unchecked Sendable {
    private let lifecycle = DispatchQueue(label: "com.local.PhysicalPiano.audio", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private let logger = Logger(subsystem: "com.local.PhysicalPiano", category: "AudioEngine")

    private enum StartError: LocalizedError {
        case invalidOutputFormat

        var errorDescription: String? { "No valid audio output format is available." }
    }
    let parameters: PianoParameters
    let modelRate = Atomic<Double>(48_000)
    let meter = OutputMeter()
    let monitor = PianoSignalMonitor()
    let fileAudio: MIDIFileAudio

    init() {
        parameters = PianoParameters()
        fileAudio = MIDIFileAudio(parameters: parameters)
    }

    private let toneAccess = Mutex(())

    func applyTone(_ tone: PianoToneSettings) {
        toneAccess.withLock { _ in
            for parameter in PianoParameter.allCases {
                parameters.set(parameter, Float(tone[parameter]))
            }
            for note in PianoParameters.notes {
                parameters.setKeyLevel(note, db: tone.keyLevel(note))
            }
        }
    }

    func start(events: PianoEventQueue, damper: Float, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        lifecycle.async {
            do {
                try self.startEngine(events: events, damper: damper)
                DispatchQueue.main.async { completion(true) }
            } catch {
                let failure = error as NSError
                self.logger.error("Audio engine start failed: \(failure.domain, privacy: .public) (\(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .public)")
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    func stop() {
        lifecycle.async {
            self.engine?.stop()
            self.engine = nil
            self.fileAudio.configure(rate: nil)
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }
    }

    private func startEngine(events: PianoEventQueue, damper: Float) throws {
        if engine?.isRunning == true { return }
        engine = nil
        let newEngine = AVAudioEngine()
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
        defer {
            if engine == nil {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        let deviceRate = session.sampleRate
        #else
        let deviceRate = newEngine.outputNode.outputFormat(forBus: 0).sampleRate
        #endif
        guard deviceRate.isFinite, deviceRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: min(48_000, max(44_100, deviceRate)), channels: 2) else {
            throw StartError.invalidOutputFormat
        }
        let model = PianoModel(sampleRate: format.sampleRate)
        model.sustain(damper)
        let capacity = 1_024
        guard let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity)),
              let fileSamples = scratch.floatChannelData else { throw StartError.invalidOutputFormat }
        let meterDecayPerFrame = -1.0 / (0.30 * format.sampleRate)
        let sampleRate = format.sampleRate
        let source = AVAudioSourceNode(format: format) { [weak self, parameters, meter, monitor, fileAudio, scratch] _, _, count, data in
            let buffers = UnsafeMutableAudioBufferListPointer(data)
            guard buffers.count == 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else {
                return kAudio_ParamError
            }
            // A simultaneous A/B change waits for a buffer boundary. The
            // render callback continues with the current tone if it is busy.
            _ = self?.toneAccess.withLockIfAvailable { _ in
                parameters.apply(to: model)
                events.drain { $0.apply(to: model, keyLevel: parameters.keyLevel) }
            }
            let monitoring = monitor.enabled.load(ordering: .relaxed)
            func render(peaks: UnsafeMutablePointer<PianoF1SignalPeaks>?) {
                model.render(left, right, frames: count, peaks: peaks)
                for offset in stride(from: 0, to: Int(count), by: capacity) {
                    let frames = min(capacity, Int(count) - offset)
                    let (fileL, fileR) = (fileSamples[0], fileSamples[1])
                    if fileAudio.render(left: fileL, right: fileR, frames: frames, peaks: peaks) {
                        for frame in 0..<frames {
                            left[offset + frame] = min(1, max(-1, left[offset + frame] + fileL[frame]))
                            right[offset + frame] = min(1, max(-1, right[offset + frame] + fileR[frame]))
                        }
                    }
                }
            }
            let falloff = Float(exp(Double(count) * meterDecayPerFrame))
            withExtendedLifetime(scratch) {
                if monitoring {
                    var peaks = PianoF1SignalPeaks()
                    render(peaks: &peaks)
                    monitor.publish(peaks, falloff: falloff)
                } else {
                    render(peaks: nil)
                }
            }
            monitor.capture(left: left, right: right, frames: Int(count), rate: sampleRate)
            meter.measure(left: left, right: right, frames: count, falloff: falloff)
            return noErr
        }
        newEngine.attach(source)
        newEngine.connect(source, to: newEngine.mainMixerNode, format: format)
        try newEngine.start()
        modelRate.store(sampleRate, ordering: .relaxed)
        fileAudio.configure(rate: format.sampleRate)
        fileAudio.prewarm()
        engine = newEngine
        logger.notice("Audio engine started at \(format.sampleRate, privacy: .public) Hz.")
    }
}

extension PianoEvent {
    func apply(to model: PianoModel, keyLevel: (Int) -> Float) {
        switch self {
        case let .noteOn(note, velocity, soft): model.noteOn(note, velocity: velocity, soft: soft, levelDB: keyLevel(note))
        case let .noteOff(note, velocity): model.noteOff(note, velocity: velocity)
        case let .damper(position): model.sustain(position)
        case let .softPedal(down): model.softPedal(down)
        case let .sostenuto(down, capture): model.sostenuto(down, capture: capture)
        case .allOff: model.releaseAll()
        }
    }
}
