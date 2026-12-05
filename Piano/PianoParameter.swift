import Synchronization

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

    var identifier: String {
        switch self {
        case .reverb: "roomReverb"
        case .body: "soundboardBody"
        default: String(describing: self)
        }
    }

    var defaultPercent: Int {
        switch self {
        case .reverb: 30
        case .body: 45
        case .resonance, .filterCutoff, .filterSlope: 100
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
        }
    }

    var step: Int {
        switch self {
        case .unison, .inharmonicity: 50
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
