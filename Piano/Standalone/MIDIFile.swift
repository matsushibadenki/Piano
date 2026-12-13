import AudioToolbox
import Foundation

struct MIDIFile: Sendable {
    enum Speed: Double, CaseIterable, Sendable {
        case tenth = 0.1
        case fifth = 0.2
        case threeTenths = 0.3
        case twoFifths = 0.4
        case half = 0.5
        case normal = 1
        case oneAndAHalf = 1.5
        case double = 2
        case twoAndAHalf = 2.5
        case triple = 3
    }

    struct Event: Sendable {
        let time: TimeInterval
        let message: PianoMIDI
        let track: Int
    }

    struct PlaybackEvent: Sendable {
        let time: TimeInterval
        let event: PianoEvent
    }

    enum Hand: Int, CaseIterable, Sendable {
        case unassigned, left, right

        var title: String {
            switch self {
            case .unassigned: "Unassigned"
            case .left: "Left hand"
            case .right: "Right hand"
            }
        }

        static func inferred(from name: String) -> Hand {
            let text = name.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            let spaced = " " + words.joined(separator: " ") + " "
            func matches(_ side: String, abbreviation: String, initials: String, characters: String) -> Bool {
                words.contains(abbreviation) || words.contains(side) || words.contains(side + "hand")
                    || spaced.contains(initials)
                    || text.contains(characters)
            }
            let left = matches("left", abbreviation: "lh", initials: " l h ", characters: "左手")
            let right = matches("right", abbreviation: "rh", initials: " r h ", characters: "右手")
            if left == right { return .unassigned }
            return left ? .left : .right
        }
    }

    struct Track: Identifiable, Sendable {
        let id: Int
        let name: String?
        var inferredHand: Hand { name.map(Hand.inferred) ?? .unassigned }
    }

    enum PlayHands: String, CaseIterable, Sendable {
        case all, left, right

        var title: String {
            switch self {
            case .all: "Both hands"
            case .left: Hand.left.title
            case .right: Hand.right.title
            }
        }

        var solo: Hand? {
            switch self {
            case .all: nil
            case .left: .left
            case .right: .right
            }
        }
    }

    struct HandSelection: Equatable, Sendable {
        var assignments: [Int: Hand] = [:]
        var playback: PlayHands = .all

        func hand(for track: Track) -> Hand { assignments[track.id] ?? track.inferredHand }
    }

    struct KeyHands: OptionSet, Sendable {
        let rawValue: UInt8
        static let unassigned = Self(rawValue: 1)
        static let left = Self(rawValue: 2)
        static let right = Self(rawValue: 4)
    }

    struct DisplayEvent: Sendable {
        enum Change: Sendable {
            case key(Int, KeyHands)
            case clearKeys
            case pedal(PianoMIDI)
        }

        let time: TimeInterval
        let change: Change

        func update(_ keys: inout [Int: KeyHands]) {
            switch change {
            case let .key(note, hands): keys[note] = hands.isEmpty ? nil : hands
            case .clearKeys: keys.removeAll()
            case .pedal: break
            }
        }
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

