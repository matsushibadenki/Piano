//! Concert voicings of the shared grand scale. These are relative design
//! choices for this instrument, rather than measured factory specifications.

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum ConcertGrand {
    F1,
    Cfx,
    ModelD,
    D282,
}

#[derive(Clone, Copy)]
pub(crate) struct StrikeVoicing {
    pub felt: f64,
    pub mass: f64,
    pub bridge: f64,
    pub sustain: f64,
}

impl ConcertGrand {
    /// Broad spectral balance of the radiated instrument at the microphones.
    /// Linear pressure gains below 200 Hz, in the middle and above 2.5 kHz.
    pub(crate) fn pickup(self) -> [f32; 3] {
        match self {
            Self::F1 => [1.0; 3],
            Self::Cfx => [0.96, 0.86, 1.62],
            Self::ModelD => [1.38, 1.0, 0.58],
            Self::D282 => [0.72, 1.24, 0.89],
        }
    }

    pub(crate) fn strike(self, note: usize, speed: f64) -> StrikeVoicing {
        let bass = ((60.0 - note as f64) / 24.0).clamp(0.0, 1.0);
        let treble = ((note as f64 - 72.0) / 24.0).clamp(0.0, 1.0);
        let force = (speed / 5.6).clamp(0.0, 1.0);
        match self {
            Self::F1 => StrikeVoicing { felt: 1.0, mass: 1.0, bridge: 1.0, sustain: 1.0 },
            Self::Cfx => StrikeVoicing {
                felt: 1.36 + 0.72 * force + 0.20 * bass,
                mass: 0.93 - 0.05 * treble,
                bridge: 1.07 + 0.10 * bass,
                sustain: 0.82 + 0.08 * treble,
            },
            Self::ModelD => StrikeVoicing {
                felt: 0.66 + 0.27 * force,
                mass: 1.14 - 0.12 * treble,
                bridge: 0.86 + 0.06 * bass,
                sustain: 1.52,
            },
            Self::D282 => StrikeVoicing {
                felt: 0.96 + 0.26 * force + 0.10 * treble,
                mass: 0.91 + 0.05 * bass,
                bridge: 1.04 + 0.09 * bass - 0.14 * treble,
                sustain: 1.10 - 0.38 * bass + 0.30 * treble,
            },
        }
    }
}
