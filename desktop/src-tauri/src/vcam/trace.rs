//! Rastro de latência por quadro do canal da câmera virtual (PT-4.03): só números,
//! sem payload. Converte o relógio de `monotonic_micros` para µs de
//! `QueryPerformanceCounter`, o mesmo relógio do `steady_clock` da DLL (MSVC) e do
//! `vcam-probe`, para casar quadros entre processos.

use std::time::{Duration, Instant};

use super::metrics::VcamMetrics;
use crate::metrics::monotonic_micros;

/// Pares `[recepção_qpc_us, escrita_qpc_us]` em ordem de escrita.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize)]
pub struct VcamLatencyTrace {
    pub frames: Vec<[u64; 2]>,
}

/// µs de QPC agora (`floor(contador * 1e6 / frequência)`, como o `steady_clock` do MSVC).
#[cfg(windows)]
fn qpc_us_now() -> Option<u64> {
    use windows::Win32::System::Performance::{QueryPerformanceCounter, QueryPerformanceFrequency};
    let (mut counter, mut freq) = (0i64, 0i64);
    // SAFETY: ponteiros para locais válidos; as funções só escrevem neles.
    unsafe {
        QueryPerformanceCounter(&mut counter).ok()?;
        QueryPerformanceFrequency(&mut freq).ok()?;
    }
    (counter >= 0 && freq > 0).then(|| (counter as u128 * 1_000_000 / freq as u128) as u64)
}

#[cfg(not(windows))]
fn qpc_us_now() -> Option<u64> {
    None
}

/// Rastro dos quadros escritos na janela. `None` se o relógio QPC não estiver disponível.
pub(super) fn build(metrics: &VcamMetrics, window: Duration) -> Option<VcamLatencyTrace> {
    let before = Instant::now();
    let qpc = qpc_us_now()?;
    let after = Instant::now();
    let mid = before + after.saturating_duration_since(before) / 2;
    let offset = qpc as i128 - monotonic_micros(mid)? as i128;
    let frames = metrics
        .trace(after, window)
        .into_iter()
        .filter_map(|[end_us, latency_us]| {
            let write = u64::try_from(end_us as i128 + offset).ok()?;
            Some([write.checked_sub(latency_us)?, write])
        })
        .collect();
    Some(VcamLatencyTrace { frames })
}
