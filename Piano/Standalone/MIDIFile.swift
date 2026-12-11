import AudioToolbox
import Foundation

struct MIDIFile: Sendable {
    struct Event: Sendable {
        let time: TimeInterval
        let message: PianoMIDI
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
        self.duration = max(duration, ordered.last?.time ?? 0)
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
