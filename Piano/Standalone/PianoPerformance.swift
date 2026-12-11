import CoreMIDI
import Foundation

struct PianoPedals: Equatable, Sendable {
    var damper: Float = 0
    var soft = false
    var sostenuto = false
}

/// Resolves touch, accessibility and external MIDI into events for one instrument.
struct PianoPerformance {
    private struct MIDIKey: Hashable {
        let source: MIDIEndpointRef
        let channel: Int
        let note: Int
    }

    var velocity = 60.0
    var pedal = 0.0
    var softPedal = false
    private(set) var localSostenuto = false
    private var midiSostenutos: Set<MIDIEndpointRef> = []
    var sostenuto: Bool { localSostenuto || !midiSostenutos.isEmpty }

    private var touches: Set<Int> = []
    private var accessibilityNotes: [Int: UUID] = [:]
    private var midiKeys: Set<MIDIKey> = []
    private var midiDampers: [MIDIEndpointRef: Int] = [:]
    private var midiSoftPedals: Set<MIDIEndpointRef> = []

    var pressed: Set<Int> {
        touches.union(accessibilityNotes.keys).union(midiKeys.map(\.note))
    }

    var damper: Float {
        max(Float(pedal) / 100, Float(midiDampers.values.max() ?? 0) / 127)
    }

    private var soft: Bool { softPedal || !midiSoftPedals.isEmpty }

    /// Endpoint zero belongs to the file. Only live pedals are overlaid on its renderer.
    var livePedals: PianoPedals {
        let midiDamper = midiDampers.lazy.filter { $0.key != 0 }.map(\.value).max() ?? 0
        return PianoPedals(damper: max(Float(pedal) / 100, Float(midiDamper) / 127),
                           soft: softPedal || midiSoftPedals.contains { $0 != 0 },
                           sostenuto: localSostenuto || midiSostenutos.contains { $0 != 0 })
    }

    mutating func setSostenuto(_ down: Bool, send: (PianoEvent) -> Void) {
        let previous = sostenuto
        localSostenuto = down
        if previous != sostenuto { send(.sostenuto(sostenuto)) }
    }

    mutating func setSoftPedal(_ down: Bool, send: (PianoEvent) -> Void) {
        let previous = soft
        softPedal = down
        if previous != soft { send(.softPedal(soft)) }
    }

    private func releaseIfUnheld(_ note: Int, velocity: Float = 0.5, send: (PianoEvent) -> Void) {
        if !touches.contains(note), accessibilityNotes[note] == nil, !midiKeys.contains(where: { $0.note == note }) {
            send(.noteOff(note, velocity: velocity))
        }
    }

    mutating func updateTouches(_ notes: Set<Int>, send: (PianoEvent) -> Void) {
        let previous = touches
        touches = notes
        for note in previous.subtracting(notes) { releaseIfUnheld(note, send: send) }
        for note in notes.subtracting(previous) { send(.noteOn(note, velocity: Float(velocity) / 100, soft: soft)) }
    }

    mutating func beginAccessibleNote(_ note: Int, send: (PianoEvent) -> Void) -> UUID {
        let token = UUID()
        accessibilityNotes[note] = token
        send(.noteOn(note, velocity: Float(velocity) / 100, soft: soft))
        return token
    }

    mutating func endAccessibleNote(_ note: Int, token: UUID, send: (PianoEvent) -> Void) {
        guard accessibilityNotes[note] == token else { return }
        accessibilityNotes[note] = nil
        releaseIfUnheld(note, send: send)
    }

    mutating func releaseLocalKeys(send: (PianoEvent) -> Void) {
        let released = touches.union(accessibilityNotes.keys)
        touches.removeAll()
        accessibilityNotes.removeAll()
        for note in released { releaseIfUnheld(note, send: send) }
    }

    mutating func receive(_ event: PianoMIDI, from source: MIDIEndpointRef, send: (PianoEvent) -> Void) {
        switch event {
        case let .press(channel, note, velocity):
            midiKeys.insert(MIDIKey(source: source, channel: channel, note: note))
            send(.noteOn(note, velocity: Float(velocity) / 127, soft: soft))
        case let .release(channel, note, velocity):
            if midiKeys.remove(MIDIKey(source: source, channel: channel, note: note)) != nil {
                releaseIfUnheld(note, velocity: velocity.map { Float($0) / 127 } ?? 0.5, send: send)
            }
        case let .damper(value):
            midiDampers[source] = value
            send(.damper(damper))
        case let .sostenuto(down, capture):
            let previous = sostenuto
            if down { midiSostenutos.insert(source) } else { midiSostenutos.remove(source) }
            if previous != sostenuto { send(.sostenuto(sostenuto, capture: capture)) }
        case let .soft(down):
            let previous = soft
            if down { midiSoftPedals.insert(source) } else { midiSoftPedals.remove(source) }
            if previous != soft { send(.softPedal(soft)) }
        case .panic:
            disconnect(source, send: send)
        }
    }

    mutating func disconnect(_ source: MIDIEndpointRef, send: (PianoEvent) -> Void) {
        let released = midiKeys.filter { $0.source == source }
        midiKeys.subtract(released)
        for note in Set(released.map(\.note)) { releaseIfUnheld(note, send: send) }
        let previousSostenuto = sostenuto
        midiSostenutos.remove(source)
        if previousSostenuto != sostenuto { send(.sostenuto(sostenuto)) }
        midiDampers[source] = nil
        let previous = soft
        midiSoftPedals.remove(source)
        send(.damper(damper))
        if previous != soft { send(.softPedal(soft)) }
    }

    mutating func clearKeys() {
        touches.removeAll()
        accessibilityNotes.removeAll()
        midiKeys.removeAll()
    }

    mutating func resetInputs() {
        clearKeys()
        midiDampers.removeAll()
        midiSoftPedals.removeAll()
        midiSostenutos.removeAll()
        localSostenuto = false
        pedal = 0
    }
}