        func seed(at time: TimeInterval, speed: Speed = .normal, send: (PianoEvent) -> Void) {
            if damper > 0 { send(.damper(damper)) }
            if soft { send(.softPedal(true)) }
            let sorted = notes.sorted { $0.key < $1.key }
            func strike(_ note: Int, _ original: Note) {
                // Attenuate notes older than the pre-roll using a register-
                // dependent aftersound estimate. Recent attacks are replayed.
                let decay = 1.2 + 8.0 * pow(Double(note - 21) / 87, 2)
                let elapsed = (time - original.time) / speed.rawValue
                let gain = pow(10.0, -decay * elapsed / 32.0)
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

    typealias Pedals = PianoPedals

    private struct PedalChange: Sendable {
        let time: TimeInterval
        let pedals: Pedals
    }

    let name: String
    let tracks: [Track]
    let events: [Event]
    let playback: [PlaybackEvent]
    let duration: TimeInterval
    let display: [DisplayEvent]
    private let selection: HandSelection
    private let pedalChanges: [PedalChange]

    init(url: URL) throws {
        try self.init(name: url.deletingPathExtension().lastPathComponent, data: Self.readData(from: url))
    }

    static func readData(from url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 16 * 1024 * 1024
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit else {
            throw ImportError.invalidFile
        }
        return data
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
        var tracks: [Track] = []
        for index in 0..<trackCount {
            try Task.checkCancellation()
            var track: MusicTrack?
            try Self.check(MusicSequenceGetIndTrack(sequence, index, &track))
            guard let track else { throw ImportError.invalidFile }
            var length: MusicTimeStamp = 0
            var size = UInt32(MemoryLayout<MusicTimeStamp>.size)
            try Self.check(MusicTrackGetProperty(track, kSequenceTrackProperty_TrackLength, &length, &size))
            duration = max(duration, try Self.seconds(at: length, in: sequence))
            if let playable = try Self.read(track: track, id: Int(index), sequence: sequence, into: &events) {
                tracks.append(playable)
            }
        }
        guard events.contains(where: {
            if case .press = $0.message { return true }
            return false
        }) else { throw ImportError.noPlayableNotes }
        let ordered = events.sorted { $0.time < $1.time }
        let end = max(duration, ordered.last?.time ?? 0)
        try self.init(name: name, tracks: tracks, events: ordered, duration: end, selection: HandSelection())
    }

    func selectingHands(_ selection: HandSelection) throws -> MIDIFile {
        if self.selection == selection { return self }
        return try MIDIFile(name: name, tracks: tracks, events: events, duration: duration, selection: selection)
    }

    private init(name: String, tracks: [Track], events: [Event], duration: TimeInterval,
                 selection: HandSelection) throws {
        self.name = name
        self.tracks = tracks
        self.events = events
        self.duration = duration
        self.selection = selection
        let hands = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, selection.hand(for: $0)) })
        let solo = selection.playback.solo
        var performance = PianoPerformance()
        var gate = NoteGate()
        var playback: [PlaybackEvent] = []
        var display: [DisplayEvent] = []
        var keyCounts = Array(repeating: 0, count: 128 * Hand.allCases.count)
        var pedals = Pedals()
        var pedalChanges: [PedalChange] = []
        for event in events {
            try Task.checkCancellation()
            let hand = hands[event.track] ?? .unassigned
            switch event.message {
            case let .press(_, note, _), let .release(_, note, _):
                if let solo, hand != solo { continue }
                let offset = note * Hand.allCases.count
                let index = offset + hand.rawValue
                if case .press = event.message {
                    keyCounts[index] += 1
                    if keyCounts[index] > 1 { break }
                } else {
                    if keyCounts[index] == 0 { break }
                    keyCounts[index] -= 1
                    if keyCounts[index] > 0 { break }
                }
                var active: UInt8 = 0
                for group in Hand.allCases where keyCounts[offset + group.rawValue] > 0 {
                    active |= 1 << group.rawValue
                }
                display.append(DisplayEvent(time: event.time, change: .key(note, KeyHands(rawValue: active))))
            case .panic:
                keyCounts = Array(repeating: 0, count: keyCounts.count)
                display.append(DisplayEvent(time: event.time, change: .clearKeys))
            default:
                break
            }
            if gate.passes(event.message) {
                performance.receive(event.message, from: 0) {
                    playback.append(PlaybackEvent(time: event.time, event: $0))
                    switch $0 {
                    case let .damper(value):
                        display.append(DisplayEvent(time: event.time, change: .pedal(.damper(value))))
                    case let .softPedal(down):
                        display.append(DisplayEvent(time: event.time, change: .pedal(.soft(down))))
                    case let .sostenuto(down, capture):
                        display.append(DisplayEvent(time: event.time, change: .pedal(.sostenuto(down, capture: capture))))
                    default: break
                    }
                }
            }
            switch event.message {
            case let .damper(value): pedals.damper = value
            case let .sostenuto(down, _): pedals.sostenuto = down
            case let .soft(down): pedals.soft = down
            case .panic: pedals = Pedals()
            default: continue
            }
            pedalChanges.append(PedalChange(time: event.time, pedals: pedals))
        }
        performance.disconnect(0) { playback.append(PlaybackEvent(time: duration, event: $0)) }
        self.playback = playback
        self.display = display
        self.pedalChanges = pedalChanges
    }

