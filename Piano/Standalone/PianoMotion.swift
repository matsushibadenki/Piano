import SwiftUI

enum PianoMotion: String, CaseIterable {
    case keyPress, keyRelease, control, reveal

    private var duration: TimeInterval {
        switch self {
        case .keyPress: 0.065
        case .keyRelease: 0.17
        case .control: 0.18
        case .reveal: 0.32
        }
    }

    private var easing: String {
        switch self {
        case .keyPress: "outQuint"
        case .keyRelease, .reveal: "outCubic"
        case .control: "inOutSine"
        }
    }

    @MainActor
    func animation(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        guard let samples = Self.curves[self] else { return .easeOut(duration: duration) }
        return Animation(SampledAnimation(duration: duration, samples: samples))
    }

    // Sampled offline by Vendor/AnimeJS/sample-curves.cjs. No JS runtime
    // is required on the rendering thread or during application launch.
    @MainActor private static let curves: [Self: [Double]] = {
        guard let url = Bundle.main.url(forResource: "PianoMotion", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let samples = try? JSONDecoder().decode([String: [Double]].self, from: data) else { return [:] }
        var curves: [Self: [Double]] = [:]
        for motion in allCases {
            if let values = samples[motion.easing],
               values.count == 65, values.first == 0, values.last == 1,
               values.allSatisfy({ $0.isFinite }) {
                curves[motion] = values
            }
        }
        return curves
    }()
}

private struct SampledAnimation: CustomAnimation {
    let duration: TimeInterval
    let samples: [Double]

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard time < duration else { return nil }
        let position = max(0, time / duration) * Double(samples.count - 1)
        let index = min(Int(position), samples.count - 2)
        let fraction = position - Double(index)
        return value.scaled(by: samples[index] + (samples[index + 1] - samples[index]) * fraction)
    }
}

struct PianoReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    var delay: TimeInterval = 0

    func body(content: Content) -> some View {
        content
            .opacity(visible || reduceMotion ? 1 : 0.65)
            .offset(y: visible || reduceMotion ? 0 : 5)
            .animation(PianoMotion.reveal.animation(reduceMotion: reduceMotion)?.delay(delay), value: visible)
            .onAppear { visible = true }
    }
}

struct PianoButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.92 : 1)
            .animation(PianoMotion.control.animation(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}
