//! Stereo two- or four-pole Butterworth low-pass using TPT state-variable sections.

const MIN_HZ: f64 = 80.0;
const MAX_HZ: f64 = 18_000.0;
const FULL_WET: f64 = 0.95;
const DAMPING: [f64; 3] = [
    1.847_759_065_022_573_5,
    0.765_366_864_730_179_6,
    std::f64::consts::SQRT_2,
];

#[derive(Default)]
struct Section {
    integrator_1: f64,
    integrator_2: f64,
}

impl Section {
    fn process(&mut self, input: f64, [a, b, c]: [f64; 3]) -> f64 {
        let delta = input - self.integrator_2;
        let band = a * self.integrator_1 + b * delta;
        let low = self.integrator_2 + b * self.integrator_1 + c * delta;
        self.integrator_1 = 2.0 * band - self.integrator_1;
        self.integrator_2 = 2.0 * low - self.integrator_2;
        low
    }
}

pub(crate) struct LowPass {
    sample_rate: f64,
    step: f64,
    target_g: f64,
    target_mix: f64,
    g: f64,
    mix: f64,
    target_four_pole: f64,
    four_pole: f64,
    channels: [[Section; 3]; 2],
}

impl LowPass {
    pub(crate) fn new(sample_rate: f64) -> Self {
        let g = Self::warp(sample_rate, MAX_HZ);
        Self {
            sample_rate,
            step: -(-1.0 / (0.012 * sample_rate)).exp_m1(),
            target_g: g,
            target_mix: 0.0,
            g,
            mix: 0.0,
            target_four_pole: 1.0,
            four_pole: 1.0,
            channels: Default::default(),
        }
    }

    fn warp(sample_rate: f64, hz: f64) -> f64 {
        (std::f64::consts::PI * hz.min(0.45 * sample_rate) / sample_rate).tan()
    }

    pub(crate) fn set_cutoff(&mut self, position: f64) {
        let frequency = MIN_HZ * (MAX_HZ / MIN_HZ).powf((position / FULL_WET).min(1.0));
        self.target_g = Self::warp(self.sample_rate, frequency);
        self.target_mix = ((1.0 - position) / (1.0 - FULL_WET)).min(1.0);
    }

    pub(crate) fn set_four_pole(&mut self, enabled: bool) {
        self.target_four_pole = if enabled { 1.0 } else { 0.0 };
    }

    pub(crate) fn reset(&mut self) {
        self.channels = Default::default();
        self.g = self.target_g;
        self.mix = self.target_mix;
        self.four_pole = self.target_four_pole;
    }

    pub(crate) fn process(&mut self, left: &mut [f32], right: &mut [f32]) {
        if self.target_mix == 0.0 && self.mix < 1e-6 {
            self.reset();
            return;
        }
        for (left, right) in left.iter_mut().zip(right) {
            self.g += (self.target_g - self.g) * self.step;
            self.mix += (self.target_mix - self.mix) * self.step;
            let slope_delta = self.target_four_pole - self.four_pole;
            self.four_pole = if slope_delta.abs() < 1e-6 {
                self.target_four_pole
            } else {
                self.four_pole + slope_delta * self.step
            };
            let g = self.g;
            let coefficients = DAMPING.map(|k| {
                let a = 1.0 / (1.0 + g * (g + k));
                let b = g * a;
                [a, b, g * b]
            });

            for (signal, sections) in [left, right].into_iter().zip(&mut self.channels) {
                let dry = f64::from(*signal);
                let first = sections[0].process(dry, coefficients[0]);
                let four_pole = sections[1].process(first, coefficients[1]);
                // Both filters stay warm while active so switching can crossfade.
                let two_pole = sections[2].process(dry, coefficients[2]);
                let wet = self.four_pole * four_pole + (1.0 - self.four_pole) * two_pole;
                *signal = (dry + self.mix * (wet - dry)) as f32;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn butterworth_cutoff_and_rolloff_across_sample_rates() {
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            let cutoff = 800.0;
            let measure = |hz: f64, four_pole: bool| {
                let mut filter = LowPass::new(rate);
                filter.set_cutoff(FULL_WET * (cutoff / MIN_HZ).ln() / (MAX_HZ / MIN_HZ).ln());
                filter.set_four_pole(four_pole);
                filter.reset();
                let mut left: Vec<f32> = (0..rate as usize)
                    .map(|n| (std::f64::consts::TAU * hz * n as f64 / rate).sin() as f32)
                    .collect();
                let mut right = vec![0.0; left.len()];
                filter.process(&mut left, &mut right);
                assert!(right.iter().all(|&value| value == 0.0));
                let window = &left[left.len() / 2..];
                let power = window.iter().map(|&x| f64::from(x).powi(2)).sum::<f64>();
                10.0 * (2.0 * power / window.len() as f64).log10()
            };
            for (four_pole, slope) in [(false, 12.0), (true, 24.0)] {
                assert!((measure(cutoff, four_pole) + 3.0103).abs() < 0.02);
                let drop = measure(2.0 * cutoff, four_pole) - measure(4.0 * cutoff, four_pole);
                assert!((drop - slope).abs() < 1.0);
            }
        }
    }

    #[test]
    fn bypass_is_exact_and_reset_clears_both_channels() {
        let mut filter = LowPass::new(48_000.0);
        let input = [0.4, -0.6, 0.0, 0.8];
        let (mut left, mut right) = (input, input);
        filter.process(&mut left, &mut right);
        assert_eq!(left, input);
        assert_eq!(right, input);
        filter.set_cutoff(0.0);
        filter.process(&mut left, &mut right);
        filter.reset();
        let (mut left, mut right) = ([0.0; 16], [0.0; 16]);
        filter.process(&mut left, &mut right);
        assert_eq!(left, [0.0; 16]);
        assert_eq!(right, [0.0; 16]);
    }
}
