//! Análise pura (sem E/S) do áudio capturado em "CABLE Output": só números.
//! Goertzel por janela de 100 ms, bipes = trechos consecutivos de janelas com
//! o tom alvo dominante, silêncio digital = amostras exatamente zero.

use serde::Serialize;

pub const WINDOW_MS: usize = 100;
/// Tom alvo mínimo (amplitude, 1.0 = fundo de escala) e fração mínima da energia da janela.
pub const MIN_TONE_AMP: f64 = 0.003;
pub const MIN_TONE_RATIO: f64 = 0.5;
/// Salto amostra a amostra (fundo de escala 1.0) contado como descontinuidade.
const BIG_JUMP: f32 = 1.0;

#[derive(Debug, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Analysis {
    pub samples: usize,
    pub peak: f32,
    pub rms: f64,
    /// Frequência dominante (Hz) da energia ativa (janelas fortes), resolução ~2 Hz.
    pub dominant_hz: f64,
    pub windows: usize,
    pub tone_windows: usize,
    pub beep_count: usize,
    /// Início de cada bipe (s desde o primeiro quadro capturado).
    pub beep_starts_s: Vec<f64>,
    pub min_interval_ms: Option<u32>,
    pub median_interval_ms: Option<u32>,
    pub max_interval_ms: Option<u32>,
    /// Maior trecho de zeros exatos no meio da captura (sem o silêncio inicial/final).
    pub longest_digital_silence_ms: u32,
    pub leading_silence_ms: u32,
    pub trailing_silence_ms: u32,
    /// Saltos > fundo de escala/1 entre amostras vizinhas (cliques).
    pub big_jumps: usize,
}

/// Amplitude (1.0 = fundo de escala) do componente em `freq` (Goertzel).
pub fn goertzel_amp(x: &[f32], rate: f64, freq: f64) -> f64 {
    if x.is_empty() {
        return 0.0;
    }
    let w = 2.0 * std::f64::consts::PI * freq / rate;
    let coeff = 2.0 * w.cos();
    let (mut s1, mut s2) = (0.0f64, 0.0f64);
    for &v in x {
        let s = f64::from(v) + coeff * s1 - s2;
        s2 = s1;
        s1 = s;
    }
    let power = s1 * s1 + s2 * s2 - coeff * s1 * s2;
    2.0 * power.max(0.0).sqrt() / x.len() as f64
}

fn mean_square(x: &[f32]) -> f64 {
    x.iter().map(|&v| f64::from(v) * f64::from(v)).sum::<f64>() / x.len().max(1) as f64
}

/// Tom alvo presente na janela? (máximo em f-10/f/f+10 Hz cobre o vazamento de 100 ms.)
fn tone_on(w: &[f32], rate: f64, target: f64) -> bool {
    let amp = [-10.0, 0.0, 10.0]
        .iter()
        .map(|d| goertzel_amp(w, rate, target + d))
        .fold(0.0, f64::max);
    let ms = mean_square(w);
    amp >= MIN_TONE_AMP && ms > 0.0 && (amp * amp / 2.0) / ms >= MIN_TONE_RATIO
}

fn dominant_hz(windows: &[&[f32]], rate: f64) -> f64 {
    if windows.is_empty() {
        return 0.0;
    }
    let sum_power = |f: f64| -> f64 {
        windows
            .iter()
            .map(|w| goertzel_amp(w, rate, f).powi(2))
            .sum()
    };
    let mut best = (100.0, f64::MIN);
    let mut f = 100.0;
    while f <= 4000.0 {
        let p = sum_power(f);
        if p > best.1 {
            best = (f, p);
        }
        f += 20.0;
    }
    let mut refined = best;
    let mut f = best.0 - 20.0;
    while f <= best.0 + 20.0 {
        let p = sum_power(f);
        if p > refined.1 {
            refined = (f, p);
        }
        f += 2.0;
    }
    refined.0
}

/// (silêncio inicial, maior interno, final) em amostras de zeros exatos.
fn silence_runs(x: &[f32]) -> (usize, usize, usize) {
    let Some(first) = x.iter().position(|&v| v != 0.0) else {
        return (0, x.len(), 0); // tudo zero: a captura inteira é buraco
    };
    let last = x.iter().rposition(|&v| v != 0.0).unwrap_or(first);
    let (mut longest, mut run) = (0usize, 0usize);
    for &v in &x[first..=last] {
        if v == 0.0 {
            run += 1;
            longest = longest.max(run);
        } else {
            run = 0;
        }
    }
    (first, longest, x.len() - 1 - last)
}

fn to_ms(samples: usize, rate: f64) -> u32 {
    (samples as f64 * 1000.0 / rate).round() as u32
}

