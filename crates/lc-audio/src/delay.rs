//! Atraso manual 0–500 ms, em amostras exatas (anel pré-alocado).
//! A mudança de atraso faz crossfade curto entre o tap antigo e o novo.

use crate::samples_for_ms;

/// Atraso máximo (ms).
pub const MAX_DELAY_MS: usize = 500;
/// Duração do crossfade ao mudar o atraso (10 ms).
const FADE_SAMPLES: usize = 480;

/// Linha de atraso de PCM s16 mono a 48 kHz.
pub struct Delay {
    ring: Vec<i16>,
    /// Próxima posição de escrita.
    w: usize,
    /// Atraso efetivo, em amostras.
    delay: usize,
    /// Atraso anterior, enquanto o crossfade está em curso.
    old_delay: usize,
    /// Amostras já passadas do crossfade (== `FADE_SAMPLES` → terminou).
    fade_pos: usize,
}

impl Delay {
    /// Cria com `ms` de atraso (limitado a 0–500), sem crossfade.
    #[must_use]
    pub fn new(ms: usize) -> Self {
        let d = samples_for_ms(ms.min(MAX_DELAY_MS));
        Self {
            ring: vec![0; samples_for_ms(MAX_DELAY_MS) + 1],
            w: 0,
            delay: d,
            old_delay: d,
            fade_pos: FADE_SAMPLES,
        }
    }

    /// Atraso atual, em ms.
    #[must_use]
    pub fn delay_ms(&self) -> usize {
        self.delay / samples_for_ms(1)
    }

    /// Muda o atraso (0–500 ms); a transição usa crossfade de 10 ms.
    pub fn set_ms(&mut self, ms: usize) {
        let d = samples_for_ms(ms.min(MAX_DELAY_MS));
        if d != self.delay {
            self.old_delay = self.delay;
            self.delay = d;
            self.fade_pos = 0;
        }
    }

    fn tap(&self, delay: usize) -> i16 {
        let n = self.ring.len();
        self.ring[(self.w + n - delay) % n]
    }

    /// Atrasa `buf` in-place. Não aloca.
    pub fn process(&mut self, buf: &mut [i16]) {
        let n = self.ring.len();
        for s in buf.iter_mut() {
            self.ring[self.w] = *s;
            let new = self.tap(self.delay);
            *s = if self.fade_pos < FADE_SAMPLES {
                let old = f32::from(self.tap(self.old_delay));
                let a = self.fade_pos as f32 / FADE_SAMPLES as f32;
                self.fade_pos += 1;
                #[allow(clippy::cast_possible_truncation)]
                {
                    (old * (1.0 - a) + f32::from(new) * a).round() as i16
                }
            } else {
                new
            };
            self.w = (self.w + 1) % n;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// UT-8.06 — atraso 0/50/500 ms: deslocamento exato em amostras.
    #[test]
    fn ut_8_06_exact_delay() {
        for ms in [0usize, 50, 500] {
            let expected = ms * 48;
            let mut d = Delay::new(ms);
            // Sinal com valores únicos (rampa) em blocos de 480 e 1 amostra
            // de sobra para cruzar a borda do anel.
            let total = expected + 2_000;
            let src: Vec<i16> = (0..total)
                .map(|i| i16::try_from(i % 30_000 + 1).unwrap_or(1))
                .collect();
            let mut out = src.clone();
            for chunk in out.chunks_mut(480) {
                d.process(chunk);
            }
            assert!(
                out[..expected].iter().all(|&s| s == 0),
                "{ms} ms: início mudo"
            );
            assert_eq!(
                &out[expected..],
                &src[..total - expected],
                "{ms} ms: deslocamento exato"
            );
            assert_eq!(d.delay_ms(), ms);
        }
        // Mudança de atraso: fica exato depois do crossfade.
        let mut d = Delay::new(0);
        d.set_ms(50);
        let src: Vec<i16> = (0..6_000)
            .map(|i| i16::try_from(i % 30_000 + 1).unwrap_or(1))
            .collect();
        let mut out = src.clone();
        d.process(&mut out);
        assert_eq!(&out[2_400 + 480..], &src[480..6_000 - 2_400]);
    }
}
