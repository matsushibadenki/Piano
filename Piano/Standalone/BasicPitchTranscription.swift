import Accelerate
import AudioToolbox
import AVFoundation
import CoreML
import Foundation

// Swift adaptation of Spotify's Basic Pitch inference and note decoding.
// Copyright 2022–2024 Spotify AB. Licensed under Apache-2.0.
enum BasicPitchTranscription {
    struct Result: Sendable {
        let file: MIDIFile
        let data: Data
    }

    enum Failure: Error {
        case audio, tooLong, model, noNotes, midi
    }

    // Spotify Basic Pitch ICASSP 2022 model shape and analysis frame spacing.
    private static let rate = 22_050.0
    private static let windowSamples = 43_844
    private static let frameSamples = 256
    private static let windowFrames = 172
    private static let edgeFrames = 15
    private static let keptFrames = windowFrames - 2 * edgeFrames
    private static let blendFrames = 16
    private static let windowHopFrames = keptFrames - blendFrames
    private static let pitches = 88
    private static let maxSeconds = 15.0 * 60

    static func transcribe(
        _ url: URL, modelURL: URL? = Bundle.main.url(forResource: "BasicPitch", withExtension: "mlmodelc"),
        progress: (Double) -> Void
    ) throws -> Result {
        let samples = try readAudio(url)
        try Task.checkCancellation()
        guard let modelURL else { throw Failure.model }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: modelURL, configuration: configuration)
        let input = try MLMultiArray(shape: [1, NSNumber(value: windowSamples), 1], dataType: .float32)
        let features = try MLDictionaryFeatureProvider(dictionary: ["input_2": input])
        let frameCount = (samples.count + frameSamples - 1) / frameSamples
        var frames: [Float] = []
        var onsets: [Float] = []
        frames.reserveCapacity(frameCount * pitches)
        onsets.reserveCapacity(frameCount * pitches)

        for firstFrame in stride(from: 0, to: frameCount, by: windowHopFrames) {
            try Task.checkCancellation()
            // Keep every prediction on the same sample grid. Blend only the
            // interior frames, which have context on both sides of a join.
            let start = (firstFrame - edgeFrames) * frameSamples
            let count = min(keptFrames, frameCount - firstFrame)
            try autoreleasepool {
                input.withUnsafeMutableBufferPointer(ofType: Float.self) { values, strides in
                    for i in 0..<windowSamples {
                        let source = start + i
                        let sample = samples.indices.contains(source) ? samples[source] : 0
                        values[i * strides[1]] = sample.isFinite ? sample : 0
                    }
                }
                let output = try model.prediction(from: features)
                try merge(output, name: "Identity_1", firstFrame: firstFrame, count: count, into: &frames)
                try merge(output, name: "Identity_2", firstFrame: firstFrame, count: count, into: &onsets)
            }
            progress(0.9 * Double(firstFrame + count) / Double(frameCount))
            if firstFrame + count == frameCount { break }
        }

