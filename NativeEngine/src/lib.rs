mod low_pass;

use low_pass::LowPass;
use piano_engine::concert::ConcertGrand;
use piano_engine::{design::{Temperament, Unison, A4_MIN, A4_MAX}, engine::{Engine, SignalPeaks}};
use std::ptr;

// Stable AU parameter addresses, shared with Swift's PianoParameter.
mod address {
    pub const REVERB: usize = 0;
    pub const BODY: usize = 1;
    pub const HAMMER: usize = 2;
    pub const BRIGHTNESS: usize = 3;
    pub const DECAY: usize = 4;
    pub const UNISON: usize = 5;
    pub const INHARMONICITY: usize = 6;
    pub const RESONANCE: usize = 7;
    pub const VOLUME: usize = 8;
    pub const FILTER_CUTOFF: usize = 9;
    pub const FILTER_SLOPE: usize = 10;
    pub const ACTION_NOISE: usize = 11;
    pub const RELEASE_NOISE: usize = 12;
    pub const HALF_PEDAL: usize = 13;
    pub const SOFT_PEDAL_DEPTH: usize = 14;
    pub const CABINET: usize = 15;
    pub const CABINET_BANDS: [usize; 3] = [16, 17, 18];
    pub const LID_REFLECTION: usize = 19;
    pub const LID_OPENING: usize = 20;
    pub const DUPLEX: usize = 21;
    pub const PEDAL_NOISE: usize = 22;
    pub const TOUCH_CURVE: usize = 23;
    pub const PEDAL_START: usize = 24;
    pub const PEDAL_FULL: usize = 25;
    pub const WIDTH: usize = 26;
    pub const MIN_VELOCITY: usize = 27;
    pub const MAX_VELOCITY: usize = 28;
    pub const ROOM_DECAY: usize = 29;
    pub const AUDIENCE: usize = 30;
    pub const EQ_GAIN: usize = 31;
    pub const CONCERT_GRAND: usize = 34;
    pub const STRING_DETUNE: usize = 35;
    pub const WARMTH: usize = 36;
    pub const REFERENCE_PITCH: usize = 37;
    pub const STRETCH: usize = 38;
    pub const TEMPERAMENT: usize = 39;
    pub const ATTACK_GRAIN: usize = 40;
    pub const QUIET_COMPENSATION: usize = 41;
    pub const EQ_FREQUENCY: usize = 42;
    pub const EQ_Q: usize = 45;
    pub const STRIKE_POINT: usize = 48;
    pub const ROOM_PROFILE: usize = 49;
}

const BASE_GAIN: f64 = 0.013_f32 as f64;
const BASE_HARDNESS: f64 = 0.45_f32 as f64;
const PARAMETER_COUNT: usize = address::ROOM_PROFILE + 1;
// Logarithmic spans shared with PianoParameter.displayRange.
const EQ_FREQUENCIES: [(f64, f64); 3] = [(30.0, 480.0), (100.0, 2500.0), (1250.0, 16200.0)];
const DEFAULT_TARGETS: [f64; PARAMETER_COUNT] = [
    0.30_f32 as f64,
    0.45_f32 as f64,
    0.5,
    0.5,
    0.5,
    0.5,
    0.5,
    1.0,
    0.5,
    1.0,
    1.0,
    0.5,
    0.5,
    0.5,
    1.0,
    0.12_f32 as f64,
    0.5,
    0.5,
    0.5,
    0.35_f32 as f64,
    1.0,
    0.26_f32 as f64,
    0.25_f32 as f64,
    0.5, 0.0, 1.0, 0.5,
    0.0, 1.0, 0.25, 0.0,
    0.70_f32 as f64, 0.65_f32 as f64, 0.5, // EQ gain
    0.0, 0.0, 0.35_f32 as f64,
    0.5, 0.5, 0.0,
    0.40_f32 as f64,
    0.65_f32 as f64,
    0.5, 0.5, 0.5, // EQ frequency
    0.40_f32 as f64, 0.40_f32 as f64, 0.5, // EQ Q
    0.5, // Nominal strike point
    0.0, // Studio
];

pub struct PianoF1 {
    engine: Engine,
    low_pass: LowPass,
    targets: [f64; PARAMETER_COUNT],
    control_step: f64,
}

impl PianoF1 {
    fn update_eq(&mut self, band: usize) {
        let (low, high) = EQ_FREQUENCIES[band];
        let frequency = low * (high / low).powf(self.targets[address::EQ_FREQUENCY + band]);
        let gain = 12.0 * (self.targets[address::EQ_GAIN + band] - 0.5);
        let q = 0.25 * 16.0_f64.powf(self.targets[address::EQ_Q + band]);
        self.engine.set_eq_band(band, frequency, gain, q);
    }
}

