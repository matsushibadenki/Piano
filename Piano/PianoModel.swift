/// Owns one instance of the original F1 DSP. Events and rendering run on
/// the same Core Audio callback, after construction on the audio worker.
final class PianoModel {
    private let handle: OpaquePointer

    init(sampleRate: Double) {
        handle = piano_f1_create(sampleRate)
    }

    deinit {
        piano_f1_destroy(handle)
    }

    func noteOn(_ note: Int, velocity: Float, soft: Bool = false, levelDB: Float) {
        piano_f1_set_key_level(handle, UInt32(note), levelDB)
        piano_f1_note_on(handle, UInt32(note), velocity, soft)
    }

    func noteOff(_ note: Int, velocity: Float) {
        piano_f1_note_off_with_velocity(handle, UInt32(note), velocity)
    }

    func setPedalResonance(_ enabled: Bool) {
        piano_f1_set_pedal_resonance(handle, enabled)
    }

    func sustain(_ value: Float) {
        piano_f1_sustain(handle, value)
    }

    func softPedal(_ down: Bool) {
        piano_f1_soft_pedal(handle, down)
    }

    func sostenuto(_ down: Bool, capture: Bool) {
        piano_f1_sostenuto(handle, down, capture)
    }

    func releaseAll() {
        piano_f1_all_off(handle)
    }

    func setParameter(_ parameter: PianoParameter, percent: Float) {
        piano_f1_set_parameter(handle, parameter.rawValue, percent / 100)
    }

    func render(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: UInt32,
                peaks: UnsafeMutablePointer<PianoF1SignalPeaks>? = nil) {
        if let peaks {
            piano_f1_render_monitored(handle, left, right, frames, peaks)
        } else {
            piano_f1_render(handle, left, right, frames)
        }
    }
}
