import Synchronization

enum PianoEvent: Equatable {
    case noteOn(Int, velocity: Float, soft: Bool)
    case noteOff(Int, velocity: Float = 0.5)
    case damper(Float)
    case allOff
}

/// The main actor is the sole producer. The audio callback is the sole consumer.
final class PianoEventQueue: @unchecked Sendable {
    private static let capacity = 256
    private let events: UnsafeMutablePointer<PianoEvent>
    private let read = Atomic<Int>(0)
    private let write = Atomic<Int>(0)
    private let overflow = Atomic<Bool>(false)
    private let damper: Atomic<Float>

    init(initialDamper: Float) {
        damper = Atomic(initialDamper)
        events = .allocate(capacity: Self.capacity)
        events.initialize(repeating: .allOff, count: Self.capacity)
    }

    deinit {
        events.deinitialize(count: Self.capacity)
        events.deallocate()
    }

    func push(_ event: PianoEvent) {
        switch event {
        case let .damper(position): damper.store(position, ordering: .relaxed)
        case .allOff: damper.store(0, ordering: .relaxed)
        default: break
        }
        let tail = write.load(ordering: .relaxed)
        let next = (tail + 1) % Self.capacity
        guard next != read.load(ordering: .acquiring) else {
            overflow.store(true, ordering: .releasing)
            return
        }
        events[tail] = event
        write.store(next, ordering: .releasing)
    }

    func drain(_ perform: (PianoEvent) -> Void) {
        var head = read.load(ordering: .relaxed)
        let reset = overflow.exchange(false, ordering: .acquiringAndReleasing)
        let tail = write.load(ordering: .acquiring)
        if reset {
            // A lost release must never leave a stuck key or pedal.
            read.store(tail, ordering: .releasing)
            perform(.allOff)
            perform(.damper(damper.load(ordering: .acquiring)))
            return
        }
        while head != tail {
            perform(events[head])
            head = (head + 1) % Self.capacity
        }
        read.store(head, ordering: .releasing)
    }
}
