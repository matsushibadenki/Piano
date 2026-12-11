//! The room the piano stands in: early reflections from the image sources of
//! a shoebox room, followed by a feedback delay network for the diffuse
//! field. Nothing here is recorded; the direct sound bypasses this module, so
//! it adds no latency.

use crate::acoustics::{direct_origin, distance, AIR_SPEED, BOARD_SOURCES, LISTENER_EARS};
use crate::bank::CHUNK;
use crate::simd::axpy;

const ROOM: [f64; 3] = [9.6, 7.1, 3.9];
/// Amplitude reflection coefficients for the low and high face of each axis.
const SURFACES: [[f64; 2]; 3] = [[0.80, 0.82], [0.78, 0.84], [0.67, 0.76]];
const PIANO_ORIGIN: [f64; 3] = [4.14, 2.64, 0.96];
/// Nominal distance used to scale early reflection gains for the dry pickup.
const EARLY_REFERENCE: f64 = 0.86;
/// Reverberation time at low / high (4 kHz) frequencies [s].
const T60_LO: f64 = 1.0;
const T60_HI: f64 = 0.6;
/// Diffuse-field energy relative to the direct sound at full amount [dB].
const LATE_DB: f64 = -5.0;
const NL: usize = 8;
/// Number of feeds (directions in which the piano's radiation is known).
pub const NF: usize = 4;
const LINE_MS: [f64; NL] = [29.7, 34.3, 39.1, 43.9, 50.3, 56.9, 63.7, 71.3];

struct Reflection {
    delay: usize,
    gains: [f32; 2],
    direction: usize,
}

pub struct Room {
    /// One delay line per radiation direction of the piano.
    bufs: [Vec<f32>; NF],
    mask: usize,
    wpos: usize,
    /// Reflection paths per seat and ear.
    taps: [[Vec<Reflection>; 2]; 2],
    er_c: f32,
    er_s: [f32; 2],
    pre: usize,
    lines: [Vec<f32>; NL],
    pos: [usize; NL],
    fs: f64,
    g: [f32; NL],
    b: [f32; NL],
    lp: [f32; NL],
    late_gain: f32,
    quiet_hold: usize,
    tail: usize,
    pub quiet: bool,
}

impl Room {
    pub fn new(fs: f64) -> Room {
        let mut r = Room::build(fs);
        // Calibrate the diffuse level from the network's own impulse response.
        let mut e = 0.0f64;
        let n = (2.5 * T60_LO * fs) as usize;
        for i in 0..n {
            let x = if i == 0 { 1.0 } else { 0.0 };
            let (l, rr) = r.late([x; NF]);
            e += 0.5 * (l as f64 * l as f64 + rr as f64 * rr as f64);
        }
        r.reset();
        // the test impulse was coherent in all feeds; real feeds add in power
        r.late_gain = (10f64.powf(LATE_DB / 10.0) / e).sqrt() as f32;
        r
    }

    fn build(fs: f64) -> Room {
        let taps = std::array::from_fn(|seat| build_reflections(fs, seat));
        let max_delay = taps.iter().flatten().flatten().map(|tap| tap.delay + 1).max().unwrap();
        // (a chunk is written before its reflections are read)
        let size = (max_delay + CHUNK + 2).next_power_of_two();
        let lines = LINE_MS.map(|ms| vec![0.0; ((ms * 0.001 * fs).round() as usize) | 1]);
        let pre = (0.012 * fs) as usize;
        // Keep rendering across gaps between arrivals, including input that
        // has entered the longest feedback line but has yet to be heard.
        let quiet_hold = max_delay.max(pre + lines.iter().map(Vec::len).max().unwrap()) + CHUNK;
        let mut room = Room {
            bufs: std::array::from_fn(|_| vec![0.0; size]),
            mask: size - 1,
            wpos: 0,
            taps,
            er_c: (-2.0 * std::f64::consts::PI * 7000.0 / fs).exp() as f32,
            er_s: [0.0; 2],
            pre,
            lines,
            pos: [0; NL],
            fs,
            g: [0.0; NL],
            b: [0.0; NL],
            lp: [0.0; NL],
            late_gain: 1.0,
            quiet_hold,
            tail: 0,
            quiet: true,
        };
        room.set_decay(T60_LO);
        room
    }

