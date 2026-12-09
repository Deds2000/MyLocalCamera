//! Estatísticas puras sobre os quadros observados (sem dependência de câmera).
use serde::Serialize;

/// Observação de um quadro: timestamp em unidades de 100 ns e hash do conteúdo.
#[derive(Debug, Clone, Copy)]
pub struct FrameObs {
    pub ts: i64,
    pub hash: u64,
}

/// Distribuição resumida (milissegundos).
#[derive(Debug, Clone, Copy, Default, Serialize, PartialEq)]
pub struct Dist {
    pub p50: f64,
    pub p95: f64,
    pub max: f64,
}

/// Resumo das métricas temporais e de repetição.
#[derive(Debug, Clone, Default, Serialize, PartialEq)]
pub struct Summary {
    pub frames: usize,
    pub fps: f64,
    /// Intervalo entre quadros consecutivos.
    pub delta_ms: Dist,
    /// Jitter = |intervalo - mediana dos intervalos|.
    pub jitter_ms: Dist,
    /// Quadros com conteúdo idêntico ao anterior.
    pub repeats: usize,
    /// Timestamps que retrocedem.
    pub out_of_order: usize,
    /// Intervalos acima do limite de lacuna.
    pub gaps: usize,
    /// Estimativa de quadros perdidos (intervalos > 1,5x o nominal).
    pub dropped_estimate: usize,
}

/// Percentil por ranking mais próximo; `sorted` deve estar ordenado.
pub fn percentile(sorted: &[f64], p: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    let rank = ((p / 100.0) * sorted.len() as f64).ceil() as usize;
    sorted[rank.clamp(1, sorted.len()) - 1]
}

fn dist(values: &[f64]) -> Dist {
    let mut v = values.to_vec();
    v.sort_by(|a, b| a.total_cmp(b));
    Dist {
        p50: percentile(&v, 50.0),
        p95: percentile(&v, 95.0),
        max: v.last().copied().unwrap_or(0.0),
    }
}

/// Calcula o resumo. `gap_ms`: limite de lacuna; `nominal_ms`: intervalo esperado.
pub fn summarize(obs: &[FrameObs], gap_ms: f64, nominal_ms: f64) -> Summary {
    let mut s = Summary {
        frames: obs.len(),
        ..Summary::default()
    };
    if obs.len() < 2 {
        return s;
    }
    let deltas: Vec<f64> = obs
        .windows(2)
        .map(|w| (w[1].ts - w[0].ts) as f64 / 10_000.0)
        .collect();
    s.repeats = obs.windows(2).filter(|w| w[0].hash == w[1].hash).count();
    s.out_of_order = deltas.iter().filter(|d| **d < 0.0).count();
    s.gaps = deltas.iter().filter(|d| **d > gap_ms).count();
    if nominal_ms > 0.0 {
        s.dropped_estimate = deltas
            .iter()
            .filter(|d| **d > 1.5 * nominal_ms)
            .map(|d| ((*d / nominal_ms).round() as usize).saturating_sub(1))
            .sum();
    }
    let span_s = (obs[obs.len() - 1].ts - obs[0].ts) as f64 / 1e7;
    if span_s > 0.0 {
        s.fps = (obs.len() - 1) as f64 / span_s;
    }
    s.delta_ms = dist(&deltas);
    let med = s.delta_ms.p50;
    let dev: Vec<f64> = deltas.iter().map(|d| (d - med).abs()).collect();
    s.jitter_ms = dist(&dev);
    s
}

/// Nome FourCC (ex.: "NV12") a partir do Data1 do GUID de subtipo de vídeo.
pub fn fourcc_name(data1: u32) -> String {
    let b = data1.to_le_bytes();
    if b.iter().all(|c| c.is_ascii_graphic()) {
        b.iter().map(|c| *c as char).collect()
    } else {
        format!("{data1:08X}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn obs(ts_ms: &[f64], hashes: &[u64]) -> Vec<FrameObs> {
        ts_ms
            .iter()
            .zip(hashes)
            .map(|(t, h)| FrameObs { ts: (*t * 10_000.0) as i64, hash: *h })
            .collect()
    }

    #[test]
    fn percentile_ranking() {
        let v = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0];
        assert_eq!(percentile(&v, 50.0), 5.0);
        assert_eq!(percentile(&v, 95.0), 10.0);
        assert_eq!(percentile(&[], 50.0), 0.0);
    }

    #[test]
    fn regular_30fps() {
        let ts: Vec<f64> = (0..31).map(|i| i as f64 * 1000.0 / 30.0).collect();
        let h: Vec<u64> = (0..31).collect();
        let s = summarize(&obs(&ts, &h), 66.0, 33.333);
        assert!((s.fps - 30.0).abs() < 0.01);
        assert!(s.jitter_ms.max < 0.01);
        assert_eq!((s.repeats, s.out_of_order, s.gaps, s.dropped_estimate), (0, 0, 0, 0));
    }

    #[test]
    fn detects_gap_repeats_and_disorder() {
        let ts = [0.0, 33.0, 66.0, 166.0, 150.0, 183.0];
        let h = [1, 1, 1, 2, 3, 3];
        let s = summarize(&obs(&ts, &h), 66.0, 33.333);
        assert_eq!(s.repeats, 3);
        assert_eq!(s.out_of_order, 1);
        assert_eq!(s.gaps, 1);
        assert_eq!(s.dropped_estimate, 2);
        assert!(s.jitter_ms.max > 60.0);
    }

    #[test]
    fn too_few_frames() {
        let s = summarize(&obs(&[0.0], &[1]), 66.0, 33.0);
        assert_eq!(s.frames, 1);
        assert_eq!(s.fps, 0.0);
    }

    #[test]
    fn fourcc() {
        assert_eq!(fourcc_name(0x3231564e), "NV12");
        assert_eq!(fourcc_name(0x00000016), "00000016");
    }
}
