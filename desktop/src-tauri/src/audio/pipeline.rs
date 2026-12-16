//! Receptor: blocos do `lc-server` → jitter buffer (F8-T06). Roda numa
//! tarefa tokio; o callback de saída nunca espera por ela.

use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

use lc_server::audio::AudioBlockReceiver;
use tauri::{AppHandle, Emitter, Manager, Runtime};

use super::{AudioLevelPayload, LEVEL_EVENT, Shared};
use crate::server::{AppState, lock_server};

const LEVEL_INTERVAL: Duration = Duration::from_millis(100);

/// s16le → amostras (sem PCM em log). Bytes sobrando são ignorados.
fn decode_into(bytes: &[u8], out: &mut Vec<i16>) {
    out.clear();
    out.extend(
        bytes
            .as_chunks::<2>()
            .0
            .iter()
            .map(|b| i16::from_le_bytes(*b)),
    );
}

fn push_block(shared: &Shared, pts_us: u64, bytes: &[u8], scratch: &mut Vec<i16>) {
    if !shared.active.load(Ordering::Acquire) {
        return; // sem saída aberta: descarta (nada acumula)
    }
    decode_into(bytes, scratch);
    shared
        .jitter
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .push(pts_us, scratch);
}

/// Pega o receptor do servidor atual (1ª chamada por servidor) e o consome.
pub(crate) fn attach<R: Runtime>(app: &AppHandle<R>) {
    let state = app.state::<AppState>();
    let rx = lock_server(&state)
        .as_mut()
        .and_then(lc_server::ServerHandle::take_audio_blocks);
    if let Some(rx) = rx {
        spawn(app.clone(), rx);
    }
}

fn spawn<R: Runtime>(app: AppHandle<R>, mut rx: AudioBlockReceiver) {
    let audio = app.state::<AppState>().audio.clone();
    tauri::async_runtime::spawn(async move {
        let mut scratch: Vec<i16> = Vec::with_capacity(8192);
        let mut last_level = Instant::now();
        while let Some(block) = rx.recv().await {
            push_block(&audio.shared, block.pts_us, &block.data, &mut scratch);
            if last_level.elapsed() >= LEVEL_INTERVAL {
                last_level = Instant::now();
                if audio.shared.active.load(Ordering::Acquire) {
                    let peak = audio.shared.peak.swap(0, Ordering::Relaxed);
                    let _ = app.emit(LEVEL_EVENT, AudioLevelPayload { peak });
                }
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_little_endian_and_drops_odd_byte() {
        let mut out = Vec::new();
        decode_into(&[0x01, 0x00, 0xFF, 0xFF, 0x7F], &mut out);
        assert_eq!(out, [1, -1]);
    }

    #[test]
    fn inactive_output_discards_blocks() {
        let shared = Shared::new();
        let mut scratch = Vec::new();
        push_block(&shared, 0, &[0u8; 960], &mut scratch);
        assert_eq!(shared.jitter.lock().unwrap().occupancy(), 0);
        shared.active.store(true, Ordering::Release);
        push_block(&shared, 0, &[0u8; 960], &mut scratch);
        assert_eq!(shared.jitter.lock().unwrap().occupancy(), 480);
    }
}
