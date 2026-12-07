import Synchronization

func noteName(_ note: Int) -> String {
    let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
    return "\(names[note % 12])\(note / 12 - 1)"
}

enum PianoParameter: UInt32, CaseIterable {
    case reverb = 0
    case body = 1
    case hammer = 2
    case brightness = 3
    case decay = 4
    case unison = 5
    case inharmonicity = 6
    case resonance = 7
    case volume = 8
    case filterCutoff = 9
    case filterSlope = 10
    case actionNoise = 11
    case releaseNoise = 12
    case halfPedalResponse = 13
    case softPedalDepth = 14
    case cabinetResonance = 15
    case cabinetBass = 16
    case cabinetMid = 17
    case cabinetTreble = 18
    case lidReflection = 19
    case lidOpening = 20
    case duplexResonance = 21
    case pedalNoise = 22
    case touchCurve = 23
    case pedalStart = 24
    case pedalFull = 25
    case stereoWidth = 26
    case minimumVelocity = 27
    case maximumVelocity = 28
    case roomDecay = 29
    case audience = 30
    case eqBass = 31
    case eqMid = 32
    case eqHigh = 33

    var identifier: String {
        switch self {
        case .reverb: "roomReverb"
        case .body: "soundboardBody"
        default: String(describing: self)
        }
    }

    var defaultPercent: Int {
        switch self {
        case .pedalStart, .minimumVelocity, .audience: 0
        case .pedalFull, .maximumVelocity: 100
        case .roomDecay: 25
        case .reverb: 30
        case .body: 45
        case .lidReflection: 35
        case .cabinetResonance: 12
        case .duplexResonance: 26
        case .pedalNoise: 25
        case .resonance, .filterCutoff, .filterSlope, .softPedalDepth, .lidOpening: 100
        default: 50
        }
    }

    var title: String {
        switch self {
        case .reverb: "Room reverb"
        case .body: "Soundboard body"
        case .hammer: "Hammer"
        case .brightness: "Brightness"
        case .decay: "Decay"
        case .unison: "Unison"
        case .inharmonicity: "Inharmonicity"
        case .resonance: "Resonance"
        case .volume: "Volume"
        case .filterCutoff: "Filter cutoff"
        case .filterSlope: "Filter slope"
        case .actionNoise: "Key action noise"
        case .releaseNoise: "Key release noise"
        case .halfPedalResponse: "Half-pedal response"
        case .softPedalDepth: "Soft pedal depth"
        case .cabinetResonance: "Cabinet resonance"
        case .cabinetBass: "Cabinet bass"
        case .cabinetMid: "Cabinet mid"
        case .cabinetTreble: "Cabinet treble"
        case .lidReflection: "Lid reflection"
        case .lidOpening: "Lid opening"
        case .duplexResonance: "Duplex resonance"
        case .pedalNoise: "Pedal noise"
        case .touchCurve: "Touch curve"
        case .pedalStart: "Lift starts"
        case .pedalFull: "Fully lifted"
        case .stereoWidth: "Stereo width"
        case .minimumVelocity: "Softest strike"
        case .maximumVelocity: "Hardest strike"
        case .roomDecay: "Hall decay"
        case .audience: "Audience mix"
        case .eqBass: "Low EQ"
        case .eqMid: "Mid EQ"
        case .eqHigh: "High EQ"
        }
    }

    var step: Int {
        switch self {
        case .unison, .inharmonicity, .lidOpening: 50
        case .filterSlope: 100
        default: 1
        }
    }

    func boundedPercent(_ percent: Float) -> Float {
        let clamped = min(100, max(0, percent))
        guard step > 1 else { return clamped }
        let interval = Float(step)
        return (clamped / interval).rounded() * interval
    }

    // Panel and AU share the same physical readout for normalized controls.
    var displayRange: ClosedRange<Float> {
        switch self {
        case .touchCurve: -100...100
        case .pedalStart: 0...49
        case .pedalFull: 51...100
        case .stereoWidth: 0...200
        case .minimumVelocity: 1...63
        case .maximumVelocity: 65...127
        case .roomDecay: 0.25...3.25
        case .eqBass, .eqMid, .eqHigh: -6...6
        case .filterSlope: 0...1
        default: 0...100
        }
    }

    func displayed(_ percent: Float) -> Float {
        displayRange.lowerBound + percent * (displayRange.upperBound - displayRange.lowerBound) / 100
    }

    func normalized(_ displayed: Float) -> Float {
        (displayed - displayRange.lowerBound) * 100 / (displayRange.upperBound - displayRange.lowerBound)
    }

    var storageKey: String { identifier + "Percent" }
}

/// Shared between control/host threads and one render callback.
final class PianoParameters: Sendable {
    private final class Value: Sendable {
        let percent: Atomic<Float>
        init(_ percent: Int) { self.percent = Atomic(Float(percent)) }
    }

    private let controls = PianoParameter.allCases
    private let values = PianoParameter.allCases.map { Value($0.defaultPercent) }

    static let notes = 21...108
    static let keyAddressBase = 128
    static func keyStorage(_ note: Int) -> String { "keyLevelDB_\(note)" }
    private let keyLevels = notes.map { _ in Value(0) }

    func keyLevel(_ note: Int) -> Float {
        keyLevels[note - Self.notes.lowerBound].percent.load(ordering: .relaxed)
    }

    func setKeyLevel(_ note: Int, db: Float) {
        guard Self.notes.contains(note), db.isFinite else { return }
        keyLevels[note - Self.notes.lowerBound].percent.store(min(6, max(-6, db)), ordering: .relaxed)
    }

    func get(_ parameter: PianoParameter) -> Float {
        values[Int(parameter.rawValue)].percent.load(ordering: .relaxed)
    }

    @discardableResult
    func set(_ parameter: PianoParameter, _ percent: Float) -> Float? {
        guard percent.isFinite else { return nil }
        let amount = parameter.boundedPercent(percent)
        values[Int(parameter.rawValue)].percent.store(amount, ordering: .relaxed)
        return amount
    }

    func apply(to model: PianoModel) {
        for parameter in controls {
            model.setParameter(parameter, percent: get(parameter))
        }
    }
}