    /// Low-band RT60 in seconds. Preserve the calibrated high/low decay ratio.
    pub fn set_decay(&mut self, seconds: f64) {
        let wc = std::f64::consts::TAU * 4000.0 / self.fs;
        for i in 0..NL {
            let log_gain = -3.0 * self.lines[i].len() as f64 / (self.fs * seconds);
            let lo = 10f64.powf(log_gain);
            let hi = 10f64.powf(log_gain * T60_LO / T60_HI);
            let rho2 = (hi / lo).powi(2);
            let k = 1.0 - rho2 * wc.cos();
            self.g[i] = lo as f32;
            self.b[i] = ((1.0 - rho2) / (k + (k*k - (1.0-rho2).powi(2)).max(0.0).sqrt())) as f32;
        }
    }

    pub fn reset(&mut self) {
        for b in self.bufs.iter_mut() {
            b.fill(0.0);
        }
        for l in self.lines.iter_mut() {
            l.fill(0.0);
        }
        self.lp = [0.0; NL];
        self.er_s = [0.0; 2];
        self.wpos = 0;
        self.pos = [0; NL];
        self.tail = 0;
        self.quiet = true;
    }

    /// Feedback delay network (Hadamard mixing, frequency dependent decay).
    #[inline]
    fn late(&mut self, x: [f32; NF]) -> (f32, f32) {
        let mut u = [0.0f32; NL];
        for i in 0..NL {
            let y = self.lines[i][self.pos[i]];
            self.lp[i] = (1.0 - self.b[i]) * y + self.b[i] * self.lp[i] + 1.0e-20;
            u[i] = self.g[i] * self.lp[i];
        }
        let (l, r) = (u[0] - u[2] + u[4] - u[6], u[1] - u[3] + u[5] - u[7]);
        // 8x8 Hadamard transform
        let mut h = 1;
        while h < NL {
            let mut i = 0;
            while i < NL {
                for j in i..i + h {
                    let (a, c) = (u[j], u[j + h]);
                    u[j] = a + c;
                    u[j + h] = a - c;
                }
                i += 2 * h;
            }
            h *= 2;
        }
        const S: f32 = 0.353_553_4; // 1 / sqrt(8)
        const SIGN: [f32; NL] = [1.0, 1.0, -1.0, -1.0, 1.0, 1.0, -1.0, -1.0];
        for i in 0..NL {
            self.lines[i][self.pos[i]] = S * u[i] + SIGN[i] * x[i % NF];
            self.pos[i] += 1;
            if self.pos[i] == self.lines[i].len() {
                self.pos[i] = 0;
            }
        }
        (l, r)
    }

    /// Write the room's contribution from the directional feeds to both ears.
    /// `audience` crossfades the early paths between the two listener positions.
    pub fn process(&mut self, x: &[[f32; CHUNK]; NF], n: usize, audience: f32,
        wl: &mut [f32; CHUNK], wr: &mut [f32; CHUNK]) {
        let (w, size) = (self.wpos, self.mask + 1);
        let audience = audience.clamp(0.0, 1.0);
        let first = n.min(size - w);
        for d in 0..NF {
            self.bufs[d][w..w + first].copy_from_slice(&x[d][..first]);
            self.bufs[d][..n - first].copy_from_slice(&x[d][first..n]);
        }
        // early reflections
        let mut er = [[0.0f32; CHUNK]; 2];
        for (paths, blend) in self.taps.iter().zip([1.0 - audience, audience]) {
            if blend == 0.0 {
                continue;
            }
            for (output, paths) in er.iter_mut().zip(paths) {
                for tap in paths {
                    let buf = &self.bufs[tap.direction];
                    for (extra, gain) in tap.gains.into_iter().enumerate() {
                        let start = (w + size - tap.delay - extra) & self.mask;
                        let first = n.min(size - start);
                        axpy(&mut output[..first], blend * gain, &buf[start..start + first]);
                        axpy(&mut output[first..n], blend * gain, &buf[..n - first]);
                    }
                }
            }
        }
        for (channel, state) in er.iter_mut().zip(&mut self.er_s) {
            let mut s = *state;
            for y in channel[..n].iter_mut() {
                s = *y + self.er_c * (s - *y);
                *y = s;
            }
            *state = s;
        }
        // reverberation
        let late_gain = self.late_gain * (1.0 + 0.36 * audience);
        let mut peak = 0.0_f32;
        for t in 0..n {
            let p = (w + t + size - self.pre) & self.mask;
            let (ll, lr) = self.late(std::array::from_fn(|d| self.bufs[d][p]));
            wl[t] = er[0][t] + late_gain * ll;
            wr[t] = er[1][t] + late_gain * lr;
            peak = peak.max(wl[t].abs()).max(wr[t].abs());
        }
        self.wpos = (w + n) & self.mask;
        if peak > 1e-7 || x.iter().any(|feed| feed[..n].iter().any(|v| v.abs() > 1e-7)) {
            self.tail = self.quiet_hold;
        } else {
            self.tail = self.tail.saturating_sub(n);
        }
        self.quiet = self.tail == 0;
    }
}

