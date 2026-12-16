//! Lógica pura do áudio no PC (F8-T05): jitter buffer, ganho com limitador,
//! atraso manual e conversão de formato. Sem `cpal`, Tauri, tokio nem
//! relógio de parede: quem chama (F8-T06) é dono do tempo.
//!
//! Formato interno: PCM s16le mono a 48 kHz.

pub mod convert;
pub mod delay;
pub mod gain;
pub mod jitter;

pub use delay::Delay;
pub use gain::Gain;
pub use jitter::{JitterBuffer, JitterStats};

/// Taxa de amostragem do áudio do celular (Hz).
pub const SAMPLE_RATE: u32 = 48_000;

/// Amostras em `ms` milissegundos a 48 kHz.
#[must_use]
pub const fn samples_for_ms(ms: usize) -> usize {
    ms * (SAMPLE_RATE as usize / 1000)
}
