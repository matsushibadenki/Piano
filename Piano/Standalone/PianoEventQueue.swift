import Synchronization

enum PianoEvent: Equatable, Sendable {
    case noteOn(Int, velocity: Float, soft: Bool)
    case noteOff(Int, velocity: Float = 0.5)
    case damper(Float)
    case softPedal(Bool)
    case sostenuto(Bool, capture: Bool = true)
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
    private let sostenuto = Atomic<Bool>(false)
    private let softPedal = Atomic<Bool>(false)
    // Producer only. File playback already renders pedal movement and all
    // sympathetic strings. Remember the lift for anyone joining on live keys.
    private var pendingFileDamper: Float?

    init(initialDamper: Float) {
        damper = Atomic(initialDamper)
        events = .allocate(capacity: Self.capacity)
        events.initialize(repeating: .allOff, count: Self.capacity)
    }

    deinit {
        events.deinitialize(count: Self.capacity)
        events.deallocate()
    }

    func pushFilePedal(_ event: PianoEvent, keysHeld: Bool) {
        switch event {
        case let .damper(position) where !keysHeld && damper.load(ordering: .relaxed) == 0:
            pendingFileDamper = position > 0 ? position : nil
        case .softPedal:
            // Live attacks already carry the combined soft-pedal flag.
            break
        default:
            push(event)
        }
    }

    func push(_ event: PianoEvent) {
        switch event {
        case .noteOn:
            if let position = pendingFileDamper { push(.damper(position)) }
        case let .damper(position):
            pendingFileDamper = nil
            damper.store(position, ordering: .relaxed)
        case let .softPedal(down): softPedal.store(down, ordering: .relaxed)
        case let .sostenuto(down, _): sostenuto.store(down, ordering: .relaxed)
        case .allOff:
            pendingFileDamper = nil
            sostenuto.store(false, ordering: .relaxed)
            damper.store(0, ordering: .relaxed)
            softPedal.store(false, ordering: .relaxed)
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
            if sostenuto.load(ordering: .acquiring) { perform(.sostenuto(true, capture: false)) }
            if softPedal.load(ordering: .acquiring) { perform(.softPedal(true)) }
            return
        }
        while head != tail {
            perform(events[head])
            head = (head + 1) % Self.capacity
        }
        read.store(head, ordering: .releasing)
    }
}
