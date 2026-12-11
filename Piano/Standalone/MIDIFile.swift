import AudioToolbox
import Foundation

struct MIDIFile: Sendable {
    struct Event: Sendable {
        let time: TimeInterval
        let message: PianoMIDI
    }

    struct PlaybackEvent: Sendable {
        let time: TimeInterval
        let event: PianoEvent
    }

    /// The notes that still need excitation at the start of a short pre-roll.
    struct Resonance {
        struct Note {
            let time: TimeInterval
            let velocity: Float
            let soft: Bool
            var release: Float?
        }

        var notes: [Int: Note] = [:]
        var damper: Float = 0
        var soft = false
        var sostenuto = false
        var captured: Set<Int> = []

        var pressed: Set<Int> { Set(notes.keys.filter { notes[$0]?.release == nil }) }

        mutating func apply(_ event: PlaybackEvent) {
            switch event.event {
            case let .noteOn(note, velocity, soft):
                notes[note] = Note(time: event.time, velocity: velocity, soft: soft)
            case let .noteOff(note, velocity):
                if damper > 0 || captured.contains(note) { notes[note]?.release = velocity }
                else { notes[note] = nil }
            case let .damper(position):
                damper = position
                if position == 0 { discardSeatedNotes() }
            case let .sostenuto(down, capture):
                if down && !sostenuto && capture { captured = pressed }
                sostenuto = down
                if !down {
                    captured.removeAll()
                    if damper == 0 { discardSeatedNotes() }
                }
            case let .softPedal(down): soft = down
            case .allOff: self = Resonance()
            }
        }

        private mutating func discardSeatedNotes() {
            notes = notes.filter { $0.value.release == nil || captured.contains($0.key) }
        }

        func seed(at time: TimeInterval, send: (PianoEvent) -> Void) {
            if damper > 0 { send(.damper(damper)) }
            if soft { send(.softPedal(true)) }
            let sorted = notes.sorted { $0.key < $1.key }
            func strike(_ note: Int, _ original: Note) {
                // Attenuate notes older than the pre-roll using a register-
                // dependent aftersound estimate. Recent attacks are replayed.
                let decay = 1.2 + 8.0 * pow(Double(note - 21) / 87, 2)
                let gain = pow(10.0, -decay * (time - original.time) / 32.0)
                guard gain > 0.008 else { return }
                send(.noteOn(note, velocity: original.velocity * Float(gain), soft: original.soft))
            }
            for (note, original) in sorted where captured.contains(note) { strike(note, original) }
            if sostenuto { send(.sostenuto(true, capture: !captured.isEmpty)) }
            for (note, original) in sorted where !captured.contains(note) { strike(note, original) }
            for (note, original) in sorted {
                if let release = original.release { send(.noteOff(note, velocity: release)) }
            }
        }
    }

    /// Forward repeated attacks while keeping overlapping notes held until their last release.
    struct NoteGate {
        private var held: [Int: Int] = [:]

        mutating func passes(_ event: PianoMIDI) -> Bool {
            switch event {
            case let .press(channel, note, _):
                held[channel * 128 + note, default: 0] += 1
            case let .release(channel, note, _):
                let key = channel * 128 + note
                if let count = held[key], count > 1 {
                    held[key] = count - 1
                    return false
                }
                held[key] = nil
            case .panic:
                held.removeAll()
            default:
                break
            }
            return true
        }
    }

    enum ImportError: Error {
        case invalidFile, noPlayableNotes
    }

    struct Pedals: Sendable, Equatable {
        var damper = 0
        var soft = false
        var sostenuto = false
    }

    private struct PedalChange: Sendable {
        let time: TimeInterval
        let pedals: Pedals
    }

    let name: String
    let events: [Event]
    let playback: [PlaybackEvent]
    let duration: TimeInterval
    private let pedalChanges: [PedalChange]

    init(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 16 * 1024 * 1024
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit else {
            throw ImportError.invalidFile
        }
        try self.init(name: url.deletingPathExtension().lastPathComponent, data: data)
    }

