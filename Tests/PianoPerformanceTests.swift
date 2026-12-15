import CoreMIDI
import XCTest

final class PianoPerformanceTests: XCTestCase {
    func testOverlappingInputsReleaseOnlyAfterLastOwner() {
        var piano = PianoPerformance()
        var events: [PianoEvent] = []
        piano.updateTouches([60], send: { events.append($0) })
        let token = piano.beginAccessibleNote(60, send: { events.append($0) })
        piano.receive(.press(channel: 1, note: 60, velocity: 1.0 / 127), from: 10, send: { events.append($0) })
        piano.receive(.press(channel: 2, note: 60, velocity: 1), from: 20, send: { events.append($0) })
        piano.updateTouches([], send: { events.append($0) })
        piano.disconnect(10, send: { events.append($0) })
        piano.endAccessibleNote(60, token: token, send: { events.append($0) })
        XCTAssertEqual(piano.pressed, [60])
        XCTAssertFalse(events.contains(.noteOff(60)))
        XCTAssertTrue(events.contains(.noteOn(60, velocity: 1.0 / 127, soft: false)))

        events.removeAll()
        piano.receive(.release(channel: 2, note: 60, velocity: 32.0 / 127), from: 20, send: { events.append($0) })
        XCTAssertEqual(events, [.noteOff(60, velocity: 32.0 / 127)])
        XCTAssertTrue(piano.pressed.isEmpty)
    }

    func testDisconnectRestoresRemainingPedals() {
        var piano = PianoPerformance()
        var events: [PianoEvent] = []
        piano.pedal = 32
        piano.receive(.damper(101.0 / 127), from: 10) { events.append($0) }
        piano.receive(.damper(80.0 / 127), from: 20) { events.append($0) }
        piano.receive(.soft(true), from: 10) { events.append($0) }
        piano.updateTouches([72]) { events.append($0) }
        piano.disconnect(10) { events.append($0) }
        piano.disconnect(20) { events.append($0) }
        piano.updateTouches([72, 76]) { events.append($0) }
        XCTAssertEqual(events, [
            .damper(101.0 / 127), .damper(101.0 / 127), .softPedal(true),
            .noteOn(72, velocity: 0.6, soft: true),
            .damper(80.0 / 127), .softPedal(false), .damper(0.32),
            .noteOn(76, velocity: 0.6, soft: false)
        ])
    }

    func testUniversalPacketsPreserveVelocityAndIndependentGroupOwnership() throws {
        var piano = PianoPerformance()
        var events: [PianoEvent] = []
        let attack = try ump([0x4192_3C00, 0x8A27_0000])
        let secondGroup = try ump([0x4292_3C00, 0x8A28_0000])
        let release = try ump([0x4182_3C00, 0x3221_0000])
        let secondRelease = try ump([0x4282_3C00, 0x3222_0000])
        for message in [attack, secondGroup, release] {
            piano.receive(message, from: 1) { events.append($0) }
        }
        XCTAssertEqual(piano.pressed, [60])
        XCTAssertEqual(events, [.noteOn(60, velocity: 0x8A27 / 65535.0, soft: false),
                                .noteOn(60, velocity: 0x8A28 / 65535.0, soft: false)])
        piano.receive(secondRelease, from: 1) { events.append($0) }
        XCTAssertEqual(events.last, .noteOff(60, velocity: 0x3222 / 65535.0))
        XCTAssertTrue(piano.pressed.isEmpty)
    }

    func testUMPContinuousPedalAndExactSwitchThreshold() throws {
        var piano = PianoPerformance()
        var events: [PianoEvent] = []
        for words: [UInt32] in [[0x40B0_4000, 0x8000_0000], [0x40B0_4000, 0x8010_0000],
                                [0x40B0_4200, 0x7FFF_FFFF], [0x40B0_4200, 0x8000_0000],
                                [0x40B0_4300, 0x8000_0000]] {
            piano.receive(try ump(words), from: 1) { events.append($0) }
        }
        XCTAssertEqual(events, [.damper(0.5), .damper(0.5 + 1.0 / 4096),
                                .sostenuto(true), .softPedal(true)])
        let legacy = try ump([0x2090_3C00], protocolID: ._1_0)
        guard case .release(channel: 0, note: 60, velocity: nil) = legacy else {
            return XCTFail("A MIDI 1.0 zero-velocity note-on must release the key")
        }
    }

