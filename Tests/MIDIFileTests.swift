import XCTest

final class MIDIFileTests: XCTestCase {
    func testAcousticRepeatKeepsAttackIntervalsAndUsesReleaseAndVelocityEvidence() throws {
        typealias Note = BasicPitchTranscription.Note
        let starts = [12, 25, 41, 57]
        let amplitudes = [0.13, 0.055, 0.17, 0.11]
        var samples = [Float](repeating: 0, count: 72 * 256)
        var onsets = [Float](repeating: 0, count: 72 * 88)
        var notes: [Note] = []
        for (index, start) in starts.enumerated() {
            onsets[start * 88 + 48] = 0.9
            notes.append(Note(start: start, end: index + 1 < starts.count ? starts[index + 1] : 68,
                              pitch: 69, strength: 0.6))
            for sample in 0..<1_850 {
                let time = Double(sample) / 22_050
                let phase = 2 * Double.pi * 440 * time
                let envelope = min(1, time / 0.006) * exp(-time * 14)
                samples[start * 256 + sample] = Float(amplitudes[index] * envelope * (sin(phase) + 0.5 * sin(2 * phase)))
            }
        }
        let result = try BasicPitchTranscription.refineStrokes(notes, onsets: onsets, samples: samples)
        XCTAssertEqual(result.map(\.start), starts)
        XCTAssertTrue(result.allSatisfy { abs($0.attackOffset) < 0.7 })
        let data = try BasicPitchTranscription.encode(result, duration: 1)
        let midi = try MIDIFile(name: "Uneven repeats", data: data)
        let presses = midi.events.filter { if case .press = $0.message { return true }; return false }
        let releases = midi.events.filter { if case .release = $0.message { return true }; return false }
        XCTAssertEqual(presses.count, 4)
        XCTAssertEqual(releases.count, 4)
        XCTAssertGreaterThan(try XCTUnwrap(presses.dropFirst().first).time - XCTUnwrap(releases.first).time, 0.010)
        XCTAssertGreaterThan(result[2].strength, result[1].strength + 0.07)
    }

    func testFastRepeatsNeedANewAttackOrADipBetweenStrokes() throws {
        typealias Note = BasicPitchTranscription.Note
        let notes = [Note(start: 12, end: 18, pitch: 66, strength: 0.8),
                     Note(start: 18, end: 30, pitch: 66, strength: 0.6)]
        var frames = [Float](repeating: 0.60, count: 40 * 88)
        var onsets = [Float](repeating: 0, count: frames.count)
        onsets[12 * 88 + 45] = 0.89
        onsets[18 * 88 + 45] = 0.47
        var flux = [Float](repeating: 1, count: 40 * 4)
        func refine() throws -> [Note] {
            try BasicPitchTranscription.refineTiming(notes, frames: frames, onsets: onsets, flux: flux)
        }
        let continuous = try refine()
        XCTAssertEqual(continuous.map(\.start), [12])
        XCTAssertEqual(continuous.first?.end, 30)

        flux[18 * 4 + 2] = 12
        let repeated = try refine()
        XCTAssertEqual(repeated.map(\.start), [12, 18])
        XCTAssertEqual(repeated.last?.attackOffset ?? 0, 0.45, accuracy: 0.001)

        flux[18 * 4 + 2] = 1
        frames[16 * 88 + 45] = 0.15
        XCTAssertEqual(try refine().map(\.start), [12, 18])
    }

    func testFastRunShortensOnlyTheFadingVoice() throws {
        typealias Note = BasicPitchTranscription.Note
        let notes = [Note(start: 10, end: 25, pitch: 61, strength: 0.7),
                     Note(start: 10, end: 25, pitch: 59, strength: 0.8),
                     Note(start: 17, end: 30, pitch: 63, strength: 0.7)]
        var frames = [Float](repeating: 0.8, count: 40 * 88)
        for frame in 17..<25 { frames[frame * 88 + 40] = 0.5 }
        let onsets = [Float](repeating: 0, count: frames.count)
        let result = try BasicPitchTranscription.refineTiming(notes, frames: frames, onsets: onsets)
        let ends = Dictionary(uniqueKeysWithValues: result.map { ($0.pitch, $0.end) })
        XCTAssertEqual(ends, [61: 20, 59: 25, 63: 30])
    }

