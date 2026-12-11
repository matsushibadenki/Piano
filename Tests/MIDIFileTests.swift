import XCTest

final class MIDIFileTests: XCTestCase {
    func testFileNoteGateKeepsOverlappingNotesHeldUntilTheirLastRelease() {
        var notes = MIDIFile.NoteGate()
        XCTAssertTrue(notes.passes(.press(channel: 0, note: 60, velocity: 75)))
        XCTAssertTrue(notes.passes(.press(channel: 0, note: 60, velocity: 95)))
        XCTAssertTrue(notes.passes(.press(channel: 1, note: 60, velocity: 80)))
        XCTAssertTrue(notes.passes(.release(channel: 1, note: 60)))
        XCTAssertFalse(notes.passes(.release(channel: 0, note: 60)))
        XCTAssertTrue(notes.passes(.damper(54)))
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
        guard case .press(channel: 0, note: 60, velocity: 100) = midi.events.first?.message,
              case .damper(63) = midi.events.dropFirst().first?.message,
              case .release(channel: 0, note: 60, velocity: 38) = midi.events.last?.message else {
            return XCTFail("Unexpected note or pedal messages")
        }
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
        XCTAssertEqual(midi.pedals(before: 1), MIDIFile.Pedals(damper: 63, soft: false))
        XCTAssertEqual(midi.pedals(before: 1.25), MIDIFile.Pedals(damper: 63, soft: true))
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
        func prepare(_ file: MIDIFile, _ time: TimeInterval) async -> Set<Int>? {
            preparations.append(time)
            var state = MIDIFile.Resonance()
            for event in file.playback[..<file.playbackIndex(at: time)] { state.apply(event) }
            return state.pressed
        }
        func waitForPreparation(_ count: Int) async {
            for _ in 0..<100 where preparations.count < count { await Task.yield() }
        }

        performance.receive(.damper(24), from: 7, send: send)
        performance.receive(.press(channel: 0, note: 72, velocity: 80), from: 7, send: send)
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
        func prepare(_ file: MIDIFile, _ time: TimeInterval) async -> Set<Int>? {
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
