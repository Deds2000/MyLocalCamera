//! Fila de um único quadro (o mais recente) com descarte contado.
//!
//! Buffers trocados por `swap`, sem cópia dentro do slot: o produtor retira o
//! buffer reserva, preenche **fora do lock** e o troca com o `ready` sob o lock
//! (o antigo vira reserva); o servidor troca o seu buffer com o `ready`. No
//! máximo 3 buffers circulam (ready, reserva, o do servidor). O produtor nunca
//! espera pelo pipe nem por cópia alheia; se o quadro anterior não foi
//! consumido, ele é substituído e `drops` é incrementado. Um único produtor por
//! vez (um segundo concorrente apenas alocaria um buffer novo).

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Condvar, Mutex};
use std::time::{Duration, Instant};

use super::protocol::{FORMAT_NV12, FrameHeader, HEADER_SIZE, write_header};

/// Marcas de tempo do quadro (relógio monotônico).
#[derive(Clone, Copy, Debug)]
pub struct Stamp {
    /// Origem da latência oficial (recepção, se `from_reception`; senão compose/entrada).
    pub origin: Instant,
    /// Fim da decodificação, se conhecido.
    pub decoded: Option<Instant>,
    pub from_reception: bool,
}

#[derive(Default)]
struct Inner {
    ready: Vec<u8>,
    spare: Vec<u8>,
    fresh: bool,
    stamp: Option<Stamp>,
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

    /// Capacidade dos buffers que ficam no slot (ready + reserva), para testes de memória.
    pub fn capacity(&self) -> usize {
        self.inner
            .lock()
            .map(|g| g.ready.capacity() + g.spare.capacity())
            .unwrap_or(0)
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
        let stamp = Stamp {
            origin: Instant::now(),
            decoded: None,
            from_reception: false,
        };
        self.push_with_stamp(w, h, seq, pts_us, stamp, fill);
    }

    pub fn push_with_stamp(
        &self,
        w: u32,
        h: u32,
        seq: u64,
        pts_us: u64,
        stamp: Stamp,
        fill: impl FnOnce(&mut Vec<u8>),
    ) {
        let mut buf =
            std::mem::take(&mut self.inner.lock().unwrap_or_else(|e| e.into_inner()).spare);
        buf.clear();
        buf.resize(HEADER_SIZE, 0);
        let hdr = FrameHeader {
            w,
            h,
            format: FORMAT_NV12,
            seq,
            pts_us,
        };
        write_header(&mut buf[..HEADER_SIZE], &hdr);
        fill(&mut buf);
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if g.fresh {
            self.drops.fetch_add(1, Ordering::Relaxed);
        }
        g.spare = std::mem::replace(&mut g.ready, buf);
        g.fresh = true;
        g.stamp = Some(stamp);
        drop(g);
        self.cv.notify_one();
    }

    /// Espera um quadro novo até `timeout`; troca-o para `out` (sem cópia).
    pub fn take(&self, out: &mut Vec<u8>, timeout: Duration) -> bool {
        self.take_stamped(out, timeout).is_some()
    }

    /// Como `take`, devolvendo as marcas de tempo do quadro.
    pub fn take_stamped(&self, out: &mut Vec<u8>, timeout: Duration) -> Option<Stamp> {
        let g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        let (mut g, _) = self
            .cv
            .wait_timeout_while(g, timeout, |i| !i.fresh)
            .unwrap_or_else(|e| e.into_inner());
        if !g.fresh {
            return None;
        }
        std::mem::swap(&mut g.ready, out);
        g.fresh = false;
        Some(g.stamp.take().unwrap_or(Stamp {
            origin: Instant::now(),
            decoded: None,
            from_reception: false,
        }))
    }

    /// Descarta qualquer quadro pendente (sem contar como descarte por lentidão).
    pub fn clear(&self) {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        g.fresh = false;
    }
}