    func testLeadingTransientRestoresTheStartOfARisingNote() throws {
        let note = BasicPitchTranscription.Note(start: 24, end: 40, pitch: 69, strength: 0.6)
        var frames = [Float](repeating: 0, count: 48 * 88)
        var onsets = frames
        for frame in 19..<40 { frames[frame * 88 + 48] = min(0.7, 0.25 + Float(frame - 19) * 0.06) }
        onsets[19 * 88 + 48] = 0.86
        onsets[24 * 88 + 48] = 0.54
        var samples = [Float](repeating: 0, count: 48 * 256)
        samples[19 * 256] = 0.8
        let flux = try BasicPitchTranscription.spectralFlux(samples)
        let result = try BasicPitchTranscription.refineTiming([note], frames: frames, onsets: onsets, flux: flux)
        XCTAssertEqual(result.first?.start, 19)
    }

    func testTranscriptionUsesWaveformToDistinguishRepeatsAndRecoverShortStrokes() throws {
        let frameCount = 140
        let hop = 256
        let rate = 22_050.0
        let pitchCount = 88
        var samples = [Float](repeating: 0, count: frameCount * hop)
        var frames = [Float](repeating: 0, count: frameCount * pitchCount)
        var onsets = frames

        func index(_ frame: Int, _ note: Int) -> Int { frame * pitchCount + note - 21 }
        func strike(_ note: Int, at frame: Int, samples duration: Int, level: Double, octave: Double) {
            let start = frame * hop
            let frequency = 440 * pow(2, Double(note - 69) / 12)
            for sample in 0..<duration {
                let elapsed = Double(sample) / rate
                let phase = 2 * Double.pi * frequency * elapsed
                let envelope = min(1, elapsed / 0.004) * exp(-elapsed * 3)
                samples[start + sample] += Float(level * envelope * (sin(phase) + octave * sin(2 * phase)))
            }
        }
        strike(59, at: 20, samples: 18_000, level: 0.06, octave: 0.36)
        strike(78, at: 53, samples: 4_000, level: 0.10, octave: 0)
        strike(59, at: 76, samples: 9_000, level: 0.12, octave: 0.45)
        strike(64, at: 114, samples: 2_100, level: 0.12, octave: 0.45)

        for frame in 20..<102 { frames[index(frame, 59)] = 0.64 }
        for frame in 53..<68 { frames[index(frame, 78)] = 0.62 }
        for frame in 114..<121 { frames[index(frame, 64)] = 0.29 }
        onsets[index(20, 59)] = 0.95
        onsets[index(53, 59)] = 0.70
        onsets[index(53, 78)] = 0.93
        onsets[index(76, 59)] = 0.42
        onsets[index(114, 64)] = 0.83

        let notes = try BasicPitchTranscription.decode(frames: frames, onsets: onsets, samples: samples)
        let ordered = notes.sorted { $0.start < $1.start }
        XCTAssertEqual(ordered.map(\.start), [20, 53, 76, 114])
        XCTAssertEqual(ordered.map(\.pitch), [59, 78, 59, 64])
    }