#[no_mangle]
pub extern "C" fn piano_f1_create(sample_rate: f64) -> *mut PianoF1 {
    let mut engine = Engine::with_unison(sample_rate, Unison::Acoustic);

    engine.gain = BASE_GAIN;
    engine.set_hardness(BASE_HARDNESS);
    engine.room_amount = DEFAULT_TARGETS[address::REVERB];
    engine.knock = 0.8_f32 as f64;
    engine.release_noise = 0.8;
    engine.body = DEFAULT_TARGETS[address::BODY];
    engine.set_warmth(DEFAULT_TARGETS[address::WARMTH]);
    engine.set_attack_grain(DEFAULT_TARGETS[address::ATTACK_GRAIN]);
    engine.lid_amount = DEFAULT_TARGETS[address::LID_REFLECTION];
    engine.lid_opening = DEFAULT_TARGETS[address::LID_OPENING];
    engine.cabinet_amount = DEFAULT_TARGETS[address::CABINET];
    engine.duplex_amount = DEFAULT_TARGETS[address::DUPLEX];
    engine.pedal_noise = DEFAULT_TARGETS[address::PEDAL_NOISE];
    engine.prepare_voicings();

    let mut piano = PianoF1 {
        engine,
        low_pass: LowPass::new(sample_rate),
        targets: DEFAULT_TARGETS,
        control_step: -1.0 / (0.025 * sample_rate),
    };
    for band in 0..EQ_FREQUENCIES.len() {
        piano.update_eq(band);
    }
    Box::into_raw(Box::new(piano))
}

