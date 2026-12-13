import Foundation

struct PianoToneSettings: Codable, Equatable, Sendable {
    private var controls: [String: Int] = [:]
    private var levels: [Int: Float] = [:]

    subscript(_ parameter: PianoParameter) -> Int {
        get {
            let saved = controls[parameter.storageKey] ?? parameter.defaultPercent
            return Int(parameter.boundedPercent(Float(saved)).rounded())
        }
        set { controls[parameter.storageKey] = Int(parameter.boundedPercent(Float(newValue)).rounded()) }
    }

    mutating func fillMissingControl(_ parameter: PianoParameter, percent: Int) {
        if controls[parameter.storageKey] == nil {
            self[parameter] = percent
        }
    }

    func keyLevel(_ note: Int) -> Float {
        let value = levels[note] ?? 0
        return value.isFinite ? min(6, max(-6, value)) : 0
    }

    mutating func setKeyLevel(_ note: Int, db: Float) {
        guard PianoParameters.notes.contains(note), db.isFinite else { return }
        levels[note] = min(6, max(-6, db))
    }

    static func recover(from defaults: UserDefaults) -> Self {
        var tone = Self()
        for parameter in PianoParameter.allCases {
            if let saved = defaults.object(forKey: parameter.storageKey) as? Int {
                tone[parameter] = saved
            }
        }
        for note in PianoParameters.notes {
            let saved = defaults.float(forKey: PianoParameters.keyStorage(note))
            if saved != 0 { tone.setKeyLevel(note, db: saved) }
        }
        return tone
    }
}

struct PianoToneComparison: Codable, Equatable {
    enum Slot: String, CaseIterable, Codable {
        case a = "A"
        case b = "B"
    }

    static let storageKey = "pianoToneComparison"
    private(set) var active: Slot = .a
    var current: PianoToneSettings
    private var other: PianoToneSettings?

    init(current: PianoToneSettings) {
        self.current = current
    }

    mutating func select(_ slot: Slot) {
        guard slot != active else { return }
        let previous = current
        current = other ?? previous
        other = previous
        active = slot
    }

    mutating func resetCurrent() {
        // An unvisited slot still represents the pre-reset tone.
        if other == nil { other = current }
        current = PianoToneSettings()
    }

    init(defaults: UserDefaults) {
        if let data = defaults.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(Self.self, from: data) {
            self = saved
        } else {
            self.init(current: PianoToneSettings.recover(from: defaults))
        }
    }
}