    func testDenseTranscriptionKeepsAbsoluteTimingThroughTheLastNote() throws {
        let frameDuration = 256.0 / 22_050
        let notes = (0..<4_000).map { index in
            BasicPitchTranscription.Note(start: index * 10, end: index * 10 + 12, pitch: 60, strength: 0.8)
        }
        let data = try BasicPitchTranscription.encode(notes, duration: 480)
        let file = try MIDIFile(name: "Long transcription", data: data)
        let expectedCount = notes.count * 2
        XCTAssertEqual(file.events.count, expectedCount)
        guard file.events.count == expectedCount else { return }
        let tickDuration = 1.0 / 2_048
        for (index, note) in notes.enumerated() {
            let press = file.events[2 * index]
            let release = file.events[2 * index + 1]
            let expectedStart = Double(note.start) * frameDuration
            let expectedEnd = index == notes.count - 1 ? Double(note.end) * frameDuration
                : Double(notes[index + 1].start) * frameDuration - tickDuration
            XCTAssertEqual(press.time, expectedStart, accuracy: TimeInterval(tickDuration))
            XCTAssertEqual(release.time, expectedEnd, accuracy: TimeInterval(tickDuration))
            guard case .press(_, 60, _) = press.message, case .release(_, 60, _) = release.message else {
                return XCTFail("Incorrect note event order at stroke \(index)")
            }
        }
    }

    func testTranscriptionRefinesAttackAndTailWithoutSnappingToABeat() throws {
        let pitchCount = 88
        let pitch = 64
        let frameDuration = 256.0 / 22_050
        var frames = [Float](repeating: 0, count: 60 * pitchCount)
        var onsets = frames
        func index(_ frame: Int) -> Int { frame * pitchCount + pitch - 21 }
        for frame in 12..<43 { frames[index(frame)] = 0.78 }
        for frame in 43..<49 { frames[index(frame)] = 0.32 }
        onsets[index(11)] = 0.50
        onsets[index(12)] = 0.90
        onsets[index(13)] = 0.80
        let note = BasicPitchTranscription.Note(start: 12, end: 49, pitch: pitch, strength: 0.7)

        let refined = try BasicPitchTranscription.refineTiming([note], frames: frames, onsets: onsets)
        let data = try BasicPitchTranscription.encode(refined, duration: 1)
        let midi = try MIDIFile(name: "Refined timing", data: data)
        XCTAssertEqual(midi.events.count, 2)
        XCTAssertEqual(try XCTUnwrap(midi.events.first).time, 12.3 * frameDuration, accuracy: 1.0 / 2_048)
        XCTAssertEqual(try XCTUnwrap(midi.events.last).time, 43 * frameDuration, accuracy: 1.0 / 2_048)
    }

    func testTrackNamesAndHandSoloPreserveSharedNotesAndPedals() throws {
        func namedTrack(_ name: String, events: [UInt8]) -> [UInt8] {
            [0, 0xFF, 0x03, UInt8(name.utf8.count)] + Array(name.utf8) + events + [0, 0xFF, 0x2F, 0]
        }
        let midi = try MIDIFile(name: "Hands", data: file(format: 1, tracks: [
            namedTrack("R.H. Piano", events: [0, 0x90, 60, 96, 0x83, 0x60, 0x80, 60, 48]),
            namedTrack("左手", events: [0x78, 0x90, 60, 80, 0x83, 0x60, 0x80, 60, 32]),
            namedTrack("Piano 3", events: [0, 0x90, 72, 75, 0x78, 0x80, 72, 0]),
            namedTrack("Pedals", events: [0, 0xB0, 64, 63, 0x84, 0x58, 0xB0, 64, 0]),
        ]))
        XCTAssertEqual(midi.tracks.map(\.name), ["R.H. Piano", "左手", "Piano 3"])
        XCTAssertEqual(midi.tracks.map(\.inferredHand), [.right, .left, .unassigned])
        XCTAssertEqual(try midi.keys(before: 0.1), [60: .right, 72: .unassigned])
        XCTAssertEqual(try midi.keys(before: 0.3), [60: [.left, .right]])
        XCTAssertEqual(try midi.keys(before: 0.55), [60: .left])
        let releases = midi.playback.filter {
            if case .noteOff(60, _) = $0.event { return true }
            return false
        }
        XCTAssertEqual(releases.count, 1)
        XCTAssertEqual(try XCTUnwrap(releases.first).time, 0.625, accuracy: 0.0001)

        let right = try midi.selectingHands(.init(playback: .right))
        XCTAssertEqual(try right.keys(before: 0.3), [60: .right])
        XCTAssertTrue(try right.keys(before: 0.55).isEmpty)
        XCTAssertEqual(right.duration, midi.duration)
        XCTAssertEqual(right.pedals(before: 0.55), midi.pedals(before: 0.55))
        let noteOns = right.playback.compactMap { event -> Int? in
            if case let .noteOn(note, _, _) = event.event { return note }
            return nil
        }
        XCTAssertEqual(noteOns, [60])

        let unnamed = try XCTUnwrap(midi.tracks.last)
        let reassigned = try midi.selectingHands(.init(assignments: [unnamed.id: .left], playback: .left))
        XCTAssertEqual(try reassigned.keys(before: 0.1), [72: .left])
        XCTAssertEqual(try reassigned.keys(before: 0.3), [60: .left])
        XCTAssertEqual(MIDIFile.Hand.inferred(from: "Left hand / Right hand"), .unassigned)
        XCTAssertEqual(MIDIFile.Hand.inferred(from: "Piano_RightHand"), .right)
    }

