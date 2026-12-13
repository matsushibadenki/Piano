import Foundation
import Observation

@MainActor @Observable
final class MIDIFilePlayer {
    private(set) var playing = false
    private(set) var preparing = false
    private(set) var position: TimeInterval = 0
    private(set) var keyHands: [Int: MIDIFile.KeyHands] = [:]

    var pressed: Set<Int> { Set(keyHands.keys) }

    typealias Prepare = (MIDIFile, TimeInterval, MIDIFile.Speed) async -> Set<Int>?

    private let clock = ContinuousClock()
    private var startedAt: ContinuousClock.Instant?
    private var speed: MIDIFile.Speed = .normal
    private var task: Task<Void, Never>?

    var currentPosition: TimeInterval {
        guard let startedAt else { return position }
        let elapsed = startedAt.duration(to: clock.now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        return position + seconds * speed.rawValue
    }

    func play(_ file: MIDIFile, selection: MIDIFile.HandSelection = .init(),
              speed: MIDIFile.Speed = .normal, prepare: @escaping Prepare,
              receive: @escaping (PianoMIDI) -> Void, finished: @escaping () -> Void) {
        let offset = position >= file.duration ? 0 : position
        start(file, selection: selection, at: offset, speed: speed,
              prepare: prepare, receive: receive, finished: finished)
    }

    func seek(_ file: MIDIFile, to seconds: TimeInterval, selection: MIDIFile.HandSelection = .init(),
              speed: MIDIFile.Speed = .normal, release: () -> Void, prepare: @escaping Prepare,
              receive: @escaping (PianoMIDI) -> Void, finished: @escaping () -> Void) {
        guard seconds.isFinite else { return }
        let target = min(file.duration, max(0, seconds))
        let resume = playing
        cancelPlayback()
        position = target
        if resume {
            release()
            if target < file.duration {
                start(file, selection: selection, at: target, speed: speed,
                      prepare: prepare, receive: receive, finished: finished)
            }
        }
    }

    func stop() {
        cancelPlayback()
        position = 0
    }

    private func cancelPlayback() {
        task?.cancel()
        task = nil
        startedAt = nil
        keyHands.removeAll()
        preparing = false
        playing = false
    }

    private func start(_ file: MIDIFile, selection: MIDIFile.HandSelection, at offset: TimeInterval,
                       speed: MIDIFile.Speed, prepare: @escaping Prepare,
                       receive: @escaping (PianoMIDI) -> Void, finished: @escaping () -> Void) {
        cancelPlayback()
        position = offset
        self.speed = speed
        playing = true
        preparing = true

        task = Task { [weak self, clock] in
            let worker = Task.detached(priority: .userInitiated) {
                let arrangement = try file.selectingHands(selection)
                return (arrangement, try arrangement.keys(before: offset))
            }
            let prepared = await withTaskCancellationHandler {
                try? await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            guard let (arrangement, initialHands) = prepared else {
                self.cancelPlayback()
                finished()
                return
            }
            let keys = await prepare(arrangement, offset, speed)
            guard !Task.isCancelled else { return }
            guard let keys else {
                self.cancelPlayback()
                finished()
                return
            }
            self.keyHands = Dictionary(uniqueKeysWithValues: keys.map { ($0, initialHands[$0] ?? .unassigned) })
            self.preparing = false
            let start = clock.now
            self.startedAt = start
            let pedals = arrangement.pedals(before: offset)
            receive(.damper(pedals.damper))
            receive(.soft(pedals.soft))
            receive(.sostenuto(pedals.sostenuto, capture: false))
            do {
                for event in arrangement.display[arrangement.displayIndex(at: offset)...] {
                    let timestamp = start + .seconds((event.time - offset) / speed.rawValue)
                    if clock.now < timestamp { try await clock.sleep(until: timestamp, tolerance: .zero) }
                    try Task.checkCancellation()
                    if case let .pedal(message) = event.change {
                        receive(message)
                    } else {
                        event.update(&self.keyHands)
                    }
                }
                try await clock.sleep(until: start + .seconds((file.duration - offset) / speed.rawValue),
                                      tolerance: .zero)
                try Task.checkCancellation()
            } catch {
                return
            }
            self.cancelPlayback()
            self.position = file.duration
            finished()
        }
    }
}
