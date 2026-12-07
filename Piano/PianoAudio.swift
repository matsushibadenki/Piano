import AVFoundation

@MainActor
final class PianoAudio: ObservableObject {
    @Published private(set) var unavailable = false
    @Published private(set) var ready = false
    private let worker = AudioEngineWorker()
    private var queue: PianoEventQueue?
    private var generation = 0
    private var starting = false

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

    func setParameter(_ parameter: PianoParameter, percent: Int) {
        worker.parameters.set(parameter, Float(percent))
    }
}

/// Serializes engine and session lifecycle work away from the UI and render threads.
private final class AudioEngineWorker: @unchecked Sendable {
    private let lifecycle = DispatchQueue(label: "com.local.PhysicalPiano.audio", qos: .userInitiated)
    private var engine: AVAudioEngine?
    let parameters = PianoParameters()

    func start(events: PianoEventQueue, damper: Float, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        lifecycle.async {
            let available = (try? self.startEngine(events: events, damper: damper)) == true
            DispatchQueue.main.async { completion(available) }
        }
    }

    func stop() {
        lifecycle.async {
            self.engine?.stop()
            self.engine = nil
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
        }
    }

    private func startEngine(events: PianoEventQueue, damper: Float) throws -> Bool {
        if engine?.isRunning == true { return true }
        engine = nil
        let newEngine = AVAudioEngine()
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
        let deviceRate = session.sampleRate
        #else
        let deviceRate = newEngine.outputNode.outputFormat(forBus: 0).sampleRate
        #endif
        guard let format = AVAudioFormat(standardFormatWithSampleRate: min(48_000, max(44_100, deviceRate)), channels: 2) else {
            return false
        }
        let model = PianoModel(sampleRate: format.sampleRate)
        model.sustain(damper)
        let source = AVAudioSourceNode(format: format) { [parameters] _, _, count, data in
            let buffers = UnsafeMutableAudioBufferListPointer(data)
            guard buffers.count == 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else {
                return kAudio_ParamError
            }
            parameters.apply(to: model)
            events.drain { $0.apply(to: model) }
            model.render(left, right, frames: count)
            return noErr
        }
        newEngine.attach(source)
        newEngine.connect(source, to: newEngine.mainMixerNode, format: format)
        try newEngine.start()
        engine = newEngine
        return true
    }
}

private extension PianoEvent {
    func apply(to model: PianoModel) {
        switch self {
        case let .noteOn(note, velocity, soft): model.noteOn(note, velocity: velocity, soft: soft)
        case let .noteOff(note, velocity): model.noteOff(note, velocity: velocity)
        case let .damper(position): model.sustain(position)
        case .allOff: model.releaseAll()
        }
    }
}
