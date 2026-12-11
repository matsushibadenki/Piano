import AVFoundation

enum MIDIWAVExport {
    enum ExportError: Error {
        case tooLong, bufferUnavailable
    }

    private static let sampleRate = 48_000.0
    private static let capacity: AVAudioFrameCount = 2_048

    static func render(_ file: MIDIFile, settings: PianoToneSettings) throws -> URL {
        let end = frame(at: file.duration)
        let decay = PianoParameter.roomDecay.displayed(Float(settings[.roomDecay]))
        let total = end + frame(at: max(2.0, Double(decay) + 0.75))
        // Standard RIFF/WAVE stores the data size in a 32-bit field.
        guard total * 6 < Int(UInt32.max) - 4_096 else { throw ExportError.tooLong }
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let destination = directory.appendingPathComponent(file.name).appendingPathExtension("wav")
        do {
            try write(file, to: destination, settings: settings, end: end, total: total)
            try Task.checkCancellation()
            return destination
        } catch {
            discard(destination)
            throw error
        }
    }

    static func discard(_ temporaryFile: URL) {
        try? FileManager.default.removeItem(at: temporaryFile.deletingLastPathComponent())
    }

    private static func frame(at elapsed: TimeInterval) -> Int {
        Int((elapsed * sampleRate).rounded())
    }

    private static func write(_ file: MIDIFile, to url: URL, settings: PianoToneSettings, end: Int, total: Int) throws {
        let fileSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let writer = try AVAudioFile(forWriting: url, settings: fileSettings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: capacity),
              let channels = buffer.floatChannelData else { throw ExportError.bufferUnavailable }
        let model = PianoModel(sampleRate: sampleRate)
        for parameter in PianoParameter.allCases {
            model.setParameter(parameter, percent: Float(settings[parameter]))
        }
        // Give the shared renderer's smooth controls time to reach the saved settings.
        for _ in 0..<10 {
            try Task.checkCancellation()
            model.render(channels[0], channels[1], frames: capacity)
        }

        let fadeFrames = frame(at: 0.025)
        var written = 0
        func render(until target: Int) throws {
            while written < target {
                try Task.checkCancellation()
                let count = min(Int(capacity), target - written)
                model.render(channels[0], channels[1], frames: UInt32(count))
                let firstFade = max(0, total - fadeFrames - written)
                if firstFade < count {
                    for i in firstFade..<count {
                        let gain = Float(total - written - i - 1) / Float(fadeFrames)
                        channels[0][i] *= gain
                        channels[1][i] *= gain
                    }
                }
                buffer.frameLength = AVAudioFrameCount(count)
                try writer.write(from: buffer)
                written += count
            }
        }

        var performance = PianoPerformance()
        var notes = MIDIFile.NoteGate()
        let apply: (PianoEvent) -> Void = { $0.apply(to: model, keyLevel: settings.keyLevel) }
        for event in file.events {
            try Task.checkCancellation()
            try render(until: frame(at: event.time))
            if notes.passes(event.message) { performance.receive(event.message, from: 0, send: apply) }
        }
        try render(until: end)
        performance.disconnect(0, send: apply)
        try render(until: total)
    }
}