    @MainActor
    func testSoloSeekPreparesOnlySelectedHandAndColorsHeldKey() async throws {
        func sustainedTrack(_ name: String, note: UInt8) -> [UInt8] {
            let title = Array(name.utf8)
            return [0, 0xFF, 0x03, UInt8(title.count)] + title + [
                0x83, 0x60, 0x90, note, 90,
                0x8B, 0x20, 0x80, note, 32,
                0, 0xFF, 0x2F, 0,
            ]
        }
        let midi = try MIDIFile(name: "Solo seek", data: file(format: 1, tracks: [
            sustainedTrack("Left Hand", note: 48),
            sustainedTrack("Right Hand", note: 72),
            [0, 0xB0, 64, 64, 0x8F, 0, 0xB0, 64, 0, 0, 0xFF, 0x2F, 0],
        ]))
        let player = MIDIFilePlayer()
        let ready = expectation(description: "Continuous pedal restored after solo seek")
        let selection = MIDIFile.HandSelection(playback: .right)
        func prepare(_ arrangement: MIDIFile, _ time: TimeInterval, _: MIDIFile.Speed) async -> Set<Int>? {
            var history = MIDIFile.Resonance()
            for event in arrangement.playback[..<arrangement.playbackIndex(at: time)] { history.apply(event) }
            XCTAssertEqual(history.pressed, [72])
            XCTAssertEqual(history.damper, 64.0 / 127)
            return history.pressed
        }
        func receive(_ event: PianoMIDI) {
            if case let .damper(value) = event, value == 64.0 / 127 { ready.fulfill() }
        }
        player.seek(midi, to: 0.7, selection: selection, release: {}, prepare: prepare, receive: receive, finished: {})
        player.play(midi, selection: selection, prepare: prepare, receive: receive, finished: {})
        await fulfillment(of: [ready], timeout: 2)
        XCTAssertEqual(player.keyHands, [72: .right])
        player.stop()
        XCTAssertTrue(player.keyHands.isEmpty)
    }

    func testFileNoteGateKeepsOverlappingNotesHeldUntilTheirLastRelease() {
        var notes = MIDIFile.NoteGate()
        XCTAssertTrue(notes.passes(.press(channel: 0, note: 60, velocity: 75.0 / 127)))
        XCTAssertTrue(notes.passes(.press(channel: 0, note: 60, velocity: 95.0 / 127)))
        XCTAssertTrue(notes.passes(.press(channel: 1, note: 60, velocity: 80.0 / 127)))
        XCTAssertTrue(notes.passes(.release(channel: 1, note: 60)))
        XCTAssertFalse(notes.passes(.release(channel: 0, note: 60)))
        XCTAssertTrue(notes.passes(.damper(54.0 / 127)))
        XCTAssertTrue(notes.passes(.release(channel: 0, note: 60)))
        XCTAssertTrue(notes.passes(.panic))
    }

