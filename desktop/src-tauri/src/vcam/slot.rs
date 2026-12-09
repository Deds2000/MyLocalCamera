//! Fila de um único quadro (o mais recente) com descarte contado.
//!
//! O produtor nunca espera pelo pipe: `push_message` só segura o lock durante a
//! cópia em memória. Se o quadro anterior ainda não foi consumido, ele é
//! substituído e `drops` é incrementado. Memória limitada: 1 buffer no slot +
//! 1 buffer do escritor (trocados por `swap`).

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Condvar, Mutex};
use std::time::{Duration, Instant};

use super::protocol::{FORMAT_NV12, FrameHeader, HEADER_SIZE, write_header};

#[derive(Default)]
struct Inner {
    buf: Vec<u8>,
    fresh: bool,
    /// Instante em que o quadro entrou no slot (relógio monotônico).
    stamp: Option<(Instant, bool)>,
}

#[derive(Default)]
pub struct FrameSlot {
    inner: Mutex<Inner>,
    cv: Condvar,
    drops: AtomicU64,
}

impl FrameSlot {
    pub fn drops(&self) -> u64 {
        self.drops.load(Ordering::Relaxed)
    }

    /// Capacidade atual do buffer do slot (para testes de memória limitada).
    pub fn capacity(&self) -> usize {
        self.inner.lock().map(|g| g.buf.capacity()).unwrap_or(0)
    }

    /// Monta cabeçalho + payload no slot. `nv12` já deve estar compacto e validado.
    pub fn push_message(&self, w: u32, h: u32, seq: u64, pts_us: u64, nv12: &[u8]) {
        self.push_with(w, h, seq, pts_us, |buf| buf.extend_from_slice(nv12));
    }

    pub fn push_with(
        &self,
        w: u32,
        h: u32,
        seq: u64,
        pts_us: u64,
        fill: impl FnOnce(&mut Vec<u8>),
    ) {
        self.push_with_origin(w, h, seq, pts_us, Instant::now(), false, fill);
    }

    /// `origin` = início da latência (recepção, se `from_reception`; senão compose/entrada).
    #[allow(clippy::too_many_arguments)]
    pub fn push_with_origin(
        &self,
        w: u32,
        h: u32,
        seq: u64,
        pts_us: u64,
        origin: Instant,
        from_reception: bool,
        fill: impl FnOnce(&mut Vec<u8>),
    ) {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if g.fresh {
            self.drops.fetch_add(1, Ordering::Relaxed);
        }
        g.buf.clear();
        g.buf.resize(HEADER_SIZE, 0);
        let hdr = FrameHeader {
            w,
            h,
            format: FORMAT_NV12,
            seq,
            pts_us,
        };
        write_header(&mut g.buf[..HEADER_SIZE], &hdr);
        fill(&mut g.buf);
        g.fresh = true;
        g.stamp = Some((origin, from_reception));
        drop(g);
        self.cv.notify_one();
    }

    /// Espera um quadro novo até `timeout`; troca-o para `out` (sem cópia).
    pub fn take(&self, out: &mut Vec<u8>, timeout: Duration) -> bool {
        self.take_stamped(out, timeout).is_some()
    }

    /// Como `take`, devolvendo a origem da latência e se ela é a recepção.
    pub fn take_stamped(&self, out: &mut Vec<u8>, timeout: Duration) -> Option<(Instant, bool)> {
        let g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let (mut g, _) = self
            .cv
            .wait_timeout_while(g, timeout, |i| !i.fresh)
            .unwrap_or_else(|e| e.into_inner());
        if !g.fresh {
            return None;
        }
        std::mem::swap(&mut g.buf, out);
        g.fresh = false;
        Some(g.stamp.take().unwrap_or_else(|| (Instant::now(), false)))
    }

    /// Descarta qualquer quadro pendente (sem contar como descarte por lentidão).
    pub fn clear(&self) {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        g.fresh = false;
    }
}
