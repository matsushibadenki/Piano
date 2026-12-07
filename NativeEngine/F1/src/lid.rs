//! Short, synthetic near-field impulse responses beneath the piano lid.
//! Each row estimates the excess path lengths [m] for one lid position.
const PATHS: [[[[f64; 2]; 4]; 2]; 3] = [
    [
        [[0.26, 0.082], [0.51, -0.041], [0.83, 0.029], [1.18, -0.020]],
        [[0.33, 0.080], [0.64, -0.039], [0.97, 0.027], [1.31, -0.018]],
    ],
    [
        [[0.49, 0.090], [0.89, -0.042], [1.34, 0.033], [1.79, -0.022]],
        [[0.69, 0.088], [1.11, -0.040], [1.56, 0.031], [1.98, -0.020]],
    ],
    [
        [[0.71, 0.096], [1.21, -0.040], [1.73, 0.034], [2.19, -0.022]],
        [[1.06, 0.094], [1.49, -0.038], [1.95, 0.032], [2.32, -0.020]],
    ],
];

struct Tap {
    delay: usize,
    fraction: f32,
    gain: f32,
}

pub(crate) struct Lid {
    history: Vec<[[f32; 2]; 2]>,
    head: usize,
    taps: [[[Tap; 4]; 2]; 3],
    low: [[f32; 2]; 2],
    coefficients: [f32; 2],
    tail: usize,
}

impl Lid {
    pub(crate) fn new(fs: f64) -> Self {
        let taps = PATHS.map(|position| {
            position.map(|channel| {
                channel.map(|[meters, gain]| {
                    let delay = meters * fs / 343.0;
                    Tap {
                        delay: delay as usize,
                        fraction: delay.fract() as f32,
                        gain: gain as f32,
                    }
                })
            })
        });
        let capacity = ((2.32 * fs / 343.0).ceil() as usize + 2).next_power_of_two();
        Self {
            history: vec![[[0.0; 2]; 2]; capacity],
            head: 0,
            taps,
            low: [[0.0; 2]; 2],
            coefficients: [1_600.0, 4_800.0]
                .map(|hz| (1.0 - (-std::f64::consts::TAU * hz / fs).exp()) as f32),
            tail: 0,
        }
    }

    pub(crate) fn step(&mut self, input: [f32; 2], opening: f32) -> [f32; 2] {
        let mask = self.history.len() - 1;
        for (band, coefficient) in self.low.iter_mut().zip(self.coefficients) {
            for (filtered, sample) in band.iter_mut().zip(input) {
                *filtered += coefficient * (sample - *filtered);
            }
        }
        self.history[self.head] = self.low;
        let response = |position: usize, channel: usize| -> f32 {
            self.taps[position][channel]
                .iter()
                .enumerate()
                .map(|(index, tap)| {
                    let pickup = |offset| {
                        let [dark, bright] = self.history[self.head.wrapping_sub(offset) & mask];
                        let openness = if index == 0 {
                            position as f32 * 0.5
                        } else {
                            position as f32 * 0.25
                        };
                        let mix = |band: [f32; 2]| band[channel] + 0.28 * band[1 - channel];
                        let low = mix(dark);
                        low + openness * (mix(bright) - low)
                    };
                    let near = pickup(tap.delay);
                    tap.gain * (near + tap.fraction * (pickup(tap.delay + 1) - near))
                })
                .sum()
        };
        let position = 2.0 * opening.clamp(0.0, 1.0);
        let lower = (position as usize).min(1);
        let fraction = position - lower as f32;
        let output = std::array::from_fn(|channel| {
            if fraction == 0.0 {
                return response(lower, channel);
            }
            if fraction == 1.0 {
                return response(lower + 1, channel);
            }
            let lower_value = response(lower, channel);
            lower_value + fraction * (response(lower + 1, channel) - lower_value)
        });
        self.head = (self.head + 1) & mask;
        if self.low.iter().flatten().any(|sample| sample.abs() > 1e-7) {
            self.tail = self.history.len();
        } else {
            self.tail = self.tail.saturating_sub(1);
        }
        output
    }

    pub(crate) fn reset(&mut self) {
        self.history.fill([[0.0; 2]; 2]);
        self.low = [[0.0; 2]; 2];
        self.tail = 0;
    }

    pub(crate) fn is_quiet(&self) -> bool {
        self.tail == 0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lid_positions_have_distinct_stereo_arrivals_and_clear_on_reset() {
        for fs in [44_100.0, 48_000.0, 96_000.0] {
            let mut lid = Lid::new(fs);
            for (position, opening) in [0.0, 0.5, 1.0].into_iter().enumerate() {
                let _ = lid.step([1.0, 1.0], opening);
                let mut first = [0; 2];
                for frame in 1..lid.history.len() {
                    let output = lid.step([0.0; 2], opening);
                    for channel in 0..2 {
                        if output[channel] != 0.0 && first[channel] == 0 {
                            first[channel] = frame;
                        }
                    }
                }
                assert_eq!(
                    first,
                    std::array::from_fn(|channel| lid.taps[position][channel][0].delay)
                );
                lid.reset();
                assert!(lid.is_quiet());
                assert_eq!(lid.step([0.0; 2], opening), [0.0; 2]);
            }
        }
    }
}