pub fn analyze(x: &[f32], rate: u32, target_hz: f64) -> Analysis {
    let rate_f = f64::from(rate);
    let win = (rate as usize * WINDOW_MS / 1000).max(1);
    let chunks: Vec<&[f32]> = x.chunks_exact(win).collect();
    let on: Vec<bool> = chunks
        .iter()
        .map(|w| tone_on(w, rate_f, target_hz))
        .collect();
    // Bipes: trechos de janelas "on" (lacuna de 1 janela é fundida), >= 2 janelas.
    let mut beeps: Vec<(usize, usize)> = Vec::new();
    let mut i = 0;
    while i < on.len() {
        if !on[i] {
            i += 1;
            continue;
        }
        let start = i;
        let mut end = i;
        while end + 1 < on.len() && (on[end + 1] || (end + 2 < on.len() && on[end + 2])) {
            end += 1;
        }
        if end - start + 1 >= 2 {
            beeps.push((start, end));
        }
        i = end + 1;
    }
    let starts: Vec<f64> = beeps.iter().map(|b| (b.0 * win) as f64 / rate_f).collect();
    let mut intervals: Vec<u32> = starts
        .windows(2)
        .map(|p| ((p[1] - p[0]) * 1000.0).round() as u32)
        .collect();
    intervals.sort_unstable();
    let max_ms = chunks.iter().map(|w| mean_square(w)).fold(0.0, f64::max);
    let strong: Vec<&[f32]> = chunks
        .iter()
        .copied()
        .filter(|w| max_ms > 0.0 && mean_square(w) >= 0.25 * max_ms)
        .collect();
    let (lead, longest, trail) = silence_runs(x);
    Analysis {
        samples: x.len(),
        peak: x.iter().fold(0.0, |m, v| m.max(v.abs())),
        rms: mean_square(x).sqrt(),
        dominant_hz: dominant_hz(&strong, rate_f),
        windows: chunks.len(),
        tone_windows: on.iter().filter(|&&b| b).count(),
        beep_count: beeps.len(),
        beep_starts_s: starts
            .iter()
            .map(|s| (s * 1000.0).round() / 1000.0)
            .collect(),
        min_interval_ms: intervals.first().copied(),
        median_interval_ms: intervals.get(intervals.len() / 2).copied(),
        max_interval_ms: intervals.last().copied(),
        longest_digital_silence_ms: to_ms(longest, rate_f),
        leading_silence_ms: to_ms(lead, rate_f),
        trailing_silence_ms: to_ms(trail, rate_f),
        big_jumps: x
            .windows(2)
            .filter(|p| (p[1] - p[0]).abs() > BIG_JUMP)
            .count(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const R: u32 = 48_000;

    fn noise(n: usize, amp: f32) -> Vec<f32> {
        let mut s = 12345u32;
        (0..n)
            .map(|_| {
                s = s.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                ((s >> 8) as f32 / 8_388_608.0 - 1.0) * amp
            })
            .collect()
    }

    fn beeps(secs: usize, hz: f64, amp: f32) -> Vec<f32> {
        let mut x = noise(R as usize * secs, 0.002);
        for k in 0..secs {
            for n in 0..(R as usize * 3 / 10) {
                let i = k * R as usize + R as usize / 4 + n; // início em 250 ms
                x[i] +=
                    amp * (2.0 * std::f64::consts::PI * hz * n as f64 / f64::from(R)).sin() as f32;
            }
        }
        x
    }

    #[test]
    fn goertzel_measures_amplitude() {
        let x: Vec<f32> = (0..4800)
            .map(|n| 0.5 * (2.0 * std::f32::consts::PI * 1000.0 * n as f32 / 48_000.0).sin())
            .collect();
        assert!((goertzel_amp(&x, 48_000.0, 1000.0) - 0.5).abs() < 0.01);
        assert!(goertzel_amp(&x, 48_000.0, 2500.0) < 0.01);
    }

    #[test]
    fn detects_ten_one_second_beeps() {
        let a = analyze(&beeps(10, 1000.0, 0.3), R, 1000.0);
        assert_eq!(a.beep_count, 10, "{a:?}");
        assert!((a.dominant_hz - 1000.0).abs() <= 4.0, "{}", a.dominant_hz);
        let (lo, hi) = (a.min_interval_ms.unwrap(), a.max_interval_ms.unwrap());
        assert!(lo >= 900 && hi <= 1100, "{lo} {hi}");
        assert_eq!(a.longest_digital_silence_ms, 0);
    }

    #[test]
    fn missing_beep_widens_interval() {
        let mut x = beeps(10, 1000.0, 0.3);
        for v in &mut x[R as usize * 4..R as usize * 5] {
            *v = 0.002; // apaga o bipe do 5º segundo
        }
        let a = analyze(&x, R, 1000.0);
        assert_eq!(a.beep_count, 9);
        assert!(a.max_interval_ms.unwrap() >= 1900);
    }

    #[test]
    fn wrong_frequency_is_not_a_beep_and_dominant_follows() {
        let a = analyze(&beeps(6, 1500.0, 0.3), R, 1000.0);
        assert_eq!(a.beep_count, 0);
        assert!((a.dominant_hz - 1500.0).abs() <= 4.0, "{}", a.dominant_hz);
    }

    #[test]
    fn noise_only_has_no_beeps() {
        let a = analyze(&noise(R as usize * 5, 0.05), R, 1000.0);
        assert_eq!(a.beep_count, 0);
        assert!(a.peak <= 0.05 + 1e-6);
    }

    #[test]
    fn digital_silence_ignores_edges() {
        let mut x = vec![0.0f32; 4800];
        x.extend(noise(24_000, 0.1));
        x.extend(vec![0.0f32; 12_000]); // 250 ms internos
        x.extend(noise(24_000, 0.1));
        x.extend(vec![0.0f32; 2400]);
        let a = analyze(&x, R, 1000.0);
        assert_eq!(a.leading_silence_ms, 100);
        assert_eq!(a.longest_digital_silence_ms, 250);
        assert_eq!(a.trailing_silence_ms, 50);
    }

    #[test]
    fn counts_jumps() {
        let x = [0.0, 0.9, -0.9, 0.0, 0.1];
        let a = analyze(&x, R, 1000.0);
        assert_eq!(a.big_jumps, 1); // só 0.9 -> -0.9 passa de 1.0
    }
}
