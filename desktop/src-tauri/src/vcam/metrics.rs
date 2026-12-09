//! Métricas do canal de vídeo da câmera virtual (F4-T11).
//!
//! Definições (relógio monotônico `Instant`, unidade µs):
//! - início = instante de recepção do quadro no desktop (`received` do decoder,
//!   via `preview.rs` → `push_composed`); sem ele, cai para o fim do `compose`
//!   (contado em `origin_compose_frames`, vs. `origin_reception_frames`);
//! - fim = conclusão de `WriteFile` do quadro inteiro. "Entrega" = escrita no
//!   buffer do pipe, **não** a leitura pelo consumidor;
//! - população = quadros escritos com consumidor conectado (só a thread do pipe
//!   grava, e ela só escreve com cliente conectado);
//! - fps = (n-1)/intervalo entre as escritas dentro da janela;
//! - descartes = quadros sobrescritos no slot + falhas de escrita.
//!
//! Hot path: um lock de `Mutex` por quadro, sem alocação (anéis pré-alocados) e
//! sem payload. Percentis: nearest-rank, reaproveitando `crate::metrics`.

use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use crate::metrics::{DurationMicros, monotonic_micros, percentiles};

/// 10 min a 30 fps.
const CAPACITY: usize = 18_000;

#[derive(Clone, Copy, Default)]
struct Sample {
    end_us: u64,
    latency_us: u32,
    /// `u32::MAX` = decodificação desconhecida.
    decoded_us: u32,
    from_reception: bool,
}

struct Ring {
    buf: Vec<Sample>,
    next: usize,
    len: usize,
}

/// Fotografia serializável (sem payload, token ou identificadores).
#[derive(Clone, Copy, Debug, Default, PartialEq, serde::Serialize)]
pub struct VcamMetricsSnapshot {
    pub window_ms: u64,
    /// Amostras (quadros escritos) dentro da janela.
    pub samples: usize,
    pub delivered_total: u64,
    /// `None` se a janela tem menos de 2 quadros ou intervalo nulo.
    pub delivered_fps: Option<f64>,
    pub reception_to_write: Option<DurationMicros>,
    /// Maior latência recepção→escrita na janela (µs).
    pub reception_to_write_max_us: Option<u64>,
    /// Decodificação→escrita (isola o trecho da câmera virtual da latência herdada da F3).
    pub decoded_to_write: Option<DurationMicros>,
    pub decoded_to_write_max_us: Option<u64>,
    pub decoded_samples: usize,
    /// Quadros cuja origem foi a recepção / o compose (reserva), na janela.
    pub origin_reception_frames: usize,
    pub origin_compose_frames: usize,
    pub slot_overwrites: u64,
    pub write_failures: u64,
    /// `slot_overwrites + write_failures`.
    pub drops: u64,
}

pub struct VcamMetrics {
    ring: Mutex<Ring>,
    delivered: AtomicU64,
    write_failures: AtomicU64,
    slot_drops_base: AtomicU64,
}

impl Default for VcamMetrics {
    fn default() -> Self {
        Self::new()
    }
}

impl VcamMetrics {
    pub fn new() -> Self {
        crate::metrics::initialize_clock();
        Self {
            ring: Mutex::new(Ring {
                buf: vec![Sample::default(); CAPACITY],
                next: 0,
                len: 0,
            }),
            delivered: AtomicU64::new(0),
            write_failures: AtomicU64::new(0),
            slot_drops_base: AtomicU64::new(0),
        }
    }

    /// Registra um quadro escrito por inteiro (`start` = entrada no slot, `end` = fim do WriteFile).
    pub fn record_delivery(&self, start: Instant, end: Instant, from_reception: bool) {
        self.record(start, None, end, from_reception);
    }

    /// Como `record_delivery`, com as marcas do slot (inclui o fim da decodificação).
    pub fn record_stamped(&self, stamp: super::slot::Stamp, end: Instant) {
        self.record(stamp.origin, stamp.decoded, end, stamp.from_reception);
    }

    fn record(&self, start: Instant, decoded: Option<Instant>, end: Instant, from_reception: bool) {
        let (Some(end_us), latency) = (monotonic_micros(end), end.saturating_duration_since(start))
        else {
            return;
        };
        let s = Sample {
            end_us,
            latency_us: latency.as_micros().min(u32::MAX as u128) as u32,
            decoded_us: decoded.map_or(u32::MAX, |d| {
                end.saturating_duration_since(d)
                    .as_micros()
                    .min(u32::MAX as u128 - 1) as u32
            }),
            from_reception,
        };
        {
            let mut r = self.ring.lock().unwrap_or_else(|e| e.into_inner());
            let i = r.next;
            r.buf[i] = s;
            r.next = (i + 1) % CAPACITY;
            r.len = (r.len + 1).min(CAPACITY);
        }
        self.delivered.fetch_add(1, Ordering::Relaxed);
    }