    init(name: String, data: Data) throws {
        // Format 2 contains independent patterns rather than one song.
        guard data.count >= 14, data.prefix(4).elementsEqual([0x4D, 0x54, 0x68, 0x64]),
              data[data.startIndex + 8] == 0, data[data.startIndex + 9] <= 1 else {
            throw ImportError.invalidFile
        }

        var sequence: MusicSequence?
        try Self.check(NewMusicSequence(&sequence))
        guard let sequence else { throw ImportError.invalidFile }
        defer { DisposeMusicSequence(sequence) }
        try Self.check(MusicSequenceFileLoadData(sequence, data as CFData, .midiType, []))
        var trackCount: UInt32 = 0
        try Self.check(MusicSequenceGetTrackCount(sequence, &trackCount))

        var events: [Event] = []
        var duration = 0.0
        for index in 0..<trackCount {
            try Task.checkCancellation()
            var track: MusicTrack?
            try Self.check(MusicSequenceGetIndTrack(sequence, index, &track))
            guard let track else { throw ImportError.invalidFile }
            var length: MusicTimeStamp = 0
            var size = UInt32(MemoryLayout<MusicTimeStamp>.size)
            try Self.check(MusicTrackGetProperty(track, kSequenceTrackProperty_TrackLength, &length, &size))
            duration = max(duration, try Self.seconds(at: length, in: sequence))
            try Self.read(track: track, sequence: sequence, into: &events)
        }
        guard events.contains(where: {
            if case .press = $0.message { return true }
            return false
        }) else { throw ImportError.noPlayableNotes }
        self.name = name
        let ordered = events.sorted { $0.time < $1.time }
        self.events = ordered
        let end = max(duration, ordered.last?.time ?? 0)
        self.duration = end
        var performance = PianoPerformance()
        var gate = NoteGate()
        var playback: [PlaybackEvent] = []
        for event in ordered {
            try Task.checkCancellation()
            if gate.passes(event.message) {
                performance.receive(event.message, from: 0) {
                    playback.append(PlaybackEvent(time: event.time, event: $0))
                }
            }
        }
        performance.disconnect(0) { playback.append(PlaybackEvent(time: end, event: $0)) }
        self.playback = playback
        var pedals = Pedals()
        pedalChanges = ordered.compactMap { event in
            switch event.message {
            case let .damper(value): pedals.damper = value
            case let .sostenuto(down, _): pedals.sostenuto = down
            case let .soft(value): pedals.soft = value
            case .panic: pedals = Pedals()
            default: return nil
            }
            return PedalChange(time: event.time, pedals: pedals)
        }
    }

    func eventIndex(at time: TimeInterval) -> Int {
        firstIndex(at: time, in: events, timeOf: \.time)
    }

    func playbackIndex(at time: TimeInterval) -> Int {
        firstIndex(at: time, in: playback, timeOf: \.time)
    }

    // Events exactly at the destination run in their original order during playback.
    func pedals(before time: TimeInterval) -> Pedals {
        let index = firstIndex(at: time, in: pedalChanges, timeOf: \.time)
        return index == 0 ? Pedals() : pedalChanges[index - 1].pedals
    }

    private func firstIndex<T>(at time: TimeInterval, in entries: [T], timeOf: (T) -> TimeInterval) -> Int {
        var lower = 0
        var upper = entries.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if timeOf(entries[middle]) < time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw ImportError.invalidFile }
    }

    private static func append(_ message: PianoMIDI?, at beat: MusicTimeStamp,
                               in sequence: MusicSequence, to events: inout [Event]) throws {
        guard let message else { return }
        guard events.count < 500_000 else { throw ImportError.invalidFile }
        events.append(Event(time: try seconds(at: beat, in: sequence), message: message))
    }

    private static func seconds(at beat: MusicTimeStamp, in sequence: MusicSequence) throws -> TimeInterval {
        var seconds = 0.0
        try check(MusicSequenceGetSecondsForBeats(sequence, beat, &seconds))
        guard seconds.isFinite, (0...86_400).contains(seconds) else { throw ImportError.invalidFile }
        return seconds
    }

    private static func read(track: MusicTrack, sequence: MusicSequence, into events: inout [Event]) throws {
        var iterator: MusicEventIterator?
        try check(NewMusicEventIterator(track, &iterator))
        guard let iterator else { throw ImportError.invalidFile }
        defer { DisposeMusicEventIterator(iterator) }
        while true {
            try Task.checkCancellation()
            var hasEvent: DarwinBoolean = false
            try check(MusicEventIteratorHasCurrentEvent(iterator, &hasEvent))
            guard hasEvent.boolValue else { return }
            var beat: MusicTimeStamp = 0
            var type: MusicEventType = 0
            var data: UnsafeRawPointer?
            var size: UInt32 = 0
            try check(MusicEventIteratorGetEventInfo(iterator, &beat, &type, &data, &size))
            if let data {
                switch type {
                case MusicEventType(kMusicEventType_MIDINoteMessage) where size >= MemoryLayout<MIDINoteMessage>.size:
                    let note = data.loadUnaligned(as: MIDINoteMessage.self)
                    if note.channel < 16, note.channel != 9, (21...108).contains(note.note),
                       note.velocity > 0, note.duration > 0 {
                        try append(PianoMIDI(status: 0x90 | note.channel, first: note.note, second: note.velocity),
                                   at: beat, in: sequence, to: &events)
                        // AudioToolbox uses zero for an unknown file release velocity.
                        let release = PianoMIDI.release(channel: Int(note.channel), note: Int(note.note),
                                                       velocity: note.releaseVelocity == 0 ? nil : Int(note.releaseVelocity))
                        try append(release,
                                   at: beat + Double(note.duration), in: sequence, to: &events)
                    }
                case MusicEventType(kMusicEventType_MIDIChannelMessage) where size >= MemoryLayout<MIDIChannelMessage>.size:
                    let cc = data.loadUnaligned(as: MIDIChannelMessage.self)
                    if cc.status & 0xF0 == 0xB0, cc.status & 0x0F != 9 {
                        try append(PianoMIDI(status: cc.status, first: cc.data1, second: cc.data2),
                                   at: beat, in: sequence, to: &events)
                    }
                default:
                    break
                }
            }
            try check(MusicEventIteratorNextEvent(iterator))
        }
    }
}
