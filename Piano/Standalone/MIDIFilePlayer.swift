import Foundation

@MainActor
final class MIDIFilePlayer: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var position: TimeInterval = 0

    private let clock = ContinuousClock()
    private var startedAt: ContinuousClock.Instant?
    private var task: Task<Void, Never>?

    var currentPosition: TimeInterval {
        guard let startedAt else { return position }
        let elapsed = startedAt.duration(to: clock.now).components
        return position + Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    func play(_ file: MIDIFile, receive: @escaping (PianoMIDI) -> Void, finished: @escaping () -> Void) {
        let offset = position >= file.duration ? 0 : position
        start(file, at: offset, receive: receive, finished: finished)
    }

    func seek(_ file: MIDIFile, to seconds: TimeInterval, release: () -> Void,
              receive: @escaping (PianoMIDI) -> Void, finished: @escaping () -> Void) {
        guard seconds.isFinite else { return }
        let target = min(file.duration, max(0, seconds))
        let resume = playing
        cancelPlayback()
        position = target
        if resume {
            release()
            if target < file.duration {
                start(file, at: target, receive: receive, finished: finished)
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
        playing = false
    }

    private func start(_ file: MIDIFile, at offset: TimeInterval,
                       receive: @escaping (PianoMIDI) -> Void, finished: @escaping () -> Void) {
        cancelPlayback()
        position = offset
        let start = clock.now
        startedAt = start
        playing = true
        let pedals = file.pedals(before: offset)
        receive(.damper(pedals.damper))
        receive(.soft(pedals.soft))
        receive(.sostenuto(pedals.sostenuto, capture: false))

        task = Task { [weak self, clock] in
            var held: [Int: Int] = [:]
            do {
                for event in file.events[file.eventIndex(at: offset)...] {
                    let timestamp = start + .seconds(event.time - offset)
                    if clock.now < timestamp { try await clock.sleep(until: timestamp, tolerance: .zero) }
                    try Task.checkCancellation()
                    switch event.message {
                    case let .press(channel, note, _):
                        held[channel * 128 + note, default: 0] += 1
                    case let .release(channel, note, _):
                        let key = channel * 128 + note
                        if let count = held[key], count > 1 {
                            held[key] = count - 1
                            continue
                        }
                        held[key] = nil
                    case .panic:
                        held.removeAll()
                    default:
                        break
                    }
                    receive(event.message)
                }
                try await clock.sleep(until: start + .seconds(file.duration - offset), tolerance: .zero)
                try Task.checkCancellation()
            } catch {
                return
            }
            self?.cancelPlayback()
            self?.position = file.duration
            finished()
        }
    }
}
