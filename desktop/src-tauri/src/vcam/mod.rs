//! Servidor Rust do canal da câmera virtual (F4-T04): named pipe local com DACL
//! (ADR 0003), contagem de consumidores e envio NV12 a 30 fps só com consumidor.
//!
//! Fonte de quadros: `push_frame`/`push_frame_strided` recebem o canvas NV12
//! já composto (o `compose` de `src/compose` continua sendo a única regra de
//! rotação/espelho/letterbox). A ligação ao produtor de preview fica para F4-T05/T06.
#![cfg(windows)]

pub mod metrics;
pub mod pattern;
pub mod protocol;
pub mod sec;
mod server;
pub mod slot;
#[cfg(test)]
mod tests;
pub mod trace;

use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use slot::FrameSlot;

/// Instância global (iniciada no app, melhor esforço); lida pelo preview.
static GLOBAL: Mutex<Option<Arc<Vcam>>> = Mutex::new(None);

pub fn global() -> Option<Arc<Vcam>> {
    GLOBAL.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

/// Inicia o servidor global no pipe de produção; falha devolve só um código.
pub fn start_global() -> Result<(), String> {
    let v = Vcam::start_default()?;
    *GLOBAL.lock().unwrap_or_else(|e| e.into_inner()) = Some(v);
    Ok(())
}

pub fn stop_global() {
    let v = GLOBAL.lock().unwrap_or_else(|e| e.into_inner()).take();
    if let Some(v) = v {
        v.stop();
    }
}

/// Nome do pipe de produção.
pub const PIPE_NAME: &str = r"\\.\pipe\LocalCamera";

/// Estado compartilhado, legível pela UI (F4-T05) sem bloqueio.
pub(crate) struct VcamShared {
    pub slot: FrameSlot,
    pub consumers: AtomicU32,
    pub frames_sent: AtomicU64,
    pub metrics: metrics::VcamMetrics,
    pub seq: AtomicU64,
    pub stop: AtomicBool,
}

/// Fotografia do estado para a UI.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct VcamStatus {
    pub running: bool,
    pub consumers: u32,
    pub in_use: bool,
    pub frames_sent: u64,
    pub frames_dropped: u64,
}

pub struct Vcam {
    shared: Arc<VcamShared>,
    cell: server::HandleCell,
    threads: Mutex<Vec<std::thread::JoinHandle<()>>>,
    running: AtomicBool,
    started: Instant,
}

impl Vcam {
    /// Cria e inicia o servidor no pipe `name`. Erros são códigos (`pipe_create_failed:<win32>`).
    pub fn start(name: &str) -> Result<Arc<Self>, String> {
        let shared = Arc::new(VcamShared {
            slot: FrameSlot::default(),
            consumers: AtomicU32::new(0),
            frames_sent: AtomicU64::new(0),
            metrics: metrics::VcamMetrics::new(),
            seq: AtomicU64::new(0),
            stop: AtomicBool::new(false),
        });
        let cell: server::HandleCell = Arc::default();
        let t = server::spawn(name, shared.clone(), cell.clone())?;
        Ok(Arc::new(Self {
            shared,
            cell,
            threads: Mutex::new(vec![t]),
            running: AtomicBool::new(true),
            started: Instant::now(),
        }))
    }

    pub fn start_default() -> Result<Arc<Self>, String> {
        Self::start(PIPE_NAME)
    }

    pub fn consumers(&self) -> u32 {
        self.shared.consumers.load(Ordering::Acquire)
    }

    pub fn status(&self) -> VcamStatus {
        let consumers = self.consumers();
        VcamStatus {
            running: self.running.load(Ordering::Acquire),
            consumers,
            in_use: consumers > 0,
            frames_sent: self.shared.frames_sent.load(Ordering::Relaxed),
            frames_dropped: self.shared.slot.drops(),
        }
    }

    /// Métricas agregadas do canal sobre a janela `window` (alocação só aqui, fora do hot path).
    pub fn metrics_snapshot(&self, window: Duration) -> metrics::VcamMetricsSnapshot {
        self.shared
            .metrics
            .snapshot(Instant::now(), self.shared.slot.drops(), window)
    }

    /// Rastro por quadro (recepção/escrita em µs de QPC) da janela `window` (PT-4.03).
    pub fn latency_trace(&self, window: Duration) -> Option<trace::VcamLatencyTrace> {
        trace::build(&self.shared.metrics, window)
    }

    /// Zera as métricas (início de uma coleta; o contador de descartes do slot não é zerado).
    pub fn reset_metrics(&self) {
        self.shared.metrics.reset(self.shared.slot.drops());
    }

