//! Jitter buffer simples (alvo 60 ms; mínimo 40; máximo 120), sem
//! reamostrador: *underrun* → silêncio, *overrun* → descarta o excedente.
//!
//! Todo o armazenamento é alocado em [`JitterBuffer::new`]; `push` e
//! `pull` não alocam.

use crate::{samples_for_ms, SAMPLE_RATE};

/// Alvo padrão de ocupação (ms).
pub const DEFAULT_TARGET_MS: usize = 60;
/// Alvo mínimo (ms).
pub const MIN_TARGET_MS: usize = 40;
/// Alvo máximo, e também a ocupação máxima do buffer (ms).
pub const MAX_TARGET_MS: usize = 120;

/// Tolerância entre o `pts` esperado e o recebido (µs): dentro dela o
/// bloco é tratado como contíguo.
const PTS_TOLERANCE_US: u64 = 5_000;
/// Salto de `pts` acima disto (µs) reinicia o fluxo (emissor reiniciou).
const PTS_RESET_US: u64 = 1_000_000;

/// Contadores do buffer (acumulados; nunca zeram sozinhos).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct JitterStats {
    /// Quantas vezes o `pull` ficou sem dados suficientes.
    pub underruns: u64,
    /// Amostras de silêncio entregues por falta de dados.
    pub underrun_samples: u64,
    /// Amostras descartadas por excesso (buffer cheio).
    pub overrun_samples: u64,
    /// Amostras de silêncio inseridas por lacuna de `pts`.
    pub gap_samples: u64,
    /// Amostras descartadas por chegarem atrasadas/duplicadas (`pts` antigo).
    pub late_samples: u64,
}

/// Jitter buffer de PCM s16 mono a 48 kHz.
pub struct JitterBuffer {
    ring: Vec<i16>,
    head: usize,
    len: usize,
    target: usize,
    playing: bool,
    /// `pts` esperado do próximo bloco (µs); `None` antes do 1º bloco.
    expected_pts_us: Option<u64>,
    stats: JitterStats,
}

impl JitterBuffer {
    /// Cria o buffer; `target_ms` é limitado a 40–120 ms.
    #[must_use]
    pub fn new(target_ms: usize) -> Self {
        Self {
            ring: vec![0; samples_for_ms(MAX_TARGET_MS)],
            head: 0,
            len: 0,
            target: samples_for_ms(target_ms.clamp(MIN_TARGET_MS, MAX_TARGET_MS)),
            playing: false,
            expected_pts_us: None,
            stats: JitterStats::default(),
        }
    }

    /// Contadores acumulados.
    #[must_use]
    pub fn stats(&self) -> JitterStats {
        self.stats
    }

    /// Ocupação atual, em amostras.
    #[must_use]
    pub fn occupancy(&self) -> usize {
        self.len
    }

    /// Ocupação atual, em ms.
    #[must_use]
    pub fn occupancy_ms(&self) -> usize {
        self.len * 1000 / SAMPLE_RATE as usize
    }

    /// Esvazia o buffer e volta a acumular até o alvo (contadores ficam).
    pub fn reset(&mut self) {
        self.head = 0;
        self.len = 0;
        self.playing = false;
        self.expected_pts_us = None;
    }

    fn cap(&self) -> usize {
        self.ring.len()
    }

    fn write_one(&mut self, s: i16) -> bool {
        if self.len == self.cap() {
            return false;
        }
        let idx = (self.head + self.len) % self.cap();
        self.ring[idx] = s;
        self.len += 1;
        true
    }

    /// Insere um bloco de amostras com seu `ptsUs` (primeira amostra).
    ///
    /// Lacuna de `pts` → silêncio; bloco atrasado/duplicado → descartado;
    /// excedente acima de 120 ms → descartado (*overrun*).
    pub fn push(&mut self, pts_us: u64, samples: &[i16]) {
        let mut samples = samples;
        // `pts` da primeira amostra que efetivamente entra no buffer.
        let mut start = pts_us;
        if let Some(exp) = self.expected_pts_us {
            let far = pts_us.abs_diff(exp) > PTS_RESET_US;
            if far {
                // Salto grande: fluxo novo, sem inserir silêncio.
            } else if pts_us > exp + PTS_TOLERANCE_US {
                let gap = us_to_samples(pts_us - exp);
                let mut inserted = 0usize;
                while inserted < gap && self.write_one(0) {
                    inserted += 1;
                }
                self.stats.gap_samples += inserted as u64;
            } else if pts_us + PTS_TOLERANCE_US < exp {
                let skip = us_to_samples(exp - pts_us).min(samples.len());
                self.stats.late_samples += skip as u64;
                samples = &samples[skip..];
                start = exp;
            }
        }
        let mut dropped = 0usize;
        for &s in samples {
            if !self.write_one(s) {
                dropped += 1;
            }
        }
        self.stats.overrun_samples += dropped as u64;
        let dur_us = samples.len() as u64 * 1_000_000 / u64::from(SAMPLE_RATE);
        self.expected_pts_us = Some(start + dur_us);
    }

    /// Preenche `out` com amostras; sem dados suficientes completa com
    /// zeros (*underrun*) e volta a acumular até o alvo. Não aloca.
    pub fn pull(&mut self, out: &mut [i16]) {
        if !self.playing {
            if self.len >= self.target {
                self.playing = true;
            } else {
                out.fill(0);
                return;
            }
        }
        let n = out.len().min(self.len);
        let cap = self.cap();
        for (i, o) in out[..n].iter_mut().enumerate() {
            *o = self.ring[(self.head + i) % cap];
        }
        self.head = (self.head + n) % cap;
        self.len -= n;
        if n < out.len() {
            out[n..].fill(0);
            self.stats.underruns += 1;
            self.stats.underrun_samples += (out.len() - n) as u64;
            self.playing = false;
        }
    }
}

