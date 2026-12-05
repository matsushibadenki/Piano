import JavaScriptCore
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

    // Sample Anime.js once. Frame rendering and audio callbacks never enter JavaScript.
    @MainActor private static let curves: [Self: [Double]] = {
        guard let url = Bundle.main.url(forResource: "anime.umd.min", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let context = JSContext() else { return [:] }
        // JavaScriptCore has no browser or Node scheduling globals. Animations
        // are paused and sampled explicitly, so no timer callbacks are needed.
        let now: @convention(block) () -> Double = { ProcessInfo.processInfo.systemUptime * 1000 }
        context.setObject(now, forKeyedSubscript: "pianoNow" as NSString)
        context.evaluateScript("""
            globalThis.performance = { now: pianoNow };
            globalThis.setTimeout = () => 0;
            globalThis.clearTimeout = () => {};
            """)
        context.evaluateScript(source, withSourceURL: url)
        guard let sample = context.evaluateScript("""
            anime.engine.useDefaultMainLoop = false;
            (ease => {
                const target = { progress: 0 };
                const animation = anime.animate(target, {
                    progress: [0, 1], ease, duration: 1000, autoplay: false
                });
                const samples = Array.from({ length: 65 }, (_, index) => {
                    animation.seek(index * 1000 / 64);
                    return target.progress;
                });
                animation.cancel();
                return samples;
            })
            """) else { return [:] }

        var curves: [Self: [Double]] = [:]
        for motion in allCases {
            if let values = sample.call(withArguments: [motion.easing])?.toArray() as? [Double],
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