    pub fn record_write_failure(&self) {
        self.write_failures.fetch_add(1, Ordering::Relaxed);
    }

    /// Descarta as amostras da janela (nova conexão); totais e descartes seguem.
    pub fn clear_window(&self) {
        let mut r = self.ring.lock().unwrap_or_else(|e| e.into_inner());
        r.next = 0;
        r.len = 0;
    }

    /// Zera tudo; `slot_drops` é o contador atual do slot, que vira a nova base.
    pub fn reset(&self, slot_drops: u64) {
        let mut r = self.ring.lock().unwrap_or_else(|e| e.into_inner());
        r.next = 0;
        r.len = 0;
        self.delivered.store(0, Ordering::Relaxed);
        self.write_failures.store(0, Ordering::Relaxed);
        self.slot_drops_base.store(slot_drops, Ordering::Relaxed);
    }

    /// Pares `[fim_us, latência_us]` (relógio de `monotonic_micros`) dos quadros com origem na
    /// recepção e fim em `[now - window, now]`, em ordem de escrita. Só números (PT-4.03).
    pub fn trace(&self, now: Instant, window: Duration) -> Vec<[u64; 2]> {
        let now_us = monotonic_micros(now).unwrap_or(u64::MAX);
        let from = now_us.saturating_sub(window.as_micros().min(u64::MAX as u128) as u64);
        let r = self.ring.lock().unwrap_or_else(|e| e.into_inner());
        (0..r.len)
            .map(|k| r.buf[(r.next + CAPACITY - r.len + k) % CAPACITY])
            .filter(|s| s.from_reception && s.end_us >= from && s.end_us <= now_us)
            .map(|s| [s.end_us, s.latency_us as u64])
            .collect()
    }

    /// Agrega as amostras com fim em `[now - window, now]`. Aloca (cópia + ordenação).
    pub fn snapshot(&self, now: Instant, slot_drops: u64, window: Duration) -> VcamMetricsSnapshot {
        let now_us = monotonic_micros(now).unwrap_or(u64::MAX);
        let from = now_us.saturating_sub(window.as_micros().min(u64::MAX as u128) as u64);
        let mut lat = Vec::new();
        let mut dec = Vec::new();
        let mut rx = 0usize;
        let (mut first, mut last) = (None, 0u64);
        {
            let r = self.ring.lock().unwrap_or_else(|e| e.into_inner());
            lat.reserve(r.len);
            for k in 0..r.len {
                let s = r.buf[(r.next + CAPACITY - r.len + k) % CAPACITY];
                if s.end_us >= from && s.end_us <= now_us {
                    first.get_or_insert(s.end_us);
                    last = s.end_us;
                    lat.push(s.latency_us as u64);
                    if s.decoded_us != u32::MAX {
                        dec.push(s.decoded_us as u64);
                    }
                    rx += s.from_reception as usize;
                }
            }
        }
        let samples = lat.len();
        let max_us = lat.iter().copied().max();
        let decoded_samples = dec.len();
        let dec_max = dec.iter().copied().max();
        let delivered_fps = first.and_then(|f| {
            (last > f && samples > 1).then(|| (samples - 1) as f64 * 1e6 / (last - f) as f64)
        });
        let slot_overwrites =
            slot_drops.saturating_sub(self.slot_drops_base.load(Ordering::Relaxed));
        let write_failures = self.write_failures.load(Ordering::Relaxed);
        VcamMetricsSnapshot {
            window_ms: window.as_millis().min(u64::MAX as u128) as u64,
            samples,
            delivered_total: self.delivered.load(Ordering::Relaxed),
            delivered_fps,
            reception_to_write: percentiles(&mut lat),
            reception_to_write_max_us: max_us,
            decoded_to_write: percentiles(&mut dec),
            decoded_to_write_max_us: dec_max,
            decoded_samples,
            origin_reception_frames: rx,
            origin_compose_frames: samples - rx,
            slot_overwrites,
            write_failures,
            drops: slot_overwrites + write_failures,
        }
    }
}

#[cfg(test)]
mod tests;
