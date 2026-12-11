import Foundation

@MainActor
final class MIDIFilePlayer: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var preparing = false
    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var pressed: Set<Int> = []

    typealias Prepare = (MIDIFile, TimeInterval) async -> Set<Int>?

    private let clock = ContinuousClock()
    private var startedAt: ContinuousClock.Instant?
    private var task: Task<Void, Never>?

    var currentPosition: TimeInterval {
        guard let startedAt else { return position }
        let elapsed = startedAt.duration(to: clock.now).components
        return position + Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    func play(_ file: MIDIFile, prepare: @escaping Prepare,
              receive: @escaping (PianoMIDI) -> Void, finished: @escaping () -> Void) {
        let offset = position >= file.duration ? 0 : position
        start(file, at: offset, prepare: prepare, receive: receive, finished: finished)
    }

    func seek(_ file: MIDIFile, to seconds: TimeInterval, release: () -> Void, prepare: @escaping Prepare,
              receive: @escaping (PianoMIDI) -> Void, finished: @escaping () -> Void) {
        guard seconds.isFinite else { return }
        let target = min(file.duration, max(0, seconds))
        let resume = playing
        cancelPlayback()
        position = target
        if resume {
            release()
            if target < file.duration {
                start(file, at: target, prepare: prepare, receive: receive, finished: finished)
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
        pressed.removeAll()
        preparing = false
        playing = false
    }

    private func start(_ file: MIDIFile, at offset: TimeInterval, prepare: @escaping Prepare,
                       receive: @escaping (PianoMIDI) -> Void, finished: @escaping () -> Void) {
        cancelPlayback()
        position = offset
        playing = true
        preparing = true

        task = Task { [weak self, clock] in
            let keys = await prepare(file, offset)
            guard !Task.isCancelled, let self else { return }
            guard let keys else {
                self.cancelPlayback()
                finished()
                return
            }
            self.pressed = keys
            self.preparing = false
            let start = clock.now
            self.startedAt = start
            let pedals = file.pedals(before: offset)
            receive(.damper(pedals.damper))
            receive(.soft(pedals.soft))
            receive(.sostenuto(pedals.sostenuto, capture: false))
            do {
                for event in file.playback[file.playbackIndex(at: offset)...] {
                    let timestamp = start + .seconds(event.time - offset)
                    if clock.now < timestamp { try await clock.sleep(until: timestamp, tolerance: .zero) }
                    try Task.checkCancellation()
                    switch event.event {
                    case let .noteOn(note, _, _): self.pressed.insert(note)
                    case let .noteOff(note, _): self.pressed.remove(note)
                    case let .damper(position): receive(.damper(Int((127 * position).rounded())))
                    case let .softPedal(down): receive(.soft(down))
                    case let .sostenuto(down, capture): receive(.sostenuto(down, capture: capture))
                    case .allOff:
                        self.pressed.removeAll()
                        receive(.panic)
                    }
                }
                try await clock.sleep(until: start + .seconds(file.duration - offset), tolerance: .zero)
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
