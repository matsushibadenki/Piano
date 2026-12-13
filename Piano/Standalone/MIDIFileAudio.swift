import Foundation
import Synchronization

/// Ownership moves between the pre-roll worker and the audio source. The
/// worker never uses an instrument while the callback can reach it.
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

/// The standalone file transport owns its acoustic state separately from live
/// playing. A cancelled pre-roll never replaces the current render state.
final class MIDIFileAudio: Sendable {
    private struct State {
        var rate: Double?
        var generation = 0
        var playback: FileRender?
        var live = PianoPedals()
        var fadingOut = false
        var gain: Float = 0
    }

    private let state = Mutex(State())
    private let pool = FileInstrumentPool()

    func configure(rate: Double?) {
        let old = state.withLock { state in
            let old = state.playback
            state.generation += 1
            state.rate = rate
            state.playback = nil
            state.gain = 0
            return old
        }
        recycle(old)
    }

    func prewarm() {
        guard let rate = state.withLock({ $0.rate }) else { return }
        Task.detached(priority: .utility) { [pool] in await pool.warmUp(rate: rate) }
    }

    func setLivePedals(_ pedals: PianoPedals) {
        state.withLock { $0.live = pedals }
    }

    @MainActor
    func start(_ file: MIDIFile, at time: TimeInterval, speed: MIDIFile.Speed,
               tone: PianoToneSettings) async -> Set<Int>? {
        let (rate, generation) = state.withLock { ($0.rate, $0.generation) }
        guard let rate else { return nil }
        let task = Task.detached(priority: .userInitiated) { [pool] () -> FileRender? in
            guard let instrument = try? await pool.take(rate: rate) else { return nil }
            do {
                try Task.checkCancellation()
                return try FileRender(instrument: instrument, file: file, start: time, speed: speed, tone: tone)
            } catch {
                await pool.store(instrument)
                return nil
            }
        }
        guard let prepared = await withTaskCancellationHandler(operation: { await task.value },
                                                               onCancel: { task.cancel() }) else { return nil }
        if state.withLock({ $0.fadingOut && $0.gain > 0 }) {
            // An already warmed seek to the beginning can finish faster
            // than the outgoing fade in the callback.
            try? await Task.sleep(for: .milliseconds(16))
        }
        guard !Task.isCancelled else {
            recycle(prepared)
            return nil
        }
        let keys = prepared.initialKeys
        let (installed, old) = state.withLock { state -> (Bool, FileRender?) in
            guard state.generation == generation else { return (false, nil) }
            let old = state.playback
            prepared.setLivePedals(state.live, capture: false)
            state.playback = prepared
            state.gain = 0
            state.fadingOut = false
            return (true, old)
        }
        recycle(installed ? old : prepared)
        if installed && old == nil { prewarm() }
        return installed ? keys : nil
    }

    func stop() { state.withLock { $0.fadingOut = true } }

    private func recycle(_ renderer: FileRender?) {
        guard let renderer else { return }
        Task.detached(priority: .utility) { [pool] in await pool.store(renderer.instrument) }
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                frames: Int, parameters: PianoParameters,
                peaks: UnsafeMutablePointer<PianoF1SignalPeaks>? = nil) -> Bool {
        state.withLockIfAvailable { state in
            guard let renderer = state.playback, !renderer.finished,
                  !state.fadingOut || state.gain > 0 else { return false }
            renderer.setLivePedals(state.live, capture: true)
            parameters.apply(to: renderer.instrument.model)
            var filePeaks = PianoF1SignalPeaks()
            if peaks != nil {
                renderer.render(left, right, frames: frames, peaks: &filePeaks, keyLevel: parameters.keyLevel)
            } else {
                renderer.render(left, right, frames: frames, keyLevel: parameters.keyLevel)
            }
            let startGain = state.gain
            let step = Float(1 / (0.012 * renderer.instrument.rate))
            if state.fadingOut ? state.gain > 0 : state.gain < 1 {
                let increment = state.fadingOut ? -step : step
                for i in 0..<frames {
                    state.gain = min(1, max(0, state.gain + increment))
                    left[i] *= state.gain
                    right[i] *= state.gain
                }
            }
            if let peaks {
                let gain = max(startGain, state.gain)
                peaks.pointee.string_drive = max(peaks.pointee.string_drive, filePeaks.string_drive * gain)
                peaks.pointee.bridge_motion = max(peaks.pointee.bridge_motion, filePeaks.bridge_motion * gain)
                peaks.pointee.soundboard_radiation = max(peaks.pointee.soundboard_radiation, filePeaks.soundboard_radiation * gain)
            }
            return true
        } ?? false
    }
}
