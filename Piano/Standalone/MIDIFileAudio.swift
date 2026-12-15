import Foundation
import Synchronization

/// Only the pre-roll and synthesis workers use file instruments.
private struct FileInstrument: @unchecked Sendable {
    let model: PianoModel
    let rate: Double
}

private actor FileInstrumentPool {
    private var spare: FileInstrument?

    func take(rate: Double) throws -> FileInstrument {
        try Task.checkCancellation()
        if let spare, spare.rate == rate {
            self.spare = nil
            return spare
        }
        return FileInstrument(model: PianoModel(sampleRate: rate), rate: rate)
    }

    func store(_ instrument: FileInstrument) {
        spare = instrument
    }

    func warmUp(rate: Double) {
        if spare?.rate != rate {
            spare = FileInstrument(model: PianoModel(sampleRate: rate), rate: rate)
        }
    }
}

private final class FileRender: @unchecked Sendable {
    let instrument: FileInstrument
    private let events: [MIDIFile.PlaybackEvent]
    private let framesPerSongSecond: Double
    private var frame: Int
    private var next: Int
    private var pedals = PianoPedals()
    private var live = PianoPedals()
    private var pressed: Set<Int> = []
    private let endFrame: Int
    private var tailFrames: Int

    init(instrument: FileInstrument, file: MIDIFile, start: TimeInterval,
         speed: MIDIFile.Speed, tone: PianoToneSettings) throws {
        self.instrument = instrument
        events = file.playback
        let framesPerSongSecond = instrument.rate / speed.rawValue
        self.framesPerSongSecond = framesPerSongSecond
        let origin = max(0, start - 4.0 * speed.rawValue)
        frame = Int((origin * framesPerSongSecond).rounded())
        endFrame = Int((file.duration * framesPerSongSecond).rounded())
        tailFrames = Int(instrument.rate * 5)
        next = file.playbackIndex(at: origin)
        instrument.model.releaseAll()
        instrument.model.setPedalResonance(true)
        for parameter in PianoParameter.allCases {
            instrument.model.setParameter(parameter, percent: Float(tone[parameter]))
        }
        let capacity = 1_024
        let left = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        defer { left.deallocate(); right.deallocate() }
        // Reused instruments may have been playing with a different tone.
        for _ in 0..<16 {
            instrument.model.render(left, right, frames: UInt32(capacity))
        }

        var history = MIDIFile.Resonance()
        for index in 0..<next {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            history.apply(events[index])
        }
        history.seed(at: origin, speed: speed) { apply($0, keyLevel: tone.keyLevel) }
        let boundary = file.playbackIndex(at: start)
        for index in next..<boundary { history.apply(events[index]) }
        pressed = history.pressed

        let target = atFrame(start)
        while frame < target {
            try Task.checkCancellation()
            render(left, right, frames: min(capacity, target - frame),
                   limit: boundary, keyLevel: tone.keyLevel)
        }
    }

    var initialKeys: Set<Int> { pressed }
    var finished: Bool { next == events.count && tailFrames <= 0 }

    private func atFrame(_ time: TimeInterval) -> Int { Int((time * framesPerSongSecond).rounded()) }

    func setLivePedals(_ next: PianoPedals, capture: Bool) {
        if live == next { return }
        let previous = (max(live.damper, pedals.damper), live.soft || pedals.soft,
                        live.sostenuto || pedals.sostenuto)
        live = next
        let damper = max(live.damper, pedals.damper)
        let soft = live.soft || pedals.soft
        let sostenuto = live.sostenuto || pedals.sostenuto
        if previous.0 != damper { instrument.model.sustain(damper) }
        if previous.1 != soft { instrument.model.softPedal(soft) }
        if previous.2 != sostenuto { instrument.model.sostenuto(sostenuto, capture: capture) }
    }

    private func apply(_ event: PianoEvent, keyLevel: (Int) -> Float) {
        let model = instrument.model
        switch event {
        case let .noteOn(note, velocity, soft):
            model.noteOn(note, velocity: velocity, soft: soft || live.soft, levelDB: keyLevel(note))
        case let .noteOff(note, velocity):
            model.noteOff(note, velocity: velocity)
        case let .damper(position):
            pedals.damper = position
            model.sustain(max(position, live.damper))
        case let .softPedal(down):
            pedals.soft = down
            model.softPedal(down || live.soft)
        case let .sostenuto(down, capture):
            pedals.sostenuto = down
            model.sostenuto(down || live.sostenuto, capture: capture)
        case .allOff:
            pedals = PianoPedals()
            model.releaseAll()
        }
    }

