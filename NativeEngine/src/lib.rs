mod low_pass;

use low_pass::LowPass;
use piano_engine::{design::Unison, engine::Engine};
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
}

const BASE_GAIN: f64 = 0.013_f32 as f64;
const BASE_HARDNESS: f64 = 0.45_f32 as f64;
const DEFAULT_TARGETS: [f64; 20] = [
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
    0.0,
    0.5,
    0.5,
    0.5,
    0.35_f32 as f64,
];

pub struct PianoF1 {
    engine: Engine,
    low_pass: LowPass,
    targets: [f64; 20],
    control_step: f64,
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
    engine.lid_amount = DEFAULT_TARGETS[address::LID_REFLECTION];
    engine.prepare_voicings();

    Box::into_raw(Box::new(PianoF1 {
        engine,
        low_pass: LowPass::new(sample_rate),
        targets: DEFAULT_TARGETS,
        control_step: -1.0 / (0.025 * sample_rate),
    }))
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
pub unsafe extern "C" fn piano_f1_sustain(piano: *mut PianoF1, position: f32) {
    (*piano).engine.set_pedal_position(position as f64);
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
    match index {
        address::HAMMER => piano
            .engine
            .set_hardness(BASE_HARDNESS * 2f64.powf((value - 0.5) * 2.0)),
        address::DECAY => piano.engine.set_decay(2f64.powf((value - 0.5) * 1.6)),
        address::UNISON | address::INHARMONICITY => piano.engine.select_voicing(
            (piano.targets[address::INHARMONICITY] * 2.0).round() as usize,
            (piano.targets[address::UNISON] * 2.0).round() as usize,
        ),
        address::FILTER_CUTOFF => piano.low_pass.set_cutoff(value),
        address::FILTER_SLOPE => piano.low_pass.set_four_pole(value >= 0.5),
        address::ACTION_NOISE => piano.engine.knock = 2.0 * (0.8_f32 as f64) * value,
        address::RELEASE_NOISE => piano.engine.release_noise = 1.6 * value,
        address::HALF_PEDAL => piano.engine.set_half_pedal_response(value),
        address::SOFT_PEDAL_DEPTH => piano.engine.soft_pedal_depth = value,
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

#[no_mangle]
pub unsafe extern "C" fn piano_f1_render(
    piano: *mut PianoF1,
    left: *mut f32,
    right: *mut f32,
    frames: u32,
) {
    let PianoF1 {
        engine,
        low_pass,
        targets,
        control_step,
    } = &mut *piano;
    let volume = BASE_GAIN * (2.0 * targets[address::VOLUME]).powi(2);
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
            || engine.brightness != brightness
            || engine.sympathetic != targets[address::RESONANCE]
            || engine.gain != volume
        {
            let step = 1.0 - (*control_step * count as f64).exp();
            engine.room_amount = smooth(engine.room_amount, targets[address::REVERB], step);
            engine.body = smooth(engine.body, targets[address::BODY], step);
            engine.lid_amount = smooth(engine.lid_amount, targets[address::LID_REFLECTION], step);
            engine.cabinet_amount = smooth(engine.cabinet_amount, targets[address::CABINET], step);
            for (current, target) in engine.cabinet_bands.iter_mut().zip(cabinet_bands) {
                *current = smooth(*current, target, step);
            }
            engine.brightness = smooth(engine.brightness, brightness, step);
            engine.sympathetic = smooth(engine.sympathetic, targets[address::RESONANCE], step);
            engine.gain = smooth(engine.gain, volume, step);
        }
        engine.process(count);
        low_pass.process(&mut engine.out_l[..count], &mut engine.out_r[..count]);
        ptr::copy_nonoverlapping(engine.out_l.as_ptr(), left.add(offset), count);
        ptr::copy_nonoverlapping(engine.out_r.as_ptr(), right.add(offset), count);
        offset += count;
    }
}