    func eventIndex(at time: TimeInterval) -> Int {
        firstIndex(at: time, in: events, timeOf: \.time)
    }

    func playbackIndex(at time: TimeInterval) -> Int {
        firstIndex(at: time, in: playback, timeOf: \.time)
    }

    func displayIndex(at time: TimeInterval) -> Int {
        firstIndex(at: time, in: display, timeOf: \.time)
    }

    func keys(before time: TimeInterval) throws -> [Int: KeyHands] {
        var keys: [Int: KeyHands] = [:]
        for index in 0..<displayIndex(at: time) {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            display[index].update(&keys)
        }
        return keys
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
                               in sequence: MusicSequence, track: Int, to events: inout [Event]) throws {
        guard let message else { return }
        guard events.count < 500_000 else { throw ImportError.invalidFile }
        events.append(Event(time: try seconds(at: beat, in: sequence), message: message, track: track))
    }

    private static func seconds(at beat: MusicTimeStamp, in sequence: MusicSequence) throws -> TimeInterval {
        var seconds = 0.0
        try check(MusicSequenceGetSecondsForBeats(sequence, beat, &seconds))
        guard seconds.isFinite, (0...86_400).contains(seconds) else { throw ImportError.invalidFile }
        return seconds
    }

    private static func read(track: MusicTrack, id: Int, sequence: MusicSequence,
                             into events: inout [Event]) throws -> Track? {
        var iterator: MusicEventIterator?
        try check(NewMusicEventIterator(track, &iterator))
        guard let iterator else { throw ImportError.invalidFile }
        defer { DisposeMusicEventIterator(iterator) }
        var name: String?
        var hasNotes = false
        while true {
            try Task.checkCancellation()
            var hasEvent: DarwinBoolean = false
            try check(MusicEventIteratorHasCurrentEvent(iterator, &hasEvent))
            guard hasEvent.boolValue else { return hasNotes ? Track(id: id, name: name) : nil }
            var beat: MusicTimeStamp = 0
            var type: MusicEventType = 0
            var data: UnsafeRawPointer?
            var size: UInt32 = 0
            try check(MusicEventIteratorGetEventInfo(iterator, &beat, &type, &data, &size))
            if let data {
                switch type {
                case MusicEventType(kMusicEventType_Meta) where name == nil && size >= 8:
                    // A MIDIMetaEvent has an eight-byte header and a variable payload.
                    let length = Int(data.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                    if data.load(as: UInt8.self) == 0x03, length > 0, length <= Int(size) - 8 {
                        let bytes = Data(bytes: data + 8, count: length)
                        let text = (String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1))?
                            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
                        if let text, !text.isEmpty { name = text }
                    }
                case MusicEventType(kMusicEventType_MIDINoteMessage) where size >= MemoryLayout<MIDINoteMessage>.size:
                    let note = data.loadUnaligned(as: MIDINoteMessage.self)
                    if note.channel < 16, note.channel != 9, (21...108).contains(note.note),
                       note.velocity > 0, note.duration > 0 {
                        hasNotes = true
                        try append(PianoMIDI(status: 0x90 | note.channel, first: note.note, second: note.velocity),
                                   at: beat, in: sequence, track: id, to: &events)
                        // AudioToolbox uses zero for an unknown file release velocity.
                        let release = PianoMIDI.release(channel: Int(note.channel), note: Int(note.note),
                                                       velocity: note.releaseVelocity == 0 ? nil : Float(note.releaseVelocity) / 127)
                        try append(release,
                                   at: beat + Double(note.duration), in: sequence, track: id, to: &events)
                    }
                case MusicEventType(kMusicEventType_MIDIChannelMessage) where size >= MemoryLayout<MIDIChannelMessage>.size:
                    let cc = data.loadUnaligned(as: MIDIChannelMessage.self)
                    if cc.status & 0xF0 == 0xB0, cc.status & 0x0F != 9 {
                        try append(PianoMIDI(status: cc.status, first: cc.data1, second: cc.data2),
                                   at: beat, in: sequence, track: id, to: &events)
                    }
                default:
                    break
                }
            }
            try check(MusicEventIteratorNextEvent(iterator))
        }
    }
}
