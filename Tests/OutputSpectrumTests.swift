import XCTest

final class OutputSpectrumTests: XCTestCase {
    func testSilentInputAndBandRange() throws {
        let fft = OutputSpectrumAnalyzer()
        let zeros = [Float](repeating: 0, count: OutputSpectrumAnalyzer.length)
        XCTAssertEqual(fft.bands(left: zeros, right: zeros, rate: 48_000), OutputSpectrumAnalyzer.silence)
        XCTAssertEqual(OutputSpectrumAnalyzer.centers.count, 28)
        XCTAssertEqual(OutputSpectrumAnalyzer.centers.first, 31.25)
        XCTAssertEqual(try XCTUnwrap(OutputSpectrumAnalyzer.centers.last), 16_000, accuracy: 0.01)
    }

    func testOppositePhaseChannelsAndBassBinOverlap() throws {
        let fft = OutputSpectrumAnalyzer()
        for rate in [44_100.0, 48_000.0] {
            for hz in [31.25, 125, 1_000, 8_000] {
                let samples = (0..<OutputSpectrumAnalyzer.length).map { i in
                    Float(0.5 * sin(2 * Double.pi * hz * Double(i) / rate))
                }
                let levels = fft.bands(left: samples, right: samples.map { -$0 }, rate: rate)
                let peak = try XCTUnwrap(levels.max())
                XCTAssertTrue(levels.allSatisfy { $0.isFinite && $0 <= 0 })
                if hz == 31.25 {
                    // The fundamental spans multiple bands at this resolution.
                    XCTAssertGreaterThan(levels[0], -15)
                } else {
                    let index = try XCTUnwrap(levels.firstIndex(of: peak))
                    XCTAssertEqual(OutputSpectrumAnalyzer.centers[index], hz, accuracy: 0.1)
                    XCTAssertEqual(peak, -6.02, accuracy: 0.6)
                }
            }
        }
    }
}
