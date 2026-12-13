import Accelerate
import Foundation

final class OutputSpectrumAnalyzer {
    static let order = 12
    static let length = 1 << order
    static let centers: [Double] = (0...27).map { 31.25 * pow(2, Double($0) / 3) }
    static let floor: Float = -72
    static let silence = [Float](repeating: floor, count: centers.count)

    private let setup = vDSP_create_fftsetup(vDSP_Length(order), FFTRadix(kFFTRadix2))!
    private let window: [Float]
    private let scale: Float
    private var real = [Float](repeating: 0, count: length)
    private var imaginary = [Float](repeating: 0, count: length)

    init() {
        let window = (0..<Self.length).map { index in
            Float(0.5 - 0.5 * cos(2 * .pi * Double(index) / Double(Self.length)))
        }
        self.window = window
        // Combined power of both stereo channels, normalized to peak sine level.
        scale = 1 / (Float(Self.length) * window.reduce(0) { $0 + $1 * $1 })
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func bands(left: UnsafePointer<Float>, right: UnsafePointer<Float>, rate: Double) -> [Float] {
        let count = Self.length
        window.withUnsafeBufferPointer { weights in
            vDSP_vmul(left, 1, weights.baseAddress!, 1, &real, 1, vDSP_Length(count))
            vDSP_vmul(right, 1, weights.baseAddress!, 1, &imaginary, 1, vDSP_Length(count))
        }
        // Pack stereo into a single complex FFT. Summing mirrored bin
        // powers cancels the cross terms, even when L and R are out of phase.
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, vDSP_Length(Self.order), FFTDirection(FFT_FORWARD))
            }
        }
        let halfBand = pow(2.0, 1.0 / 6.0)
        return Self.centers.map { center in
            // At the bass end a third-octave band can be narrower than
            // one FFT bin. Share its power in proportion to bin overlap.
            let bin = center * Double(count) / rate
            let lower = bin / halfBand
            let upper = bin * halfBand
            let start = max(1, Int(lower + 0.5))
            let end = min(count / 2, Int(ceil(upper + 0.5)))
            guard start < end else { return Self.floor }
            var power: Float = 0
            for k in start..<end {
                let mirror = count - k
                let overlap = min(upper, Double(k) + 0.5) - max(lower, Double(k) - 0.5)
                let energy = real[k] * real[k] + imaginary[k] * imaginary[k]
                    + real[mirror] * real[mirror] + imaginary[mirror] * imaginary[mirror]
                power += Float(overlap) * energy
            }
            return max(Self.floor, min(0, 10 * log10(max(1e-12, power * scale))))
        }
    }
}