    private func ump(_ words: [UInt32], protocolID: MIDIProtocolID = ._2_0) throws -> PianoMIDI {
        var list = MIDIEventList()
        let capacity = MemoryLayout<MIDIEventList>.size
        let packet = MIDIEventListInit(&list, protocolID)
        _ = MIDIEventListAdd(&list, capacity, packet, 0, words.count, words)
        var parsed: PianoMIDI?
        withUnsafeMutablePointer(to: &parsed) { storage in
            MIDIEventListForEachEvent(&list, { context, _, message in
                context?.assumingMemoryBound(to: Optional<PianoMIDI>.self).pointee = PianoMIDI(ump: message)
            }, UnsafeMutableRawPointer(storage))
        }
        return try XCTUnwrap(parsed)
    }

    func testDelayedAccessibilityReleaseAfterResetDoesNotStopNewStrike() {
        var piano = PianoPerformance()
        var events: [PianoEvent] = []
        let old = piano.beginAccessibleNote(84) { events.append($0) }
        piano.resetInputs()
        let current = piano.beginAccessibleNote(84) { events.append($0) }
        events.removeAll()
        piano.endAccessibleNote(84, token: old) { events.append($0) }
        XCTAssertTrue(events.isEmpty)
        piano.endAccessibleNote(84, token: current) { events.append($0) }
        XCTAssertEqual(events, [.noteOff(84)])
    }

    func testSostenutoCombinesLocalAndMIDIInputsUntilLastRelease() throws {
        var piano = PianoPerformance()
        var events: [PianoEvent] = []
        let down = try XCTUnwrap(PianoMIDI(status: 0xB0, first: 66, second: 64))
        let up = try XCTUnwrap(PianoMIDI(status: 0xB0, first: 66, second: 63))
        piano.receive(down, from: 1) { events.append($0) }
        piano.setSostenuto(true) { events.append($0) }
        piano.receive(up, from: 1) { events.append($0) }
        piano.setSostenuto(false) { events.append($0) }
        piano.receive(.sostenuto(true, capture: false), from: 0) { events.append($0) }
        piano.disconnect(0) { events.append($0) }
        XCTAssertEqual(events, [.sostenuto(true), .sostenuto(false),
                                .sostenuto(true, capture: false), .sostenuto(false), .damper(0)])
    }

    func testFilePedalsDoNotStartASecondPianoAndFollowLiveKeys() {
        let queue = PianoEventQueue(initialDamper: 0)
        var received: [PianoEvent] = []
        let strike = PianoEvent.noteOn(60, velocity: 0.6, soft: true)
        queue.pushFilePedal(.damper(1), keysHeld: false)
        queue.pushFilePedal(.softPedal(true), keysHeld: false)
        queue.pushFilePedal(.damper(0.4), keysHeld: false)
        queue.drain { received.append($0) }
        XCTAssertTrue(received.isEmpty)

        queue.push(strike)
        queue.pushFilePedal(.damper(1), keysHeld: true)
        queue.push(.noteOff(60))
        queue.pushFilePedal(.damper(0), keysHeld: false)
        queue.drain { received.append($0) }
        XCTAssertEqual(received, [.damper(0.4), strike, .damper(1), .noteOff(60), .damper(0)])

        received.removeAll()
        queue.pushFilePedal(.damper(1), keysHeld: false)
        queue.pushFilePedal(.damper(0), keysHeld: false)
        queue.push(strike)
        queue.drain { received.append($0) }
        XCTAssertEqual(received, [strike])
    }

    func testQueueBeforeFirstRenderAndAcrossWraparound() {
        let queue = PianoEventQueue(initialDamper: 0)
        let chord: [PianoEvent] = [.damper(0.375), .noteOn(60, velocity: 0.75, soft: true), .noteOff(60)]
        for _ in 0..<100 {
            chord.forEach(queue.push)
            var received: [PianoEvent] = []
            queue.drain { received.append($0) }
            XCTAssertEqual(received, chord)
        }
    }

    func testOverflowSilencesKeysAndRestoresLatestDamper() {
        let queue = PianoEventQueue(initialDamper: 0.5)
        for _ in 0..<300 { queue.push(.noteOn(60, velocity: 1, soft: false)) }
        queue.push(.damper(0.25))
        var received: [PianoEvent] = []
        queue.drain { received.append($0) }
        XCTAssertEqual(received, [.allOff, .damper(0.25)])

        queue.push(.noteOn(64, velocity: 0.5, soft: false))
        received.removeAll()
        queue.drain { received.append($0) }
        XCTAssertEqual(received, [.noteOn(64, velocity: 0.5, soft: false)])
    }
}
