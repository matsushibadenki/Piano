//! Reduced transverse modes of the two non-speaking sections of each key.
//! The lengths describe a nominal scale; the few-cent offsets avoid exact
//! locking to the corresponding partial of the speaking string.

use crate::design::{interp, partial_freq, FrontSupport, KeyParams};
use crate::simd::F4;

#[derive(Clone, Copy, Default)]
pub(crate) struct Segment {
    rotation: [f32; 2],
    drive: f32,
}

fn segment(fs: f64, hz: f64, t60: f64, coupling: f64) -> Segment {
    if hz >= 0.43 * fs || coupling == 0.0 {
        return Segment::default();
    }
    let radius = 10.0_f64.powf(-3.0 / (fs * t60));
    let (sin, cos) = (std::f64::consts::TAU * hz / fs).sin_cos();
    Segment {
        rotation: [(radius * cos) as f32, (radius * sin) as f32],
        drive: (2.0 * (1.0 - radius) * coupling) as f32,
    }
}

pub(crate) fn segments(key: &KeyParams, fs: f64, pitch: f64) -> [Segment; 2] {
    if key.front_support == FrontSupport::Rigid {
        return [Segment::default(); 2];
    }
    let midi = key.midi as f64;
    let front_partial = interp(
        midi,
        &[(72.0, 5.0), (84.0, 4.0), (96.0, 3.0), (108.0, 2.0)],
        false,
    );
    let rear_partial = interp(
        midi,
        &[(50.0, 8.0), (72.0, 6.0), (88.0, 4.0), (108.0, 3.0)],
        false,
    );
    let spread = |salt: usize| ((key.midi * 37 + salt) % 29) as f64 / 29.0 - 0.5;
    let hz = |partial: f64, offset: f64| {
        let target = partial_freq(key.f1, key.b_inh, partial.round() as usize);
        let velocity = 2.0 * key.length * key.f1;
        let length = velocity / (2.0 * target) * 2.0_f64.powf(offset / 1200.0);
        pitch * velocity / (2.0 * length)
    };
    let front_level = if key.front_support == FrontSupport::Capo {
        ((midi - 71.0) / 9.0).clamp(0.0, 1.0)
    } else {
        0.0
    };
    let rear_level = ((midi - 50.0) / 18.0).clamp(0.0, 1.0);
    [
        segment(
            fs,
            hz(front_partial, 26.0 * spread(9)),
            0.15 + 0.055 * key.bridge_pos,
            0.74 * front_level,
        ),
        segment(
            fs,
            hz(rear_partial, 42.0 * spread(21)),
            0.23 + 0.10 * key.bridge_pos,
            0.62 * rear_level,
        ),
    ]
}

/// Four keys' copies of one end of the scale.
pub(crate) struct Resonators {
    rotation: [F4; 2],
    state: [F4; 2],
    drive: F4,
}

impl Resonators {
    pub(crate) fn new() -> Self {
        Self {
            rotation: [F4::zero(); 2],
            state: [F4::zero(); 2],
            drive: F4::zero(),
        }
    }

    pub(crate) fn set(&mut self, key: usize, segment: Segment) {
        for (stored, value) in self.rotation.iter_mut().zip(segment.rotation) {
            stored.set(key, value);
        }
        self.drive.set(key, segment.drive);
    }

    #[inline]
    pub(crate) fn step(&mut self, input: F4) -> F4 {
        let [real, imag] = self.state;
        let [cos, sin] = self.rotation;
        self.state = [
            cos * real - sin * imag + self.drive * input,
            sin * real + cos * imag,
        ];
        imag
    }

    pub(crate) fn clear(&mut self, key: usize) {
        for state in &mut self.state {
            state.set(key, 0.0);
        }
    }

    pub(crate) fn ringing(&self, key: usize) -> bool {
        self.state.iter().any(|state| state.get(key).abs() > 2e-5)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::design::Unison;

    #[test]
    fn front_and_rear_resonances_have_distinct_key_frequencies() {
        let frequency = |segment: Segment| segment.rotation[1].atan2(segment.rotation[0]);
        let fs = 48_000.0;
        let [front_bass, rear_bass] = segments(&Unison::Acoustic.key_params(36), fs, 1.0);
        assert_eq!(front_bass.drive, 0.0);
        assert_eq!(rear_bass.drive, 0.0);
        let [front, rear] = segments(&Unison::Acoustic.key_params(81), fs, 1.0);
        let [next_front, next_rear] = segments(&Unison::Acoustic.key_params(82), fs, 1.0);
        assert!(front.drive > 0.0 && rear.drive > 0.0);
        assert!((frequency(front) - frequency(rear)).abs() > 0.02);
        assert!(frequency(next_front) > frequency(front));
        assert!(frequency(next_rear) > frequency(rear));
    }
}
