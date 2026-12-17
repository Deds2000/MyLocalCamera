//! Rede de segurança do decoder de GPU: decide, sem tocar em COM, quando o
//! decoder de hardware deve ser trocado pelo de software.

use std::time::{Duration, Instant};

/// Entradas seguidas sem nenhum quadro de saída que já indicam travamento.
const STALL_MIN_INPUTS: u32 = 8;
/// Tempo sem saída (com entradas pendentes) que caracteriza travamento.
const STALL_MAX_SILENCE: Duration = Duration::from_secs(2);
/// Erros consecutivos do MFT de GPU tolerados antes de abandoná-lo.
const MAX_CONSECUTIVE_ERRORS: u32 = 3;

/// Instantâneo dos contadores usados pela decisão (função pura abaixo).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct HwSnapshot {
    pub inputs_without_output: u32,
    pub silence: Duration,
    pub consecutive_errors: u32,
}

pub(crate) fn hardware_should_fall_back(snapshot: &HwSnapshot) -> bool {
    snapshot.consecutive_errors >= MAX_CONSECUTIVE_ERRORS
        || (snapshot.inputs_without_output >= STALL_MIN_INPUTS
            && snapshot.silence >= STALL_MAX_SILENCE)
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct HwWatch {
    inputs_without_output: u32,
    consecutive_errors: u32,
    last_progress: Instant,
}

impl HwWatch {
    pub(crate) fn new(now: Instant) -> Self {
        Self {
            inputs_without_output: 0,
            consecutive_errors: 0,
            last_progress: now,
        }
    }

    /// Registra o resultado de uma AU enviada ao MFT (`frames` = quadros de saída).
    pub(crate) fn record_input(&mut self, frames: usize, now: Instant) {
        self.consecutive_errors = 0;
        if frames > 0 {
            self.inputs_without_output = 0;
            self.last_progress = now;
        } else {
            if self.inputs_without_output == 0 {
                self.last_progress = now;
            }
            self.inputs_without_output = self.inputs_without_output.saturating_add(1);
        }
    }

    pub(crate) fn record_error(&mut self) {
        self.consecutive_errors = self.consecutive_errors.saturating_add(1);
    }

    pub(crate) fn snapshot(&self, now: Instant) -> HwSnapshot {
        HwSnapshot {
            inputs_without_output: self.inputs_without_output,
            silence: now.saturating_duration_since(self.last_progress),
            consecutive_errors: self.consecutive_errors,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn snap(inputs: u32, secs: f32, errors: u32) -> HwSnapshot {
        HwSnapshot {
            inputs_without_output: inputs,
            silence: Duration::from_secs_f32(secs),
            consecutive_errors: errors,
        }
    }

    #[test]
    fn healthy_decoder_keeps_hardware() {
        assert!(!hardware_should_fall_back(&snap(0, 0.0, 0)));
        assert!(!hardware_should_fall_back(&snap(3, 0.1, 0)));
    }

    #[test]
    fn needs_both_enough_inputs_and_enough_silence() {
        assert!(!hardware_should_fall_back(&snap(60, 1.9, 0)));
        assert!(!hardware_should_fall_back(&snap(7, 5.0, 0)));
        assert!(hardware_should_fall_back(&snap(8, 2.0, 0)));
    }

    #[test]
    fn repeated_errors_trigger_fallback() {
        assert!(!hardware_should_fall_back(&snap(0, 0.0, 2)));
        assert!(hardware_should_fall_back(&snap(0, 0.0, 3)));
    }

    #[test]
    fn watch_tracks_stall_and_resets_on_output() {
        let t0 = Instant::now();
        let mut watch = HwWatch::new(t0);
        watch.record_input(1, t0);
        for i in 1..=10 {
            watch.record_input(0, t0 + Duration::from_millis(100 * i));
        }
        let late = t0 + Duration::from_millis(2_500);
        assert!(hardware_should_fall_back(&watch.snapshot(late)));
        watch.record_input(1, late);
        assert!(!hardware_should_fall_back(&watch.snapshot(late)));
        watch.record_error();
        watch.record_error();
        watch.record_input(0, late);
        assert_eq!(watch.snapshot(late).consecutive_errors, 0);
    }
}
