import CoreMIDI

/// Velocity and pedal travel are normalized. Note ownership uses the UMP
/// group and channel together so separate groups can hold the same note.
enum PianoMIDI: Sendable {
    case press(channel: Int, note: Int, velocity: Float)
    case release(channel: Int, note: Int, velocity: Float? = nil)
    case damper(Float)
    case soft(Bool)
    case sostenuto(Bool, capture: Bool = true)
    case panic

    init?(ump: MIDIUniversalMessage) {
        switch ump.type {
        case .channelVoice1:
            let voice = ump.channelVoice1
            let status = UInt8(voice.status.rawValue) << 4 | voice.channel
            switch voice.status {
            case .controlChange:
                self.init(status: status, first: voice.controlChange.index, second: voice.controlChange.data, group: ump.group)
            case .noteOn, .noteOff:
                self.init(status: status, first: voice.note.number, second: voice.note.velocity, group: ump.group)
            default:
                return nil
            }
        case .channelVoice2:
            let voice = ump.channelVoice2
            let channel = Int(ump.group) * 16 + Int(voice.channel)
            switch voice.status {
            case .noteOn, .noteOff:
                let note = Int(voice.note.number)
                guard (21...108).contains(note) else { return nil }
                let velocity = Float(voice.note.velocity) / Float(UInt16.max)
                self = voice.status == .noteOn ? .press(channel: channel, note: note, velocity: velocity)
                    : .release(channel: channel, note: note, velocity: velocity)
            case .controlChange:
                let value = voice.controlChange.data
                self.init(controller: voice.controlChange.index,
                          value: Float(Double(value) / Double(UInt32.max)), down: value >= 0x8000_0000)
            default:
                return nil
            }
        default:
            return nil
        }
    }

    init?(status: UInt8, first: UInt8, second: UInt8, group: UInt8 = 0) {
        guard first < 128, second < 128 else { return nil }
        let channel = Int(group) * 16 + Int(status & 0x0F)
        let value = Float(second) / 127
        switch status & 0xF0 {
        case 0x80, 0x90:
            let note = Int(first)
            guard (21...108).contains(note) else { return nil }
            if status & 0xF0 == 0x90 && second != 0 {
                self = .press(channel: channel, note: note, velocity: value)
            } else {
                self = .release(channel: channel, note: note, velocity: status & 0xF0 == 0x80 ? value : nil)
            }
        case 0xB0:
            self.init(controller: first, value: value, down: second >= 64)
        default:
            return nil
        }
    }

    private init?(controller: UInt8, value: Float, down: Bool) {
        switch controller {
        case 64: self = .damper(value)
        case 66: self = .sostenuto(down)
        case 67: self = .soft(down)
        case 120, 123: self = .panic
        default: return nil
        }
    }
}