    func testTempoChangeAppliesToNoteDurationAndPedal() throws {
        let data = file(format: 1, tracks: [
            [0x00, 0xFF, 0x51, 0x03, 0x07, 0xA1, 0x20,  // 120 BPM
             0x83, 0x60, 0xFF, 0x51, 0x03, 0x0F, 0x42, 0x40,  // 60 BPM at beat 1
             0x00, 0xFF, 0x2F, 0x00],
            [0x00, 0x90, 60, 100,
             0x83, 0x60, 0xB0, 64, 63,
             0x83, 0x60, 0x80, 60, 38,
             0x00, 0xFF, 0x2F, 0x00]
        ])
        let midi = try MIDIFile(name: "Tempo test", data: data)
        XCTAssertEqual(midi.events.count, 3)
        for (event, expected) in zip(midi.events, [0.0, 0.5, 1.5]) {
            XCTAssertEqual(event.time, expected, accuracy: 0.0001)
        }
        guard case let .press(channel: 0, note: 60, velocity: attack) = midi.events.first?.message,
              case let .damper(damper) = midi.events.dropFirst().first?.message,
              case let .release(channel: 0, note: 60, velocity: release) = midi.events.last?.message else {
            return XCTFail("Unexpected note or pedal messages")
        }
        XCTAssertEqual(attack, 100.0 / 127)
        XCTAssertEqual(damper, 63.0 / 127)
        XCTAssertEqual(release, 38.0 / 127)
    }

    func testRejectsUnsupportedAndPercussionOnlyFiles() {
        let percussion: [UInt8] = [0, 0x99, 60, 100, 0x60, 0x89, 60, 0, 0, 0xFF, 0x2F, 0]
        XCTAssertThrowsError(try MIDIFile(name: "Percussion", data: file(format: 0, tracks: [percussion])))
        XCTAssertThrowsError(try MIDIFile(name: "Format 2", data: file(format: 2, tracks: [percussion])))
        XCTAssertThrowsError(try MIDIFile(name: "Invalid", data: Data([0x01, 0x02])))
    }

    func testSeekIndexesPedalsAndIncludesTrailingTrackTime() throws {
        let midi = try pedalSong()
        XCTAssertEqual(midi.duration, 3.0, accuracy: 0.0001)
        XCTAssertEqual(midi.pedals(before: 0), MIDIFile.Pedals())
        XCTAssertEqual(midi.pedals(before: 1), MIDIFile.Pedals(damper: 63.0 / 127, soft: false))
        XCTAssertEqual(midi.pedals(before: 1.25), MIDIFile.Pedals(damper: 63.0 / 127, soft: true))
        XCTAssertEqual(midi.pedals(before: 2), MIDIFile.Pedals())
        guard case .soft(true) = midi.events[midi.eventIndex(at: 1)].message else {
            return XCTFail("A seek must include events exactly at its destination")
        }
    }