fn build_reflections(fs: f64, seat: usize) -> [Vec<Reflection>; 2] {
    let into_room = |point: [f64; 3]| std::array::from_fn(|axis| point[axis] + PIANO_ORIGIN[axis]);
    let source = into_room(BOARD_SOURCES[1]);
    // Use the same time origin as the cabinet and lid paths for this seat.
    let direct = direct_origin(seat);
    LISTENER_EARS[seat].map(|ear| {
        let listener = into_room(ear);
        let mut paths = Vec::with_capacity(24);
        for x in -2i32..=2 {
            for y in -2i32..=2 {
                for z in -2i32..=2 {
                    let order = x.abs() + y.abs() + z.abs();
                    if !(1..=2).contains(&order) {
                        continue;
                    }
                    let indices = [x, y, z];
                    let point = std::array::from_fn(|axis| image(source[axis], ROOM[axis], indices[axis]));
                    let length = distance(point, listener);
                    let samples = ((length - direct) * fs / AIR_SPEED).max(1.0);
                    let gain = (EARLY_REFERENCE / length) * indices.iter().zip(SURFACES)
                        .map(|(&index, [low, high])| match index {
                            -2 | 2 => low * high,
                            -1 => low,
                            1 => high,
                            _ => 1.0,
                        }).product::<f64>();
                    let fraction = samples.fract();
                    paths.push(Reflection {
                        delay: samples as usize,
                        gains: [(gain * (1.0 - fraction)) as f32, (gain * fraction) as f32],
                        // Keep using the soundboard's existing directional feeds.
                        direction: (7 * x + 3 * y + 5 * z).rem_euclid(NF as i32) as usize,
                    });
                }
            }
        }
        paths
    })
}

/// Coordinate of the image source of order `i` along one axis of length `len`.
fn image(x: f64, len: f64, i: i32) -> f64 {
    if i % 2 == 0 {
        i as f64 * len + x
    } else {
        (i + 1) as f64 * len - x
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn changing_decay_changes_the_late_impulse_tail() {
        let tail = |seconds: f64| {
            let fs = 48_000.0;
            let mut room = Room::new(fs);
            room.set_decay(seconds);
            let mut energy = 0.0;
            for i in 0..48_000 {
                let (l, r) = room.late([if i == 0 { 1.0 } else { 0.0 }; NF]);
                if i > 24_000 { energy += f64::from(l*l + r*r); }
            }
            energy
        };
        assert!(tail(2.5) > 100.0 * tail(0.5));
    }

    #[test]
    fn listener_positions_change_early_arrivals_and_blend_into_one_tail() {
        for fs in [44_100.0, 48_000.0, 96_000.0] {
            let mut room = Room::build(fs);
            let mut impulse = |seat| {
                room.reset();
                let frames = (0.15 * fs) as usize;
                let mut response = Vec::with_capacity(frames);
                let input = std::array::from_fn(|feed| {
                    let mut signal = [0.0; CHUNK];
                    signal[0] = 1.0 - 0.13 * feed as f32;
                    signal
                });
                let zero = [[0.0; CHUNK]; NF];
                for offset in (0..frames).step_by(CHUNK) {
                    let len = CHUNK.min(frames - offset);
                    let (mut left, mut right) = ([0.0; CHUNK], [0.0; CHUNK]);
                    room.process(if offset == 0 { &input } else { &zero }, len, seat, &mut left, &mut right);
                    assert!(!room.quiet);
                    response.extend((0..len).map(|i| [left[i], right[i]]));
                }
                response
            };
            let player = impulse(0.0);
            let audience = impulse(1.0);
            let middle = impulse(0.5);
            let onset = |samples: &[[f32; 2]]| {
                samples.iter().position(|pair| pair.iter().any(|value| value.abs() > 1e-6)).unwrap()
            };
            let minimum_difference = (0.0009 * fs) as usize;
            assert!(onset(&audience) + minimum_difference < onset(&player));
            for response in [&player, &audience] {
                assert!(response[..(0.019 * fs) as usize].iter().any(|[l, r]| (l - r).abs() > 1e-3));
            }
            for ((player, audience), blended) in player.iter().zip(audience).zip(middle) {
                for ear in 0..2 {
                    assert!((blended[ear] - 0.5 * (player[ear] + audience[ear])).abs() < 2e-6);
                }
            }
            room.reset();
            assert!(room.quiet);
        }
    }
}