    fn pts_us(&self) -> u64 {
        self.started.elapsed().as_micros() as u64
    }

    /// Entrega um canvas NV12 compacto. Nunca bloqueia no pipe. Sem consumidor o
    /// quadro é ignorado (não conta como descarte). `false` se as dimensões não casam.
    pub fn push_frame(&self, nv12: &[u8], w: u32, h: u32, pts_us: u64) -> bool {
        self.push_frame_origin(nv12, w, h, pts_us, None)
    }

    fn push_frame_origin(
        &self,
        nv12: &[u8],
        w: u32,
        h: u32,
        pts_us: u64,
        stamp: Option<slot::Stamp>,
    ) -> bool {
        let fallback = Instant::now();
        if protocol::nv12_len(w, h) != Some(nv12.len()) {
            return false;
        }
        if self.consumers() == 0 {
            return true;
        }
        let seq = self.shared.seq.fetch_add(1, Ordering::Relaxed);
        let stamp = stamp.unwrap_or(slot::Stamp {
            origin: fallback,
            decoded: None,
            from_reception: false,
        });
        self.shared
            .slot
            .push_with_stamp(w, h, seq, pts_us, stamp, |buf| buf.extend_from_slice(nv12));
        true
    }

    /// Entrega o canvas composto 1920x1080 com o relógio interno como pts.
    /// `received` = instante de recepção do quadro no desktop (se conhecido);
    /// `composed_at` = fim do compose (origem de reserva da latência).
    pub fn push_composed(
        &self,
        nv12: &[u8],
        w: u32,
        h: u32,
        received: Option<Instant>,
        decoded: Option<Instant>,
        composed_at: Instant,
    ) -> bool {
        self.push_frame_origin(
            nv12,
            w,
            h,
            self.pts_us(),
            Some(slot::Stamp {
                origin: received.unwrap_or(composed_at),
                decoded,
                from_reception: received.is_some(),
            }),
        )
    }

    /// Como `push_frame`, para NV12 com stride (linhas alinhadas); compacta ao enviar.
    pub fn push_frame_strided(
        &self,
        nv12: &[u8],
        w: u32,
        h: u32,
        stride: usize,
        pts_us: u64,
    ) -> bool {
        if protocol::nv12_len(w, h).is_none()
            || stride < w as usize
            || nv12.len() < stride * h as usize * 3 / 2
        {
            return false;
        }
        if self.consumers() == 0 {
            return true;
        }
        let seq = self.shared.seq.fetch_add(1, Ordering::Relaxed);
        self.shared.slot.push_with(w, h, seq, pts_us, |buf| {
            protocol::append_nv12_strided(buf, nv12, w, h, stride);
        });
        true
    }

    /// Gera o padrão sintético a 30 fps, só enquanto houver consumidor.
    pub fn start_test_pattern(self: &Arc<Self>, w: u32, h: u32) {
        let me = self.clone();
        let t = std::thread::Builder::new()
            .name("vcam-pattern".into())
            .spawn(move || {
                let tick = Duration::from_micros(protocol::TICK_US);
                let mut next = Instant::now();
                let mut buf = Vec::new();
                while !me.shared.stop.load(Ordering::Acquire) {
                    next += tick;
                    if me.consumers() > 0 {
                        buf.clear();
                        pattern::fill_pattern(
                            &mut buf,
                            w,
                            h,
                            me.shared.seq.load(Ordering::Relaxed),
                        );
                        me.push_frame(&buf, w, h, me.pts_us());
                    }
                    let now = Instant::now();
                    if next > now {
                        std::thread::sleep(next - now);
                    } else {
                        next = now;
                    }
                }
            });
        if let Ok(t) = t {
            self.threads
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .push(t);
        }
    }

    /// Para o servidor, cancela E/S pendente e aguarda as threads (prazo de 3 s).
    pub fn stop(&self) {
        if !self.running.swap(false, Ordering::AcqRel) {
            return;
        }
        self.shared.stop.store(true, Ordering::Release);
        let mut ts = std::mem::take(&mut *self.threads.lock().unwrap_or_else(|e| e.into_inner()));
        let deadline = Instant::now() + Duration::from_secs(3);
        while ts.iter().any(|t| !t.is_finished()) && Instant::now() < deadline {
            server::cancel_io(&self.cell);
            std::thread::sleep(Duration::from_millis(5));
        }
        for t in ts.drain(..) {
            if t.is_finished() {
                let _ = t.join();
            }
        }
    }
}

impl Drop for Vcam {
    fn drop(&mut self) {
        self.stop();
    }
}
