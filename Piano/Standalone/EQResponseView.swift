import SwiftUI

/// Magnitude response of the three peaking filters in F1/src/equalizer.rs.
/// Use the model rate (which can differ from the device's output rate).
struct EQResponseView: View, Equatable {
    private struct Band: Equatable {
        let center: Double
        let cosine: Double
        let numerator: Double
        let denominator: Double

        init(hz: Double, gain: Double, q: Double, rate: Double) {
            center = hz
            let omega = 2 * Double.pi * hz / rate
            cosine = cos(omega)
            let alpha = sin(omega) / (2 * q)
            let a = pow(10, gain / 40)
            numerator = alpha * a
            denominator = alpha / a
        }

        func decibels(cosineAtFrequency c: Double, sineAtFrequency s: Double) -> Double {
            let real = c - cosine
            let b = s * numerator
            let a = s * denominator
            return 10 * log10((real * real + b * b) / (real * real + a * a))
        }
    }

    private let bands: [Band]
    private let rate: Double

    init(tone: PianoToneSettings, sampleRate: Double) {
        func value(_ key: PianoParameter) -> Double { Double(key.displayed(Float(tone[key]))) }
        rate = sampleRate
        bands = [
            Band(hz: value(.eqBassFrequency), gain: value(.eqBass), q: value(.eqBassQ), rate: sampleRate),
            Band(hz: value(.eqMidFrequency), gain: value(.eqMid), q: value(.eqMidQ), rate: sampleRate),
            Band(hz: value(.eqHighFrequency), gain: value(.eqHigh), q: value(.eqHighQ), rate: sampleRate)
        ]
    }

    func gain(at hz: Double) -> Double {
        let omega = 2 * Double.pi * hz / rate
        let c = cos(omega), s = sin(omega)
        return bands.reduce(0) { $0 + $1.decibels(cosineAtFrequency: c, sineAtFrequency: s) }
    }

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(x: 43, y: 13, width: max(1, size.width - 65), height: max(1, size.height - 37))
            let curve = (0...300).map { gain(at: 20 * pow(10, Double($0) / 100)) }
            let limit = max(6, ceil((curve.map(abs).max() ?? 0) / 3) * 3)
            let color = Color(red: 0.99, green: 0.78, blue: 0.46)
            func x(_ hz: Double) -> CGFloat { rect.minX + rect.width * log10(hz / 20) / 3 }
            func y(_ db: Double) -> CGFloat { rect.midY - db * rect.height / (2 * limit) }
            func label(_ value: String, at point: CGPoint) {
                context.draw(Text(verbatim: value).font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary), at: point)
            }
            var grid = Path()
            for hz in [20.0, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000] {
                grid.move(to: CGPoint(x: x(hz), y: rect.minY))
                grid.addLine(to: CGPoint(x: x(hz), y: rect.maxY))
                let title = hz < 1000 ? String(Int(hz)) : "\(Int(hz / 1000))k"
                label(title, at: CGPoint(x: x(hz), y: rect.maxY + 13))
            }
            for level in [-limit, 0, limit] {
                grid.move(to: CGPoint(x: rect.minX, y: y(level)))
                grid.addLine(to: CGPoint(x: rect.maxX, y: y(level)))
                label("\(Int(level)) dB", at: CGPoint(x: 21, y: y(level)))
            }
            context.stroke(grid, with: .color(.white.opacity(0.11)), lineWidth: 1)
            var line = Path()
            for (index, db) in curve.enumerated() {
                let point = CGPoint(x: rect.minX + rect.width * CGFloat(index) / 300, y: y(db))
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            context.stroke(line, with: .color(color), lineWidth: 2)
            line.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            line.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            line.closeSubpath()
            context.fill(line, with: .color(color.opacity(0.15)))
            for band in bands {
                let marker = Path(ellipseIn: CGRect(x: x(band.center) - 4, y: y(gain(at: band.center)) - 4,
                                                    width: 8, height: 8))
                context.fill(marker, with: .color(color))
            }
        }
        .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel(Text("Output EQ"))
    }
}