    func render(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                frames: Int, limit: Int? = nil, peaks: UnsafeMutablePointer<PianoF1SignalPeaks>? = nil,
                keyLevel: (Int) -> Float) {
        let model = instrument.model
        let start = frame
        let end = start + frames
        let limit = limit ?? events.count
        while next < limit {
            let event = events[next]
            let onset = atFrame(event.time)
            if onset >= end { break }
            if onset > frame {
                model.render(left + (frame - start), right + (frame - start), frames: UInt32(onset - frame), peaks: peaks)
                frame = onset
            }
            apply(event.event, keyLevel: keyLevel)
            next += 1
        }
        model.render(left + (frame - start), right + (frame - start), frames: UInt32(end - frame), peaks: peaks)
        frame = end
        tailFrames -= max(0, end - max(start, endFrame))
        let fadeFrames = Int(0.025 * instrument.rate)
        if tailFrames < fadeFrames {
            let remaining = frames + tailFrames
            for i in max(0, remaining - fadeFrames)..<frames {
                let gain = Float(max(0, remaining - i - 1)) / Float(fadeFrames)
                left[i] *= gain
                right[i] *= gain
            }
        }
    }
}

/// Single producer, single consumer. The worker publishes complete stereo
/// blocks. The source releases a block only after copying its final sample.
private final class FileAudioBuffer: @unchecked Sendable {
    static let blockSize = 512
    let stopping = Atomic<Bool>(false)
    private final class Block {
        let left = UnsafeMutablePointer<Float>.allocate(capacity: blockSize)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: blockSize)
        var peaks = PianoF1SignalPeaks()

        deinit {
            left.deallocate()
            right.deallocate()
        }
    }

    // About 171 ms at 48 kHz, including the block currently being played.
    private let blocks = (0..<16).map { _ in Block() }
    private let written = Atomic<Int>(0)
    private let consumed = Atomic<Int>(0)
    private let fadeStep: Float
    // Producer only. Require three seconds of steady headroom before
    // allowing the next CC64 press to wake the whole string bank again.
    private var recoveryBlocks = 0
    private let recoveryLength: Int

    func updateResonance(_ model: PianoModel) {
        let ready = written.load(ordering: .relaxed) - consumed.load(ordering: .acquiring)
        if ready < blocks.count * 2 / 3 {
            if recoveryBlocks == 0 { model.setPedalResonance(false) }
            recoveryBlocks = recoveryLength
        } else if recoveryBlocks > 0 && ready >= blocks.count - 2 {
            recoveryBlocks -= 1
            if recoveryBlocks == 0 { model.setPedalResonance(true) }
        }
    }

    // Only the audio callback touches these fields.
    private var offset = 0
    private var gain: Float = 0

    init(rate: Double) {
        recoveryLength = Int(3 * rate / Double(Self.blockSize))
        fadeStep = Float(1 / (0.012 * rate))
    }

    func produce(_ fill: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>,
                          inout PianoF1SignalPeaks) -> Void) -> Bool {
        let index = written.load(ordering: .relaxed)
        guard index - consumed.load(ordering: .acquiring) < blocks.count else { return false }
        let block = blocks[index % blocks.count]
        block.peaks = PianoF1SignalPeaks()
        fill(block.left, block.right, &block.peaks)
        written.store(index + 1, ordering: .releasing)
        return true
    }

    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
              frames: Int, stopping: Bool, peaks: UnsafeMutablePointer<PianoF1SignalPeaks>?) -> Bool {
        if stopping && gain == 0 { return false }
        var copied = 0
        var index = consumed.load(ordering: .relaxed)
        while copied < frames {
            let available = written.load(ordering: .acquiring) - index
            guard available > 0 else {
                if copied == 0 { return false }
                (left + copied).update(repeating: 0, count: frames - copied)
                (right + copied).update(repeating: 0, count: frames - copied)
                break
            }
            let block = blocks[index % blocks.count]
            let count = min(frames - copied, Self.blockSize - offset)
            let remaining = available * Self.blockSize - offset
            let startGain = gain
            if gain == 1 && !stopping && remaining - count >= 128 {
                (left + copied).update(from: block.left + offset, count: count)
                (right + copied).update(from: block.right + offset, count: count)
            } else {
                // Reach zero over the last 128 frames if synthesis stalls,
                // including a stop while the buffer is almost empty.
                let increment = stopping ? -fadeStep : fadeStep
                for i in 0..<count {
                    let limit = Float(remaining - i - 1) / 128
                    gain = min(1, max(0, gain + increment), limit)
                    left[copied + i] = block.left[offset + i] * gain
                    right[copied + i] = block.right[offset + i] * gain
                }
            }
            if let peaks {
                let scale = max(startGain, gain)
                peaks.pointee.string_drive = max(peaks.pointee.string_drive, block.peaks.string_drive * scale)
                peaks.pointee.bridge_motion = max(peaks.pointee.bridge_motion, block.peaks.bridge_motion * scale)
                peaks.pointee.soundboard_radiation = max(peaks.pointee.soundboard_radiation, block.peaks.soundboard_radiation * scale)
            }
            copied += count
            offset += count
            if offset == Self.blockSize {
                offset = 0
                index += 1
                consumed.store(index, ordering: .releasing)
            }
        }
        return true
    }
}

/// Keep file synthesis off the device deadline. Only the live keyboard is
/// synthesized synchronously, so it doesn't inherit the file's look-ahead.
final class MIDIFileAudio: Sendable {
    private struct State {
        var rate: Double?
        var generation = 0
        var playback: FileAudioBuffer?
        var worker: Task<Void, Never>?
        // The control thread releases the preceding buffer on the next switch.
        var retired: FileAudioBuffer?
    }