    @MainActor
    func testPlayingSeekRestoresOnlyFileInputAndStoppedSeekWaitsForPlay() async throws {
        let midi = try pedalSong()
        let player = MIDIFilePlayer()
        var performance = PianoPerformance()
        var events: [PianoEvent] = []
        func send(_ event: PianoEvent) { events.append(event) }
        func receive(_ message: PianoMIDI) { performance.receive(message, from: 0, send: send) }
        func release() { performance.disconnect(0, send: send) }
        var preparations: [TimeInterval] = []
        func prepare(_ file: MIDIFile, _ time: TimeInterval, _: MIDIFile.Speed) async -> Set<Int>? {
            preparations.append(time)
            var state = MIDIFile.Resonance()
            for event in file.playback[..<file.playbackIndex(at: time)] { state.apply(event) }
            return state.pressed
        }
        func waitForPreparation(_ count: Int) async {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(1)
            while (preparations.count < count || player.preparing) && clock.now < deadline {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }

        performance.receive(.damper(24.0 / 127), from: 7, send: send)
        performance.receive(.press(channel: 0, note: 72, velocity: 80.0 / 127), from: 7, send: send)
        events.removeAll()
        player.seek(midi, to: 1.25, release: release, prepare: prepare, receive: receive, finished: release)
        XCTAssertTrue(events.isEmpty)
        XCTAssertTrue(preparations.isEmpty)
        XCTAssertEqual(player.position, 1.25)

        player.play(midi, prepare: prepare, receive: receive, finished: release)
        await waitForPreparation(1)
        XCTAssertEqual(player.pressed, [60])
        XCTAssertEqual(performance.damper, Float(63) / 127)
        performance.updateTouches([76], send: send)
        XCTAssertTrue(events.contains(.noteOn(76, velocity: 0.6, soft: true)))

        player.seek(midi, to: 2, release: release, prepare: prepare, receive: receive, finished: release)
        await waitForPreparation(2)
        XCTAssertTrue(player.pressed.isEmpty)
        XCTAssertEqual(performance.damper, Float(24) / 127)
        XCTAssertTrue(performance.pressed.contains(72))
        performance.updateTouches([76, 77], send: send)
        XCTAssertTrue(events.contains(.noteOn(77, velocity: 0.6, soft: false)))
        player.stop()
        release()
    }

    func testSeekSeedPreservesSostenutoCaptureAndContinuousDamper() {
        var state = MIDIFile.Resonance()
        let events: [PianoEvent] = [
            .noteOn(60, velocity: 0.8, soft: false),
            .sostenuto(true),
            .noteOff(60, velocity: 0.6),
            .damper(0.37),
            .noteOn(64, velocity: 0.6, soft: true),
            .noteOff(64),
            .noteOn(72, velocity: 0.7, soft: false),
        ]
        for (index, event) in events.enumerated() {
            state.apply(.init(time: Double(index), event: event))
        }
        XCTAssertEqual(state.pressed, [72])
        XCTAssertEqual(state.captured, [60])
        var seed: [PianoEvent] = []
        state.seed(at: 7) { seed.append($0) }
        XCTAssertEqual(seed.first, .damper(0.37))
        XCTAssertEqual(seed[2], .sostenuto(true))
        guard case let .noteOn(60, fadedVelocity, false) = seed[1],
              case .noteOn(64, _, true) = seed[3] else {
            return XCTFail("Only the sostenuto-held note should be seeded before pedal capture")
        }
        XCTAssertLessThan(fadedVelocity, 0.8)
        XCTAssertTrue(seed.contains(.noteOff(60, velocity: 0.6)))

        state.apply(.init(time: 8, event: .damper(0)))
        XCTAssertEqual(Set(state.notes.keys), [60, 72])
        state.apply(.init(time: 9, event: .sostenuto(false)))
        XCTAssertEqual(Set(state.notes.keys), [72])
    }

    @MainActor
    func testRepeatedSeekDiscardsAnOlderPreparationThatFinishesLate() async throws {
        let midi = try pedalSong()
        let player = MIDIFilePlayer()
        let firstStarted = expectation(description: "First preparation started")
        let secondStarted = expectation(description: "Second preparation started")
        let ready = expectation(description: "Latest seek applied")
        var pending: [TimeInterval: CheckedContinuation<Set<Int>?, Never>] = [:]
        func prepare(_ file: MIDIFile, _ time: TimeInterval, _: MIDIFile.Speed) async -> Set<Int>? {
            await withCheckedContinuation { continuation in
                pending[time] = continuation
                if time == 0 { firstStarted.fulfill() } else { secondStarted.fulfill() }
            }
        }
        func receive(_ event: PianoMIDI) {
            if case .soft(true) = event { ready.fulfill() }
        }

        player.play(midi, prepare: prepare, receive: receive, finished: {})
        await fulfillment(of: [firstStarted], timeout: 1)
        player.seek(midi, to: 1.25, release: {}, prepare: prepare, receive: receive, finished: {})
        await fulfillment(of: [secondStarted], timeout: 1)

        pending.removeValue(forKey: 1.25)?.resume(returning: [60])
        await fulfillment(of: [ready], timeout: 1)
        pending.removeValue(forKey: 0)?.resume(returning: [84])
        await Task.yield()
        XCTAssertEqual(player.pressed, [60])
        XCTAssertEqual(player.position, 1.25)
        XCTAssertFalse(player.preparing)
        player.stop()
    }

    func testSostenutoStateAtSeekAndPanicBoundary() throws {
        let track: [UInt8] = [0, 0x90, 60, 80, 0x83, 0x60, 0xB0, 66, 127,
                              0, 0x80, 60, 32, 0x83, 0x60, 0xB0, 123, 0, 0, 0xFF, 0x2F, 0]
        let midi = try MIDIFile(name: "Sostenuto", data: file(format: 0, tracks: [track]))
        XCTAssertFalse(midi.pedals(before: 0.5).sostenuto)
        XCTAssertTrue(midi.pedals(before: 1.0).sostenuto)
        XCTAssertFalse(midi.pedals(before: 1.1).sostenuto)
    }

    @MainActor
    func testPlaybackSpeedScalesSongPositionAndPedalTiming() async throws {
        let midi = try pedalSong()
        let player = MIDIFilePlayer()
        let clock = ContinuousClock()

        for speed in [MIDIFile.Speed.tenth, .half, .triple] {
            let pedal = expectation(description: "First pedal event at \(speed.rawValue)×")
            var startedAt: ContinuousClock.Instant?
            let offset = 0.45
            func prepare(_ file: MIDIFile, _ time: TimeInterval, _ renderSpeed: MIDIFile.Speed) async -> Set<Int>? {
                XCTAssertEqual(time, offset)
                XCTAssertEqual(renderSpeed, speed)
                return []
            }
            func receive(_ event: PianoMIDI) {
                if case .damper(0) = event, startedAt == nil {
                    startedAt = clock.now
                } else if case .damper(63.0 / 127) = event, let startedAt {
                    let elapsed = startedAt.duration(to: clock.now)
                    let expected = Duration.seconds((0.5 - offset) / speed.rawValue)
                    XCTAssertGreaterThan(elapsed, expected - .milliseconds(20))
                    XCTAssertLessThan(elapsed, expected + .milliseconds(220))
                    let time = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                    XCTAssertEqual(player.currentPosition, offset + time * speed.rawValue, accuracy: 0.03)
                    pedal.fulfill()
                }
            }
            player.seek(midi, to: offset, speed: speed, release: {}, prepare: prepare,
                        receive: receive, finished: {})
            player.play(midi, speed: speed, prepare: prepare, receive: receive, finished: {})
            await fulfillment(of: [pedal], timeout: 2)
            player.stop()
        }
    }

    private func pedalSong() throws -> MIDIFile {
        let track: [UInt8] = [
            0, 0x90, 60, 100,
            0x83, 0x60, 0xB0, 64, 63, // 0.5 seconds
            0x83, 0x60, 0xB0, 67, 127, // 1 second
            0x83, 0x60, 0xB0, 123, 0, // 1.5 seconds
            0, 0x80, 60, 0,
            0x8B, 0x20, 0xFF, 0x2F, 0 // End at 3 seconds
        ]
        return try MIDIFile(name: "Pedal test", data: file(format: 0, tracks: [track]))
    }

    private func file(format: UInt8, tracks: [[UInt8]]) -> Data {
        var data = Data([0x4D, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, format, 0, UInt8(tracks.count), 1, 0xE0])
        for track in tracks {
            data.append(contentsOf: [0x4D, 0x54, 0x72, 0x6B, 0, 0, 0, UInt8(track.count)])
            data.append(contentsOf: track)
        }
        return data
    }
}