// Each standalone or AU renderer owns one handle and serializes events with rendering.
#[no_mangle]
pub unsafe extern "C" fn piano_f1_destroy(piano: *mut PianoF1) {
    drop(Box::from_raw(piano));
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_note_on(
    piano: *mut PianoF1,
    note: u32,
    velocity: f32,
    soft: bool,
) {
    (*piano)
        .engine
        .note_on_with_soft_pedal(note as usize, velocity as f64, soft);
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_note_off(piano: *mut PianoF1, note: u32) {
    (*piano).engine.note_off(note as usize);
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_note_off_with_velocity(
    piano: *mut PianoF1,
    note: u32,
    velocity: f32,
) {
    (*piano)
        .engine
        .note_off_with_velocity(note as usize, velocity as f64);
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_set_pedal_resonance(piano: *mut PianoF1, enabled: bool) {
    (*piano).engine.conserve_passive_strings = !enabled;
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_sustain(piano: *mut PianoF1, position: f32) {
    (*piano).engine.set_pedal_position(position as f64);
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_soft_pedal(piano: *mut PianoF1, down: bool) {
    (*piano).engine.set_soft_pedal_motion(down);
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_sostenuto(piano: *mut PianoF1, down: bool, capture: bool) {
    (*piano).engine.set_sostenuto(down, capture);
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_set_key_level(piano: *mut PianoF1, note: u32, db: f32) {
    (*piano).engine.set_key_level(note as usize, db as f64);
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_all_off(piano: *mut PianoF1) {
    let piano = &mut *piano;
    piano.engine.all_off();
    piano.low_pass.reset();
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_set_parameter(piano: *mut PianoF1, address: u32, amount: f32) {
    let piano = &mut *piano;
    let index = address as usize;
    if index >= piano.targets.len() || !amount.is_finite() {
        return;
    }
    let value = amount.clamp(0.0, 1.0) as f64;
    if piano.targets[index] == value {
        return;
    }
    piano.targets[index] = value;
    let eq_band = [address::EQ_GAIN, address::EQ_FREQUENCY, address::EQ_Q]
        .into_iter()
        .find_map(|base| (base..base + EQ_FREQUENCIES.len()).contains(&index).then(|| index - base));
    if let Some(band) = eq_band {
        piano.update_eq(band);
        return;
    }
    match index {
        address::HAMMER => piano
            .engine
            .set_hardness(BASE_HARDNESS * 2f64.powf((value - 0.5) * 2.0)),
        address::DECAY => piano.engine.set_decay(2f64.powf((value - 0.5) * 1.6)),
        address::UNISON | address::INHARMONICITY => piano.engine.select_voicing(
            (piano.targets[address::INHARMONICITY] * 2.0).round() as usize,
            (piano.targets[address::UNISON] * 2.0).round() as usize,
        ),
        address::STRING_DETUNE => piano.engine.set_string_detune(value),
        address::STRIKE_POINT => piano.engine.set_strike_shift(0.08 * (value - 0.5)),
        address::WARMTH => piano.engine.set_warmth(value),
        address::ATTACK_GRAIN => piano.engine.set_attack_grain(value),
        address::REFERENCE_PITCH | address::STRETCH | address::TEMPERAMENT => {
            let a4 = A4_MIN + (A4_MAX - A4_MIN) * piano.targets[address::REFERENCE_PITCH];
            let stretch = 2.0 * piano.targets[address::STRETCH];
            let temperament = [Temperament::Equal, Temperament::JustC, Temperament::PythagoreanC]
                [(2.0 * piano.targets[address::TEMPERAMENT]).round() as usize];
            piano.engine.set_tuning(a4, stretch, temperament);
        }
        address::FILTER_CUTOFF => piano.low_pass.set_cutoff(value),
        address::FILTER_SLOPE => piano.low_pass.set_four_pole(value >= 0.5),
        address::ACTION_NOISE => piano.engine.knock = 2.0 * (0.8_f32 as f64) * value,
        address::RELEASE_NOISE => piano.engine.release_noise = 1.6 * value,
        address::HALF_PEDAL => piano.engine.set_half_pedal_response(value),
        address::SOFT_PEDAL_DEPTH => piano.engine.soft_pedal_depth = value,
        address::MIN_VELOCITY => piano.engine.velocity_range[0] = (1.0 + (62.0 * value).round()) / 127.0,
        address::MAX_VELOCITY => piano.engine.velocity_range[1] = (65.0 + (62.0 * value).round()) / 127.0,
        address::ROOM_DECAY => piano.engine.set_room_decay(0.25 + 3.0 * value),
        address::ROOM_PROFILE => piano.engine.set_room_profile((3.0 * value).round() as usize),
        address::CONCERT_GRAND => {
            piano.engine.set_concert_grand([ConcertGrand::F1, ConcertGrand::Cfx, ConcertGrand::ModelD, ConcertGrand::D282]
                [(3.0 * value).round() as usize]);
        }
        address::TOUCH_CURVE => piano.engine.touch_exponent = 2.0_f64.powf(1.0 - 2.0 * value),
        address::PEDAL_START | address::PEDAL_FULL => piano.engine.set_pedal_range(
            0.49 * piano.targets[address::PEDAL_START],
            0.51 + 0.49 * piano.targets[address::PEDAL_FULL],
        ),
        address::PEDAL_NOISE => piano.engine.pedal_noise = value,
        _ => {}
    }
}

fn smooth(current: f64, target: f64, step: f64) -> f64 {
    let distance = target - current;
    if distance.abs() < 1e-6 {
        target
    } else {
        current + distance * step
    }
}

fn quiet_mix(volume: f64, strength: f64) -> f64 {
    // The volume knob uses a squared gain and is at reference level at
    // 50%. Reach full compensation 24 dB below that point.
    let loss = -40.0 * (2.0 * volume).max(0.001).log10();
    let depth = (loss / 24.0).clamp(0.0, 1.0);
    strength * depth * depth * (3.0 - 2.0 * depth)
}

#[cfg(test)]
#[test]
fn light_middle_strokes_have_a_softer_spectrum_than_forte() {
    use std::f64::consts::PI;

    const N: usize = 4096;
    // Use the app and AU defaults, including hammer hardness and output EQ.
    let mut handle = unsafe { Box::from_raw(piano_f1_create(48_000.0)) };
    let piano = &mut handle.engine;
    piano.room_amount = 0.0;
    let mut balance = |note, velocity| {
        piano.all_off();
        piano.note_on(note, velocity);
        piano.process(N);
        let mut bands = [0.0; 2];
        for channel in [&piano.out_l, &piano.out_r] {
            let mut re = [0.0; N];
            let mut im = [0.0; N];
            for (i, value) in re.iter_mut().enumerate() {
                *value = f64::from(channel[i]) * (PI * i as f64 / N as f64).sin().powi(2);
            }
            piano_engine::loudness::fft(&mut re, &mut im);
            for i in 0..N / 2 {
                let high = i * 48_000 > N * 900;
                bands[high as usize] += re[i] * re[i] + im[i] * im[i];
            }
        }
        10.0 * (bands[1] / bands[0]).log10()
    };
    for note in [54, 60, 66] {
        let soft = balance(note, 32.0 / 127.0);
        let strong = balance(note, 119.0 / 127.0);
        assert!(soft < -8.0 && soft + 2.0 < strong, "{note}: {soft} vs {strong}");
    }
}

#[cfg(test)]
#[test]
fn quiet_compensation_follows_the_output_attenuation() {
    assert_eq!(quiet_mix(0.25, 0.0), 0.0);
    assert_eq!(quiet_mix(0.50, 1.0), 0.0);
    assert_eq!(quiet_mix(1.0, 1.0), 0.0);
    assert!((quiet_mix(0.25, 1.0) - 0.5).abs() < 0.01);
    assert_eq!(quiet_mix(0.10, 0.65), 0.65);
    assert_eq!(quiet_mix(0.0, 0.65), 0.65);
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_render(
    piano: *mut PianoF1,
    left: *mut f32,
    right: *mut f32,
    frames: u32,
) {
    render(piano, left, right, frames, None);
}

#[no_mangle]
pub unsafe extern "C" fn piano_f1_render_monitored(
    piano: *mut PianoF1,
    left: *mut f32,
    right: *mut f32,
    frames: u32,
    peaks: *mut SignalPeaks,
) {
    render(piano, left, right, frames, Some(&mut *peaks));
}

unsafe fn render(
    piano: *mut PianoF1,
    left: *mut f32,
    right: *mut f32,
    frames: u32,
    mut peaks: Option<&mut SignalPeaks>,
) {
    let PianoF1 {
        engine,
        low_pass,
        targets,
        control_step,
    } = &mut *piano;
    let volume = BASE_GAIN * (2.0 * targets[address::VOLUME]).powi(2);
    let quiet = quiet_mix(targets[address::VOLUME], targets[address::QUIET_COMPENSATION]);
    let brightness = 2.0 * targets[address::BRIGHTNESS] - 1.0;
    let cabinet_bands = address::CABINET_BANDS.map(|index| 2.0 * targets[index]);
    // Use the web AudioWorklet's 128-frame quantum even if Core Audio
    // requests a larger buffer.
    let mut offset = 0;
    let frames = frames as usize;
    while offset < frames {
        let count = (frames - offset).min(128);
        if engine.room_amount != targets[address::REVERB]
            || engine.body != targets[address::BODY]
            || engine.cabinet_amount != targets[address::CABINET]
            || engine.cabinet_bands != cabinet_bands
            || engine.lid_amount != targets[address::LID_REFLECTION]
            || engine.lid_opening != targets[address::LID_OPENING]
            || engine.duplex_amount != targets[address::DUPLEX]
            || engine.brightness != brightness
            || engine.sympathetic != targets[address::RESONANCE]
            || engine.audience_mix != targets[address::AUDIENCE]
            || engine.stereo_width != 2.0 * targets[address::WIDTH]
            || engine.gain != volume
            || engine.quiet_mix != quiet
        {
            let step = 1.0 - (*control_step * count as f64).exp();
            engine.room_amount = smooth(engine.room_amount, targets[address::REVERB], step);
            engine.body = smooth(engine.body, targets[address::BODY], step);
            engine.lid_amount = smooth(engine.lid_amount, targets[address::LID_REFLECTION], step);
            engine.lid_opening = smooth(engine.lid_opening, targets[address::LID_OPENING], step);
            engine.duplex_amount = smooth(engine.duplex_amount, targets[address::DUPLEX], step);
            engine.cabinet_amount = smooth(engine.cabinet_amount, targets[address::CABINET], step);
            for (current, target) in engine.cabinet_bands.iter_mut().zip(cabinet_bands) {
                *current = smooth(*current, target, step);
            }
            engine.brightness = smooth(engine.brightness, brightness, step);
            engine.sympathetic = smooth(engine.sympathetic, targets[address::RESONANCE], step);
            engine.audience_mix = smooth(engine.audience_mix, targets[address::AUDIENCE], step);
            engine.stereo_width = smooth(engine.stereo_width, 2.0 * targets[address::WIDTH], step);
            engine.gain = smooth(engine.gain, volume, step);
            engine.quiet_mix = smooth(engine.quiet_mix, quiet, step);
        }
        if let Some(peaks) = peaks.as_deref_mut() {
            engine.process_monitored(count, peaks);
        } else {
            engine.process(count);
        }
        low_pass.process(&mut engine.out_l[..count], &mut engine.out_r[..count]);
        ptr::copy_nonoverlapping(engine.out_l.as_ptr(), left.add(offset), count);
        ptr::copy_nonoverlapping(engine.out_r.as_ptr(), right.add(offset), count);
        offset += count;
    }
}