    // The callback keeps reading its current buffer if a transport update
    // coincides with an audio deadline. No lock is held while copying samples.
    private final class Output: @unchecked Sendable {
        var current: FileAudioBuffer?
    }

    private let output = Output()
    private let state = Mutex(State())
    private let live = Mutex(PianoPedals())
    private let pool = FileInstrumentPool()
    private let synthesis = DispatchQueue(label: "com.local.PhysicalPiano.fileAudio", qos: .userInteractive)
    private let parameters: PianoParameters

    init(parameters: PianoParameters) {
        self.parameters = parameters
    }

    deinit {
        state.withLock { $0.worker?.cancel() }
    }

    func configure(rate: Double?) {
        state.withLock { state in
            state.playback?.stopping.store(true, ordering: .releasing)
            state.worker?.cancel()
            state = State(rate: rate, generation: state.generation + 1)
        }
    }

    func prewarm() {
        guard let rate = state.withLock({ $0.rate }) else { return }
        Task.detached(priority: .utility) { [pool] in await pool.warmUp(rate: rate) }
    }

    func setLivePedals(_ pedals: PianoPedals) {
        live.withLock { $0 = pedals }
    }

    private func produce(_ renderer: FileRender, into buffer: FileAudioBuffer, prefill: Bool = false) -> Bool {
        buffer.produce { left, right, peaks in
            if !prefill { buffer.updateResonance(renderer.instrument.model) }
            renderer.setLivePedals(live.withLock { $0 }, capture: true)
            parameters.apply(to: renderer.instrument.model)
            renderer.render(left, right, frames: FileAudioBuffer.blockSize, peaks: &peaks,
                            keyLevel: parameters.keyLevel)
        }
    }

    // Leave the cooperative executor available to the transport while
    // the dedicated synthesis queue works through the piece.
    private func startSynthesis(_ renderer: FileRender, into buffer: FileAudioBuffer) -> Task<Void, Never> {
        Task.detached(priority: .userInitiated) { [weak self, synthesis, pool] in
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                synthesis.async { [weak self] in
                    defer { done.resume() }
                    while !buffer.stopping.load(ordering: .acquiring) && !renderer.finished {
                        guard let produced = self?.produce(renderer, into: buffer) else { break }
                        if !produced { Thread.sleep(forTimeInterval: 0.002) }
                    }
                }
            }
            await pool.store(renderer.instrument)
        }
    }

    @MainActor
    func start(_ file: MIDIFile, at time: TimeInterval, speed: MIDIFile.Speed,
               tone: PianoToneSettings) async -> Set<Int>? {
        let (rate, generation, previous) = state.withLock { state in
            state.generation += 1
            return (state.rate, state.generation, state.worker)
        }
        let earliestSwitch = ContinuousClock.now + .milliseconds(16)
        guard let rate else { return nil }
        let buffer = FileAudioBuffer(rate: rate)
        let task = Task.detached(priority: .userInitiated) { [self] () -> FileRender? in
            // A stopped worker returns its model after the current block.
            // Reuse it instead of building another piano during playback.
            if let previous, previous.isCancelled { await previous.value }
            guard let instrument = try? await pool.take(rate: rate) else { return nil }
            do {
                try Task.checkCancellation()
                let renderer = try FileRender(instrument: instrument, file: file, start: time, speed: speed, tone: tone)
                renderer.setLivePedals(live.withLock { $0 }, capture: false)
                while !renderer.finished && produce(renderer, into: buffer, prefill: true) {
                    try Task.checkCancellation()
                }
                return renderer
            } catch {
                await pool.store(instrument)
                return nil
            }
        }
        guard let prepared = await withTaskCancellationHandler(operation: { await task.value },
                                                               onCancel: { task.cancel() }) else { return nil }
        if previous != nil {
            // Allow the previous output to complete its 12 ms stop fade.
            try? await Task.sleep(until: earliestSwitch, clock: .continuous)
        }
        let keys = prepared.initialKeys
        let installed = state.withLock { state -> Bool in
            guard !Task.isCancelled, state.generation == generation else { return false }
            state.playback?.stopping.store(true, ordering: .releasing)
            state.worker?.cancel()
            state.retired = nil
            state.playback = buffer
            state.worker = startSynthesis(prepared, into: buffer)
            return true
        }
        if !installed {
            await pool.store(prepared.instrument)
            return nil
        }
        return keys
    }

    func stop() {
        state.withLock {
            $0.generation += 1
            $0.playback?.stopping.store(true, ordering: .releasing)
            $0.worker?.cancel()
        }
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                frames: Int, peaks: UnsafeMutablePointer<PianoF1SignalPeaks>? = nil) -> Bool {
        _ = state.withLockIfAvailable { state in
            if output.current !== state.playback {
                state.retired = output.current
                output.current = state.playback
            }
        }
        guard let current = output.current else { return false }
        return current.read(left: left, right: right, frames: frames,
                            stopping: current.stopping.load(ordering: .acquiring), peaks: peaks)
    }
}
