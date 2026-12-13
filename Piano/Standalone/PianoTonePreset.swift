import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Portable tone settings, independent of the two local comparison slots.
struct PianoTonePreset: Transferable, Sendable {
    enum ReadError: Error {
        case invalidFormat, unsupportedVersion, fileTooLarge
    }

    private struct Archive: Codable {
        let format: String
        let version: Int
        let tone: PianoToneSettings
    }

    private static let format = "com.local.PhysicalPiano.tone"
    private static let version = 1
    private static let maxBytes = 64 * 1_024
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { try $0.encoded() }
    }

    let tone: PianoToneSettings

    init(tone: PianoToneSettings) {
        // Include factory values as well as edited controls so later changes
        // to the instrument's defaults do not change this preset.
        var snapshot = PianoToneSettings()
        for parameter in PianoParameter.allCases {
            snapshot[parameter] = tone[parameter]
        }
        for note in PianoParameters.notes {
            let level = tone.keyLevel(note)
            if level != 0 { snapshot.setKeyLevel(note, db: level) }
        }
        self.tone = snapshot
    }

    init(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: Self.maxBytes + 1) else { throw ReadError.invalidFormat }
        try self.init(data: data)
    }

    init(data: Data) throws {
        guard data.count <= Self.maxBytes else { throw ReadError.fileTooLarge }
        let archive = try JSONDecoder().decode(Archive.self, from: data)
        guard archive.format == Self.format else { throw ReadError.invalidFormat }
        guard archive.version == Self.version else { throw ReadError.unsupportedVersion }
        var tone = archive.tone
        // Older presets retain the voicing they had before these controls existed.
        tone.fillMissingControl(.warmth, percent: 0)
        tone.fillMissingControl(.attackGrain, percent: 0)
        tone.fillMissingControl(.quietCompensation, percent: 0)
        for gain in [PianoParameter.eqBass, .eqMid, .eqHigh] {
            tone.fillMissingControl(gain, percent: 50)
        }
        self.init(tone: tone)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Archive(format: Self.format, version: Self.version, tone: tone))
    }
}
