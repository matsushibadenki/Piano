//! Near-field reflection from the underside of the lid, before room reverb.

pub(crate) struct Lid {
    history: Vec<[f32; 2]>,
    head: usize,
    delays: [f64; 2],
    low: [f32; 2],
    coefficient: f32,
    tail: usize,
}

impl Lid {
    pub(crate) fn new(fs: f64) -> Self {
        // Excess path lengths from the soundboard to the two pickups [m].
        let delays = [0.71, 1.06].map(|distance| distance * fs / 343.0);
        let capacity = (delays[1].ceil() as usize + 2).next_power_of_two();
        Self {
            history: vec![[0.0; 2]; capacity],
            head: 0,
            delays,
            low: [0.0; 2],
            coefficient: (1.0 - (-std::f64::consts::TAU * 5_400.0 / fs).exp()) as f32,
            tail: 0,
        }
    }

    pub(crate) fn step(&mut self, input: [f32; 2]) -> [f32; 2] {
        let mask = self.history.len() - 1;
        for (filtered, sample) in self.low.iter_mut().zip(input) {
            *filtered += self.coefficient * (sample - *filtered);
        }
        self.history[self.head] = self.low;
        let output = std::array::from_fn(|channel| {
            let lag = self.delays[channel] as usize;
            let fraction = (self.delays[channel] - lag as f64) as f32;
            let near = self.history[self.head.wrapping_sub(lag) & mask];
            let far = self.history[self.head.wrapping_sub(lag + 1) & mask];
            let mix = |frame: [f32; 2]| 0.16 * frame[channel] + 0.05 * frame[1 - channel];
            mix(near) + fraction * (mix(far) - mix(near))
        });
        self.head = (self.head + 1) & mask;
        if self.low.iter().any(|sample| sample.abs() > 1e-7) {
            self.tail = self.history.len();
        } else {
            self.tail = self.tail.saturating_sub(1);
        }
        output
    }

    pub(crate) fn reset(&mut self) {
        self.history.fill([0.0; 2]);
        self.low = [0.0; 2];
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
    fn lid_reflections_arrive_at_different_times_and_clear_on_reset() {
        for fs in [44_100.0, 48_000.0, 96_000.0] {
            let mut lid = Lid::new(fs);
            let _ = lid.step([1.0, 1.0]);
            let mut first = [0; 2];
            for frame in 1..lid.history.len() {
                let output = lid.step([0.0; 2]);
                for channel in 0..2 {
                    if output[channel] != 0.0 && first[channel] == 0 {
                        first[channel] = frame;
                    }
                }
            }
            assert_eq!(first, lid.delays.map(|delay| delay.floor() as usize));
            lid.reset();
            assert!(lid.is_quiet());
            assert_eq!(lid.step([0.0; 2]), [0.0; 2]);
        }
    }
}