fn us_to_samples(us: u64) -> usize {
    usize::try_from(us * u64::from(SAMPLE_RATE) / 1_000_000).unwrap_or(usize::MAX)
}

#[cfg(test)]
mod tests {
    use super::*;

    const BLOCK: usize = 480; // 10 ms
    const BLOCK_US: u64 = 10_000;

    fn block(v: i16) -> Vec<i16> {
        vec![v; BLOCK]
    }

    /// Relógio virtual em ms: a cada tick de 10 ms entrega os blocos cuja
    /// chegada venceu, puxa 10 ms e mede a ocupação logo após o `push`.
    fn run(arrivals: &[(u64, u64)], ticks: u64, jb: &mut JitterBuffer) -> (usize, usize) {
        let (mut lo, mut hi) = (usize::MAX, 0);
        let mut next = 0usize;
        let mut out = vec![0i16; BLOCK];
        for t in 0..ticks {
            let now_us = t * BLOCK_US;
            while next < arrivals.len() && arrivals[next].0 <= now_us {
                jb.push(arrivals[next].1, &block(1));
                next += 1;
            }
            if jb.playing && t > 20 {
                lo = lo.min(jb.occupancy_ms());
                hi = hi.max(jb.occupancy_ms());
            }
            jb.pull(&mut out);
        }
        (lo, hi)
    }

    /// UT-8.01 — chegada regular, ±30 ms, rajada e lacuna.
    #[test]
    fn ut_8_01_jitter_buffer() {
        // Regular: saída contínua, sem contadores de erro.
        let mut jb = JitterBuffer::new(60);
        let arr: Vec<(u64, u64)> = (0..200).map(|i| (i * BLOCK_US, i * BLOCK_US)).collect();
        let (lo, hi) = run(&arr, 190, &mut jb);
        assert!(lo >= 40 && hi <= 120, "regular: {lo}..{hi} ms");
        assert_eq!(jb.stats(), JitterStats::default(), "regular: sem erros");

        // Jitter de ±30 ms (chegada em ordem, pts regular).
        let mut jb = JitterBuffer::new(60);
        let pattern: [i64; 8] = [0, 30, -30, 15, -15, 30, 0, -30];
        let mut arr: Vec<(u64, u64)> = Vec::new();
        let mut last = 0u64;
        for i in 0..200u64 {
            let nominal = i * BLOCK_US + 40_000; // folga p/ jitter negativo
            let at = (nominal as i64 + pattern[(i % 8) as usize] * 1000) as u64;
            last = last.max(at); // TCP não reordena
            arr.push((last, i * BLOCK_US));
        }
        let (lo, hi) = run(&arr, 190, &mut jb);
        assert!(lo >= 40 && hi <= 120, "jitter: {lo}..{hi} ms");
        assert_eq!(jb.stats().underruns, 0, "jitter: sem underrun");
        assert_eq!(jb.stats().overrun_samples, 0, "jitter: sem overrun");

        // Rajada: 30 blocos de uma vez → excedente descartado, ocupação
        // limitada a 120 ms, contador de overrun correto.
        let mut jb = JitterBuffer::new(60);
        for i in 0..30u64 {
            jb.push(i * BLOCK_US, &block(1));
        }
        assert_eq!(jb.occupancy_ms(), 120);
        assert_eq!(jb.stats().overrun_samples, (30 * BLOCK - 5_760) as u64);

        // Lacuna: 50 ms faltando → 2400 amostras de silêncio, no lugar certo.
        let mut jb = JitterBuffer::new(40);
        for i in 0..4u64 {
            jb.push(i * BLOCK_US, &block(7));
        }
        jb.push(4 * BLOCK_US + 50_000, &block(7)); // pts esperado: 40 ms; veio 90 ms
        assert_eq!(jb.stats().gap_samples, 2_400);
        let mut out = vec![0i16; 4 * BLOCK + 2_400 + BLOCK];
        jb.pull(&mut out);
        assert!(out[..4 * BLOCK].iter().all(|&s| s == 7));
        assert!(out[4 * BLOCK..4 * BLOCK + 2_400].iter().all(|&s| s == 0));
        assert!(out[4 * BLOCK + 2_400..].iter().all(|&s| s == 7));
        assert_eq!(jb.stats().underruns, 0);

        // Underrun: acaba o dado → zeros e contador; reacumula antes de tocar.
        let mut jb = JitterBuffer::new(40);
        for i in 0..4u64 {
            jb.push(i * BLOCK_US, &block(5));
        }
        let mut out = vec![9i16; 2 * BLOCK];
        jb.pull(&mut out);
        jb.pull(&mut out);
        assert_eq!(jb.stats().underruns, 0, "40 ms puxados de 40 ms");
        jb.pull(&mut out);
        assert_eq!(jb.stats().underruns, 1);
        assert_eq!(jb.stats().underrun_samples, 960);
        jb.pull(&mut out);
        assert_eq!(jb.stats().underruns, 1, "reacumulando: silêncio sem contar");
        assert!(out.iter().all(|&s| s == 0));
    }
}