        let notes = try decode(frames: frames, onsets: onsets, samples: samples)
        guard !notes.isEmpty else { throw Failure.noNotes }
        let flux = try spectralFlux(samples)
        let timedNotes = try refineTiming(notes, frames: frames, onsets: onsets, flux: flux)
        let voicedNotes = try refineStrokes(timedNotes, onsets: onsets, samples: samples)
        let data = try encode(voicedNotes, duration: Double(samples.count) / rate)
        let file = try MIDIFile(name: url.deletingPathExtension().lastPathComponent, data: data)
        progress(1)
        return Result(file: file, data: data)
    }

    private static func readAudio(_ url: URL) throws -> [Float] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.length > 0, file.processingFormat.sampleRate > 0 else { throw Failure.audio }
        let sourceFrames = file.length
        let duration = Double(sourceFrames) / file.processingFormat.sampleRate
        guard duration <= maxSeconds else { throw Failure.tooLong }
        guard let target = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 8_192),
              let mono = output.floatChannelData?[0] else { throw Failure.audio }
        converter.downmix = true
        var readError: Error?
        var samples: [Float] = []
        samples.reserveCapacity(Int((duration * rate).rounded(.up)))
        while true {
            try Task.checkCancellation()
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { packets, inputStatus in
                let available = sourceFrames - file.framePosition
                guard available > 0 else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: input, frameCount: min(input.frameCapacity, packets, UInt32(clamping: available)))
                    inputStatus.pointee = input.frameLength > 0 ? .haveData : .endOfStream
                    return input.frameLength > 0 ? input : nil
                } catch {
                    readError = error
                    inputStatus.pointee = .endOfStream
                    return nil
                }
            }
            if readError != nil || conversionError != nil || status == .error { throw Failure.audio }
            let count = Int(output.frameLength)
            guard samples.count + count <= Int(maxSeconds * rate) else { throw Failure.tooLong }
            samples.append(contentsOf: UnsafeBufferPointer(start: mono, count: count))
            if status == .endOfStream { break }
            if count == 0 { throw Failure.audio }
        }
        guard !samples.isEmpty else { throw Failure.audio }
        return samples
    }

    private static func merge(_ output: MLFeatureProvider, name: String, firstFrame: Int, count: Int,
                              into values: inout [Float]) throws {
        guard let array = output.featureValue(for: name)?.multiArrayValue,
              array.shape.map(\.intValue) == [1, windowFrames, pitches],
              array.dataType == .float32 else { throw Failure.model }
        let strides = array.strides.map(\.intValue)
        let overlap = values.count / pitches - firstFrame
        array.withUnsafeBufferPointer(ofType: Float.self) { buffer in
            for frame in 0..<count {
                let source = (edgeFrames + frame) * strides[1]
                let destination = (firstFrame + frame) * pitches
                let fraction = Float(frame + 1) / Float(blendFrames + 1)
                let weight = fraction * fraction * (3 - 2 * fraction)
                for pitch in 0..<pitches {
                    let raw = buffer[source + pitch * strides[2]]
                    let value = raw.isFinite ? min(1, max(0, raw)) : 0
                    if frame < overlap {
                        let index = destination + pitch
                        values[index] += weight * (value - values[index])
                    } else {
                        values.append(value)
                    }
                }
            }
        }
    }

    struct Note {
        var start: Int
        var end: Int
        let pitch: Int
        var strength: Float
        var attackOffset = 0.0
        var releaseOffset = 0.0
    }

    // Sample only the partials of uncertain attacks. This keeps the waveform
    // check independent of the model without retaining a song-length spectrum.
    private struct AttackSpectrum {
        private static let partialWeights: [Float] = [1, 0.8, 0.6, 0.4]

        private static func hann(size: Int) -> [Float] {
            (0..<size).map { index in
                Float((1 - cos(2 * .pi * Double(index) / Double(size))) * 2 / Double(size))
            }
        }

        private struct Partial {
            let cosine: [Float]
            let sine: [Float]

            init(frequency: Double, taper: [Float]) {
                let angle = 2 * Double.pi * frequency / rate
                cosine = taper.enumerated().map { Float(cos(angle * Double($0.offset))) * $0.element }
                sine = taper.enumerated().map { Float(sin(angle * Double($0.offset))) * $0.element }
            }

            func amplitude(_ samples: UnsafeBufferPointer<Float>, centeredAt sample: Int) -> Float {
                let start = sample - cosine.count / 2
                let first = max(0, start)
                let count = min(samples.count, start + cosine.count) - first
                guard count > 0, let signal = samples.baseAddress?.advanced(by: first) else { return 0 }
                let offset = first - start
                var real: Float = 0
                var imaginary: Float = 0
                cosine.withUnsafeBufferPointer {
                    vDSP_dotpr(signal, 1, $0.baseAddress!.advanced(by: offset), 1, &real, vDSP_Length(count))
                }
                sine.withUnsafeBufferPointer {
                    vDSP_dotpr(signal, 1, $0.baseAddress!.advanced(by: offset), 1, &imaginary, vDSP_Length(count))
                }
                return hypotf(real, imaginary)
            }
        }

        struct Growth {
            let before: Float
            let increase: Float

            func rises(by ratio: Float, atLeast floor: Float) -> Bool {
                increase > max(before * ratio, floor)
            }
        }

        let samples: [Float]
        private let taper: [Float]
        private var partials = [Int: [Int: Partial]]()

        init(samples: [Float], windowSize: Int = 3_072) {
            self.samples = samples
            taper = Self.hann(size: windowSize)
        }

        private mutating func partial(of pitch: Int, harmonic: Int) -> Partial? {
            if let cached = partials[pitch]?[harmonic] { return cached }
            let frequency = 440 * pow(2, Double(pitch - 48) / 12) * Double(harmonic)
            guard frequency < rate / 2 else { return nil }
            let partial = Partial(frequency: frequency, taper: taper)
            partials[pitch, default: [:]][harmonic] = partial
            return partial
        }

        mutating func growth(of pitch: Int, harmonic: Int, at frame: Int) -> Growth {
            guard let partial = partial(of: pitch, harmonic: harmonic) else { return Growth(before: 0, increase: 0) }
            return samples.withUnsafeBufferPointer { signal in
                let before = (partial.amplitude(signal, centeredAt: (frame - 7) * frameSamples)
                              + partial.amplitude(signal, centeredAt: (frame - 5) * frameSamples)) / 2
                let after = (partial.amplitude(signal, centeredAt: (frame + 2) * frameSamples)
                             + partial.amplitude(signal, centeredAt: (frame + 4) * frameSamples)) / 2
                return Growth(before: before, increase: after - before)
            }
        }

        struct Stroke {
            var step = 0
            var before: Float = 0
            var rise: Float = 0
            var contrast: Float = 0
            var nearbyContrast: Float = 0
        }

        // The energy already in a ringing string does not indicate key speed.
        // Measure the new energy in its first four partials around the attack.
        mutating func stroke(_ note: Note) -> Stroke {
            let pitch = note.pitch - 21
            let center = Int(((Double(note.start) + note.attackOffset) * Double(frameSamples)).rounded())
            let hop = frameSamples / stepsPerFrame
            let positions = -8...15
            let start = positions.lowerBound - 5
            let count = positions.count + 10
            var before = [Float](repeating: 0, count: positions.count)
            var rise = before
            for (index, weight) in Self.partialWeights.enumerated() {
                guard let partial = partial(of: pitch, harmonic: index + 1) else { break }
                let amplitudes = samples.withUnsafeBufferPointer { signal in
                    (0..<count).map { partial.amplitude(signal, centeredAt: center + (start + $0) * hop) }
                }
                for i in before.indices {
                    before[i] += weight * amplitudes[i]
                    rise[i] += weight * max(0, amplitudes[i + 10] - amplitudes[i])
                }
            }
            var best = Stroke()
            var bestScore: Float = 0
            for (i, step) in positions.enumerated() {
                let contrast = rise[i] / (0.015 + 0.55 * before[i])
                if abs(step) <= 3 { best.nearbyContrast = max(best.nearbyContrast, contrast) }
                let distance = Float(step) / 9
                let score = contrast * exp(-0.5 * distance * distance)
                if score > bestScore {
                    bestScore = score
                    best.step = step
                    best.before = before[i]
                    best.rise = rise[i]
                    best.contrast = contrast
                }
            }
            return best
        }

        // After removing a phantom repeat, look for a sustained release
        // in the recording before inheriting its entire estimated tail.
        mutating func release(of note: Note, through limit: Int) -> Int {
            let first = max(note.start + 4, note.end - 3)
            let last = min(limit + 4, samples.count / frameSamples)
            guard last - first >= 6 else { return note.end }
            var levels = [Float](repeating: 0, count: last - first + 1)
            for (index, weight) in Self.partialWeights.enumerated() {
                guard let partial = partial(of: note.pitch - 21, harmonic: index + 1) else { break }
                samples.withUnsafeBufferPointer { audio in
                    for i in levels.indices {
                        levels[i] += weight * partial.amplitude(audio, centeredAt: (first + i) * frameSamples)
                    }
                }
            }
            for i in 2..<(levels.count - 4) {
                let before = (levels[i - 2] + levels[i - 1]) / 2
                let after = max(levels[i + 2], levels[i + 3], levels[i + 4])
                if before > 0.025, after < before * 0.62 {
                    return min(limit, first + i)
                }
            }
            return min(limit, note.end + 7)
        }
    }

    // Onset peaks start notes and sustained note activations define their
    // lengths. Recover soft attacks from rising energy and stable residuals.
    static func decode(frames: [Float], onsets: [Float], samples: [Float]) throws -> [Note] {
        let frameCount = frames.count / pitches
        var remaining = frames
        var notes: [Note] = []
        var laterOnsets = [Int](repeating: frameCount, count: pitches)
        let frameThreshold: Float = 0.30
        var spectrum = AttackSpectrum(samples: samples)

        func rise(at index: Int) -> Float {
            guard index >= 2 * pitches else { return 0 }
            return max(0, frames[index] - max(frames[index - pitches], frames[index - 2 * pitches]))
        }
        var maxRise: Float = 0
        for frame in 2..<max(2, frameCount) {
            if frame.isMultiple(of: 256) { try Task.checkCancellation() }
            for pitch in 0..<pitches { maxRise = max(maxRise, rise(at: frame * pitches + pitch)) }
        }
        let riseScale = maxRise > 0 ? (onsets.max() ?? 0) / maxRise : 0
        func onset(_ frame: Int, _ pitch: Int) -> Float {
            guard (0..<frameCount).contains(frame) else { return 0 }
            let i = frame * pitches + pitch
            return max(onsets[i], riseScale * rise(at: i))
        }
        func isPrimaryAttack(_ frame: Int, _ pitch: Int) -> Bool {
            let peak = onset(frame, pitch)
            return peak >= 0.50 && peak > onset(frame - 1, pitch) && peak >= onset(frame + 1, pitch)
        }
        func lowerAttackExplainsPartials(at frame: Int, pitch: Int) -> Bool {
            // Octaves and other low harmonics can satisfy several partial
            // checks at once when the actual strike is on a lower key.
            for interval in [12, 19, 24] where pitch >= interval {
                let lower = pitch - interval
                for time in max(0, frame - 2)...min(frameCount - 1, frame + 2) {
                    let index = time * pitches + lower
                    if onsets[index] >= 0.55, frames[index] >= 0.34,
                       spectrum.growth(of: lower, harmonic: 1, at: time).rises(by: 0.55, atLeast: 0.003) {
                        return true
                    }
                }
            }
            return false
        }
        func endOfNote(at start: Int, pitch: Int, before limit: Int, threshold: Float = 0.30,
                       gap: Int = 11) -> Int {
            var lastActive = start - 1
            for frame in start..<limit {
                let activation = remaining[frame * pitches + pitch]
                if activation < 0 { break } // Already assigned to a separate note.
                if activation >= threshold {
                    lastActive = frame
                } else if frame - lastActive >= gap {
                    break
                }
            }
            return lastActive + 1
        }
        func strength(_ start: Int, _ end: Int, _ pitch: Int) -> Float {
            var sum: Float = 0
            for frame in start..<end { sum += frames[frame * pitches + pitch] }
            return sum / Float(end - start)
        }
        func suppressNeighbours(_ note: Note) {
            let pitch = note.pitch - 21
            for frame in note.start..<note.end {
                let row = frame * pitches
                if pitch > 0, remaining[row + pitch - 1] > 0 { remaining[row + pitch - 1] = 0 }
                if pitch < pitches - 1, remaining[row + pitch + 1] > 0 { remaining[row + pitch + 1] = 0 }
            }
        }

        for frame in (0..<frameCount).reversed() {
            if frame.isMultiple(of: 256) { try Task.checkCancellation() }
            for pitch in 0..<pitches {
                let index = frame * pitches + pitch
                let prediction = onsets[index]
                let primary = isPrimaryAttack(frame, pitch)
                let sounding = frame >= 9 && frames[index - 4 * pitches] > 0.38 && frames[index - 6 * pitches] > 0.38
                let modelPeak = prediction >= 0.37 && (max(0, frame - 2)...min(frameCount - 1, frame + 2)).allSatisfy {
                    let nearby = onsets[$0 * pitches + pitch]
                    return $0 < frame ? nearby < prediction : nearby <= prediction
                }
                // Keep the regular onset when there's already a confident
                // peak on this key within a few analysis frames.
                let weakRepeat = modelPeak && !primary && sounding
                    && !(max(0, frame - 4)...min(frameCount - 1, frame + 4)).contains { isPrimaryAttack($0, pitch) }
                let allowRecovery = modelPeak && (prediction >= 0.73 || weakRepeat)
                guard primary || allowRecovery else { continue }

                let endLimit = laterOnsets[pitch]
                var end = endOfNote(at: frame, pitch: pitch, before: endLimit)
                let ordinaryLength = end - frame
                let ordinaryLevel = ordinaryLength >= 4 ? strength(frame, end, pitch) : 0
                let ordinaryNote = primary && ordinaryLevel >= frameThreshold && (ordinaryLength >= 11
                    || ordinaryLength >= 6 && ordinaryLevel >= 0.60 || prediction >= 0.72 && ordinaryLevel >= 0.46)
                guard ordinaryNote || allowRecovery else { continue }

                // A higher key can excite the third partial of a ringing
                // string. Check for that strike before using the partial as
                // evidence that the lower key was struck again.
                let checkRepeat = primary && sounding && pitch >= 24 && prediction < 0.90
                if checkRepeat || !ordinaryNote {
                    let fundamental = spectrum.growth(of: pitch, harmonic: 1, at: frame)
                    let octave = spectrum.growth(of: pitch, harmonic: 2, at: frame)
                    if checkRepeat, fundamental.before > 0.0052,
                       !fundamental.rises(by: 0.10, atLeast: 0.0016), !octave.rises(by: 0.12, atLeast: 0.0016) {
                        let upper = pitch + 19
                        let nearby = max(0, frame - 3)...min(frameCount - 1, frame + 3)
                        let separateStrike = upper < pitches && nearby.contains { onsets[$0 * pitches + upper] >= 0.62 }
                        guard !separateStrike,
                              spectrum.growth(of: pitch, harmonic: 3, at: frame).rises(by: 0.45, atLeast: 0.005) else { continue }
                    }
                    if !ordinaryNote {
                        guard fundamental.rises(by: 0.55, atLeast: 0.003),
                              fundamental.increase >= octave.increase * 0.06,
                              octave.rises(by: 0.45, atLeast: 0.0016)
                               || spectrum.growth(of: pitch, harmonic: 3, at: frame).rises(by: 0.55, atLeast: 0.002),
                              !lowerAttackExplainsPartials(at: frame, pitch: pitch) else { continue }
                        if prediction >= 0.73 {
                            end = endOfNote(at: frame, pitch: pitch, before: endLimit, threshold: 0.23, gap: 7)
                        }
                        guard end - frame >= (prediction >= 0.73 ? 6 : 7) else { continue }
                    }
                }
                let amplitude = ordinaryNote ? ordinaryLevel : strength(frame, end, pitch)
                guard amplitude >= 0.275 else { continue }
                laterOnsets[pitch] = frame
                for time in frame..<end { remaining[time * pitches + pitch] = -1 }
                notes.append(Note(start: frame, end: end, pitch: pitch + 21, strength: amplitude))
            }
        }

        // Suppress adjacent residuals after processing onsets so simultaneous
        // attacks on neighbouring keys can still be transcribed as a chord.
        for note in notes { suppressNeighbours(note) }
        for pitch in 0..<pitches {
            try Task.checkCancellation()
            var start = 0
            while start < frameCount {
                if remaining[start * pitches + pitch] < frameThreshold {
                    start += 1
                    continue
                }
                let end = endOfNote(at: start, pitch: pitch, before: frameCount)
                if end - start >= 11,
                   (start..<end).contains(where: { remaining[$0 * pitches + pitch] >= 0.45 }) {
                    let note = Note(start: start, end: end, pitch: pitch + 21, strength: strength(start, end, pitch))
                    suppressNeighbours(note)
                    notes.append(note)
                }
                start = end
            }
        }

        // A brief, weak octave that begins with a much longer confirmed
        // fundamental can be the upper partial of that stroke.
        notes.removeAll { note in
            let pitch = note.pitch - 21
            let lower = pitch - 12
            let length = note.end - note.start
            let tail = note.end + length - 1
            guard lower >= 0, length <= 16, note.strength < 0.42, tail < frameCount,
                  onsets[note.start * pitches + pitch] < 0.65,
                  remaining[(note.end - 1) * pitches + lower] < 0,
                  remaining[tail * pitches + lower] < 0 else { return false }
            let nearAttack = max(0, note.start - 1)...min(frameCount - 1, note.start + 1)
            return nearAttack.contains { frame in
                let index = frame * pitches + lower
                return onsets[index] >= 0.86 && remaining[index] < 0
            }
        }
        return notes
    }

    private static let stepsPerFrame = 4

    // Measure new spectral energy every 2.9 ms. Square-root compression
    // lets quiet upper partials contribute even under a sustained bass note.
    static func spectralFlux(_ samples: [Float]) throws -> [Float] {
        let order: vDSP_Length = 9
        let size = 1 << order
        let hop = frameSamples / stepsPerFrame
        guard samples.count >= size,
              let setup = vDSP_create_fftsetup(order, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        let window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(size - 1))) }
        var real = [Float](repeating: 0, count: size)
        var imaginary = real
        var previous = [Float](repeating: 0, count: 145)
        var older = previous
        var flux = [Float](repeating: 0, count: samples.count / hop + 1)
        try samples.withUnsafeBufferPointer { audio in
            for start in stride(from: 0, through: samples.count - size, by: hop) {
                if start.isMultiple(of: hop * 256) { try Task.checkCancellation() }
                vDSP_vmul(audio.baseAddress! + start, 1, window, 1, &real, 1, vDSP_Length(size))
                vDSP_vclr(&imaginary, 1, vDSP_Length(size))
                real.withUnsafeMutableBufferPointer { re in
                    imaginary.withUnsafeMutableBufferPointer { im in
                        var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                        vDSP_fft_zip(setup, &split, 1, order, FFTDirection(FFT_FORWARD))
                    }
                }
                var increase: Float = 0
                for bin in 2..<older.count {
                    let power = real[bin] * real[bin] + imaginary[bin] * imaginary[bin]
                    let magnitude = power.squareRoot().squareRoot()
                    increase += max(0, magnitude - older[bin])
                    older[bin] = magnitude
                }
                swap(&previous, &older)
                if start >= 2 * hop {
                    // The difference spans two hops. Timestamp its midpoint.
                    flux[(start + size / 2) / hop - 1] = increase
                }
            }
        }
        return flux
    }

    // Follow individual transients within about 15 ms of the model's peak.
    // The distance penalty keeps the two sides of a rolled chord distinct.
    private static func alignAttack(_ position: Double, flux: [Float]) -> (offset: Double, contrast: Float) {
        let step = position * Double(stepsPerFrame)
        let center = Int(step.rounded())
        guard center >= 15, center + 15 < flux.count else { return (0, 0) }
        var best = center
        var bestScore: Float = 0
        for candidate in (center - 5)...(center + 5) {
            let distance = Float(Double(candidate) - step) / 5.5
            let score = flux[candidate] * (1 - 0.38 * distance * distance)
            if score > bestScore {
                bestScore = score
                best = candidate
            }
        }
        let average = flux[(best - 10)...(best + 10)].reduce(0, +) / 21
        guard average > 0 else { return (0, 0) }
        let contrast = flux[best] / average
        let weight = min(0.9, max(0, (contrast - 1.35) * 0.95))
        return ((Double(best) - step) * Double(weight) / Double(stepsPerFrame), contrast)
    }

    // Two model peaks sometimes bracket one slow rise through the activation
    // threshold. The reverse decoder can assign the note to the later peak.
    private static func leadingAttack(_ note: Note, after previousEnd: Int, frames: [Float],
                                      onsets: [Float], flux: [Float]) -> Int {
        let start = note.start
        let pitch = note.pitch - 21
        let current = start * pitches + pitch
        guard start >= 10, onsets[current] < 0.72 else { return start }
        for frame in (start - 8)...(start - 4) where frame > previousEnd {
            let i = frame * pitches + pitch
            guard onsets[i] > max(0.8, onsets[current] + 0.17),
                  onsets[i] > onsets[i - pitches], onsets[i] >= onsets[i + pitches],
                  frames[i - 2 * pitches] < 0.28, frames[i] >= 0.2, frames[i] < frames[current],
                  (frame..<start).allSatisfy({ frames[$0 * pitches + pitch] > 0.18 }),
                  alignAttack(Double(frame), flux: flux).contrast > 1.55 else { continue }
            return frame
        }
        return start
    }

    static func refineTiming(_ notes: [Note], frames: [Float], onsets: [Float], flux: [Float] = []) throws -> [Note] {
        let frameCount = frames.count / pitches
        var result: [Note] = []
        var lastByPitch = [Int?](repeating: nil, count: pitches)
        for (index, original) in notes.sorted(by: { $0.start < $1.start }).enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            var note = original
            let pitch = note.pitch - 21
            let previousEnd = lastByPitch[pitch].map { result[$0].end } ?? -1
            note.start = leadingAttack(note, after: previousEnd, frames: frames, onsets: onsets, flux: flux)
            var offset = 0.0
            if note.start > 0, note.start + 1 < frameCount {
                let i = note.start * pitches + pitch
                let left = onsets[i - pitches]
                let center = onsets[i]
                let right = onsets[i + pitches]
                let curvature = 2 * center - left - right
                // Interpolate a confirmed peak without moving inferred attacks
                // toward an unrelated local maximum.
                if center >= 0.45, center >= max(left, right), curvature > 0.05 {
                    offset = Double((right - left) / (2 * curvature))
                }
            }

            let attack = alignAttack(Double(note.start) + offset, flux: flux)
            offset += attack.offset
            var end = note.end
            let length = note.end - note.start
            if length >= 9 {
                // Keep the main decay. Only trim the weak tail of an already
                // confirmed note, bounded by both duration and elapsed time.
                let peak = (note.start..<note.end).reduce(Float(0)) { peak, frame in
                    max(peak, frames[frame * pitches + pitch])
                }
                let floor = max(0.35, 0.48 * peak)
                let tailStart = max(note.end - 12, note.start + 2 * length / 3)
                let lastFrame = min(note.end, frameCount - 1)
                if let active = (tailStart...lastFrame).last(where: { frames[$0 * pitches + pitch] >= floor }),
                   note.end - active >= 3 {
                    end = active + 1
                }
            }
            // A ringing string can trigger a second, weaker model peak.
            // Keep genuine repeats if the key dipped or the audio re-attacked.
            if let last = lastByPitch[pitch], attack.contrast > 0, attack.contrast < 1.68 {
                let previous = result[last]
                let gap = note.start - previous.start
                let confidence = onsets[note.start * pitches + pitch]
                if (4...11).contains(gap), note.start - previous.end <= 2,
                   confidence < 0.66, onsets[previous.start * pitches + pitch] > confidence + 0.12,
                   ((previous.start + 2)..<note.start).allSatisfy({ frames[$0 * pitches + pitch] > 0.34 }) {
                    result[last].end = end
                    continue
                }
            }
            lastByPitch[pitch] = result.count
            note.end = end
            note.attackOffset = offset
            result.append(note)
        }
        result.sort { $0.start < $1.start }
        try refineArticulation(&result, frames: frames)
        return result
    }

    private static func refineArticulation(_ notes: inout [Note], frames: [Float]) throws {
        // When a fast line changes key, let a fading note overlap the new
        // attack briefly. Preserve held voices and longer pedal tails.
        for index in notes.indices {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let note = notes[index]
            let length = note.end - note.start
            guard (8...41).contains(length) else { continue }
            for nextIndex in (index + 1)..<notes.count {
                let next = notes[nextIndex]
                let interval = next.start - note.start
                let overlap = note.end - next.start
                if interval > 17 || overlap < 2 { break }
                guard interval >= 4, (1...5).contains(abs(next.pitch - note.pitch)) else { continue }
                guard overlap <= 18 else { break }
                let pitch = note.pitch - 21
                let peak = (note.start..<next.start).reduce(Float(0)) { max($0, frames[$1 * pitches + pitch]) }
                let tail = (next.start..<note.end).reduce(Float(0)) { $0 + frames[$1 * pitches + pitch] }
                if peak > 0.42, tail / Float(overlap) < peak * 0.76 {
                    let trim = min(7, length * 3 / 8, overlap - 1)
                    notes[index].end -= trim
                }
                break
            }
        }
    }

    static func refineStrokes(_ notes: [Note], onsets: [Float], samples: [Float]) throws -> [Note] {
        var spectrum = AttackSpectrum(samples: samples, windowSize: 1_024)
        var strokes: [(note: Note, attack: AttackSpectrum.Stroke)] = []
        var lastByPitch = [Int?](repeating: nil, count: pitches)
        let frameSeconds = Double(frameSamples) / rate

        for (index, original) in notes.enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            var note = original
            let pitch = note.pitch - 21
            let attack = spectrum.stroke(note)
            let confidence = onsets[note.start * pitches + pitch]
            let last = lastByPitch[pitch]
            let previous = last.map { strokes[$0] }
            let position = Double(note.start) + note.attackOffset
            let interval = previous.map { position - Double($0.note.start) - $0.note.attackOffset } ?? .infinity
            let isQuickRepeat = interval >= 3 && interval * frameSeconds <= 0.205

            if let last, let previous, isQuickRepeat,
               position - Double(previous.note.end) < 2.5, confidence < 0.65,
               attack.contrast < 0.42, attack.before > 0.035,
               attack.rise < max(0.012, previous.attack.rise * 0.40),
               attack.nearbyContrast < 0.20 {
                strokes[last].note.end = spectrum.release(of: previous.note, through: max(previous.note.end, note.end))
                continue
            }

            let delayedRise = (7...14).contains(attack.step) && attack.contrast >= 1.6
                && attack.nearbyContrast < 0.40 && attack.contrast > 2.2 * attack.nearbyContrast && confidence < 0.68
                && attack.before < 0.028
            if delayedRise {
                // A weak early model peak can precede the actual arrival of
                // this pitch in a chord. Follow its own partials in that case.
                note.attackOffset += min(0.036 / frameSeconds, Double(attack.step) * 0.88 / Double(stepsPerFrame))
            } else if isQuickRepeat, abs(attack.step) <= 5, attack.contrast >= 0.85 {
                note.attackOffset += 0.45 * (Double(attack.step) / Double(stepsPerFrame) - 0.25)
            }

            if let last, let previous, isQuickRepeat, attack.contrast >= 0.8,
               attack.before < previous.attack.rise * 0.6 {
                let nextStart = Double(note.start) + note.attackOffset
                let previousStart = Double(previous.note.start) + previous.note.attackOffset
                let release = nextStart - min(0.020 / frameSeconds, (nextStart - previousStart) * 0.16)
                if release < Double(previous.note.end), release - previousStart >= 2.5 {
                    strokes[last].note.releaseOffset = release - Double(previous.note.end)
                }
            }

            var measured = attack
            if !delayedRise, abs(attack.step) > 6 {
                measured.rise = 0  // Another nearby transient may belong to a different stroke.
            }
            lastByPitch[pitch] = strokes.count
            strokes.append((note, measured))
        }

        // Estimate accents relative to nearby notes in the same register.
        return try strokes.enumerated().map { index, stroke in
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            var note = stroke.note
            guard stroke.attack.rise >= 0.008, stroke.attack.contrast >= 0.55 else { return note }
            let neighbors = strokes[max(0, index - 24)...min(strokes.count - 1, index + 24)]
            let levels = neighbors.compactMap { neighbor -> Float? in
                guard abs(neighbor.note.start - note.start) <= 100, abs(neighbor.note.pitch - note.pitch) <= 14,
                      neighbor.attack.rise >= 0.008, neighbor.attack.contrast >= 0.55 else { return nil }
                return neighbor.attack.rise
            }.sorted()
            guard levels.count >= 4 else { return note }
            let ratio = (stroke.attack.rise + 0.01) / (levels[levels.count / 2] + 0.01)
            let adjustment = min(0.17, max(-0.14, 0.085 * log2f(ratio)))
            note.strength = min(1, max(1 / 127, note.strength + adjustment))
            return note
        }
    }

    static func encode(_ notes: [Note], duration: Double) throws -> Data {
        func check(_ status: OSStatus) throws {
            guard status == noErr else { throw Failure.midi }
        }
        var sequence: MusicSequence?
        try check(NewMusicSequence(&sequence))
        guard let sequence else { throw Failure.midi }
        defer { DisposeMusicSequence(sequence) }
        var track: MusicTrack?
        try check(MusicSequenceNewTrack(sequence, &track))
        guard let track else { throw Failure.midi }
        var tempo: MusicTrack?
        try check(MusicSequenceGetTempoTrack(sequence, &tempo))
        guard let tempo else { throw Failure.midi }
        // Quantize absolute event times before writing the MIDI. A power of
        // two keeps beat timestamps and note lengths exact in Core Audio.
        let ticksPerBeat: Int16 = 1_024
        let beatsPerSecond = 2.0
        let ticksPerSecond = Double(ticksPerBeat) * beatsPerSecond
        try check(MusicTrackNewExtendedTempoEvent(tempo, 0, 60 * beatsPerSecond))
        func tick(_ frame: Int, offset: Double = 0) -> Int {
            Int(((Double(frame) + offset) * Double(frameSamples) * ticksPerSecond / rate).rounded())
        }
        let lastTick = Int((duration * ticksPerSecond).rounded(.down))
        let ordered = notes.sorted { ($0.pitch, $0.start) < ($1.pitch, $1.start) }
        for (index, note) in ordered.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let start = tick(note.start, offset: note.attackOffset)
            var end = min(lastTick, tick(note.end, offset: note.releaseOffset))
            if index + 1 < ordered.count, ordered[index + 1].pitch == note.pitch {
                // Give consecutive strokes on the same key distinct MIDI
                // ticks so note-off sorts before the next note-on.
                let next = ordered[index + 1]
                end = min(end, tick(next.start, offset: next.attackOffset) - 1)
            }
            guard end > start else { continue }
            let velocity = UInt8(min(127, max(1, (note.strength * 127).rounded())))
            var message = MIDINoteMessage(channel: 0, note: UInt8(note.pitch), velocity: velocity,
                                          releaseVelocity: 64, duration: Float(end - start) / Float(ticksPerBeat))
            try check(MusicTrackNewMIDINoteEvent(track, Double(start) / Double(ticksPerBeat), &message))
        }
        var data: Unmanaged<CFData>?
        try check(MusicSequenceFileCreateData(sequence, .midiType, [], ticksPerBeat, &data))
        guard let data else { throw Failure.midi }
        return data.takeRetainedValue() as Data
    }
}
