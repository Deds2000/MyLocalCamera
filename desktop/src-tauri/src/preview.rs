mod frame;
mod latency;
mod queue;
#[cfg(test)]
mod tests;

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use tauri::State;
use tauri::ipc::{Channel, InvokeResponseBody};

use crate::compose::Fit;
use crate::decode::DecodedFrame;
use crate::metrics::{FrameTimes, LatencyReport};
use latency::PreviewLatency;

pub use frame::PreviewProcessor;
pub use queue::{PREVIEW_QUEUE_CAPACITY, PreviewQueue};

pub const PREVIEW_WIDTH: usize = 960;
pub const PREVIEW_HEIGHT: usize = 540;
pub const PREVIEW_FRAME_HEADER_BYTES: usize = 12;
const PREVIEW_FRAME_HEADER_MAGIC: &[u8; 4] = b"LCF3";
const MIN_FRAME_INTERVAL: Duration = Duration::from_micros(33_333);

pub struct PreviewFrame {
    pub session_id: String,
    pub stream: u8,
    pub rotation_hint: u16,
    pub user_rotation: u16,
    pub mirror: bool,
    pub frame: DecodedFrame,
}

/// F10-T11: geometria do último quadro entregue à UI, para mapear toque -> quadro codificado.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PreviewGeometry {
    pub frame_width: u32,
    pub frame_height: u32,
    /// Giro horário total (`rotationHint` + rotação do usuário) aplicado no compose.
    pub rotation_total: u16,
    pub mirror: bool,
    pub cover: bool,
}

struct PreviewControl {
    geometry: Mutex<Option<PreviewGeometry>>,
    gate: Mutex<()>,
    latency: Mutex<PreviewLatency>,
    active: AtomicBool,
    paused: AtomicBool,
    generation: AtomicU64,
    pause_epoch: AtomicU64,
    user_rotation: AtomicU64,
    mirror: AtomicBool,
    presentation_override: AtomicBool,
    /// F6-T05: ajuste da saída no PC (true = Preencher/cover; false = Conter/contain).
    cover: AtomicBool,
}

struct QueuedPreviewFrame {
    frame: Arc<PreviewFrame>,
    pause_epoch: u64,
    timing: Option<(Instant, Instant)>,
}

/// Owns the Rust preview pump and serializes publication with lifecycle changes.
pub struct PreviewState {
    queue: Arc<PreviewQueue<QueuedPreviewFrame>>,
    control: Arc<PreviewControl>,
}

impl PreviewState {
    pub fn new() -> Self {
        crate::metrics::initialize_clock();
        Self {
            queue: Arc::new(PreviewQueue::new(PREVIEW_QUEUE_CAPACITY)),
            control: Arc::new(PreviewControl {
                geometry: Mutex::new(None),
                gate: Mutex::new(()),
                latency: Mutex::new(PreviewLatency::default()),
                active: AtomicBool::new(false),
                paused: AtomicBool::new(false),
                generation: AtomicU64::new(0),
                pause_epoch: AtomicU64::new(0),
                user_rotation: AtomicU64::new(0),
                mirror: AtomicBool::new(false),
                presentation_override: AtomicBool::new(false),
                cover: AtomicBool::new(false),
            }),
        }
    }

    pub fn publish(&self, frame: PreviewFrame) {
        self.publish_timed(frame, None);
    }

    pub(crate) fn publish_timed(&self, frame: PreviewFrame, timing: Option<(Instant, Instant)>) {
        let _gate = lock_gate(&self.control);
        if !self.control.active.load(Ordering::Acquire)
            || self.control.paused.load(Ordering::Acquire)
        {
            return;
        }
        let mut frame = frame;
        // F6-T04: o valor local é um *override*, não uma soma. Somar faria o
        // `STATE` devolvido pelo celular desfazer o efeito (true ^ true = false)
        // assim que ele chegasse; enquanto há override, ele substitui o do quadro.
        if self.control.presentation_override.load(Ordering::Acquire) {
            frame.user_rotation = self.control.user_rotation.load(Ordering::Acquire) as u16;
            frame.mirror = self.control.mirror.load(Ordering::Acquire);
        }
        let pause_epoch = self.control.pause_epoch.load(Ordering::Acquire);
        self.queue.push(QueuedPreviewFrame {
            frame: Arc::new(frame),
            pause_epoch,
            timing,
        });
    }

    pub fn set_presentation(&self, mirror: bool, rotation: u16) -> bool {
        if !matches!(rotation, 0 | 90 | 180 | 270) {
            return false;
        }
        let _gate = lock_gate(&self.control);
        self.control.mirror.store(mirror, Ordering::Release);
        self.control
            .user_rotation
            .store(u64::from(rotation), Ordering::Release);
        self.control
            .presentation_override
            .store(true, Ordering::Release);
        true
    }

    /// Volta a usar o espelho/rotação que vêm no quadro (valores do `STATE`).
    pub fn clear_presentation(&self) {
        let _gate = lock_gate(&self.control);
        self.control
            .presentation_override
            .store(false, Ordering::Release);
    }

    /// F6-T05: ajuste da saída (Preencher/cover vs Conter/contain); só PC, sem STATE.
    pub fn set_cover(&self, cover: bool) {
        self.control.cover.store(cover, Ordering::Release);
    }

    /// Geometria do último quadro entregue (None sem transmissão/pausado/parado).
    pub fn geometry(&self) -> Option<PreviewGeometry> {
        *lock_geometry(&self.control)
    }

    pub fn start(&self, channel: Channel<InvokeResponseBody>) {
        let generation;
        {
            let _gate = lock_gate(&self.control);
            self.control.active.store(false, Ordering::Release);
            generation = self.control.generation.fetch_add(1, Ordering::AcqRel) + 1;
            self.queue.clear();
            *lock_geometry(&self.control) = None;
            lock_latency(&self.control).reset(generation, self.queue.dropped());
            self.queue.wake();
            self.control.pause_epoch.fetch_add(1, Ordering::AcqRel);
            self.control.paused.store(false, Ordering::Release);
            self.control.active.store(true, Ordering::Release);
        }

        let queue = Arc::clone(&self.queue);
        let control = Arc::clone(&self.control);
        tauri::async_runtime::spawn_blocking(move || {
            preview_loop(channel, queue, control, generation)
        });
    }

    pub fn pause(&self) {
        let _gate = lock_gate(&self.control);
        self.control.paused.store(true, Ordering::Release);
        self.control.pause_epoch.fetch_add(1, Ordering::AcqRel);
        *lock_geometry(&self.control) = None;
        self.queue.clear();
    }

    pub fn resume(&self) {
        let _gate = lock_gate(&self.control);
        self.control.paused.store(false, Ordering::Release);
    }

    pub fn stop(&self) {
        let _gate = lock_gate(&self.control);
        self.control.active.store(false, Ordering::Release);
        self.control.generation.fetch_add(1, Ordering::AcqRel);
        *lock_geometry(&self.control) = None;
        self.queue.clear();
        self.queue.wake();
    }

    /// Number of preview frames discarded by the bounded pump queue.
    pub fn dropped_frames(&self) -> u64 {
        self.queue.dropped()
    }

    pub(crate) fn latency_report(&self) -> LatencyReport {
        let (mut tracker, drops) = lock_latency(&self.control).snapshot(self.queue.dropped());
        tracker.report(Instant::now(), drops)
    }
}

impl Default for PreviewState {
    fn default() -> Self {
        Self::new()
    }
}

impl Drop for PreviewState {
    fn drop(&mut self) {
        self.stop();
    }
}

fn lock_gate(control: &PreviewControl) -> MutexGuard<'_, ()> {
    control
        .gate
        .lock()
        .unwrap_or_else(|poison| poison.into_inner())
}

fn lock_geometry(control: &PreviewControl) -> MutexGuard<'_, Option<PreviewGeometry>> {
    control
        .geometry
        .lock()
        .unwrap_or_else(|poison| poison.into_inner())
}

fn lock_latency(control: &PreviewControl) -> MutexGuard<'_, PreviewLatency> {
    control
        .latency
        .lock()
        .unwrap_or_else(|poison| poison.into_inner())
}

fn preview_loop(
    channel: Channel<InvokeResponseBody>,
    queue: Arc<PreviewQueue<QueuedPreviewFrame>>,
    control: Arc<PreviewControl>,
    expected_generation: u64,
) {
    let mut processor = PreviewProcessor::new();
    // Limitador de taxa GCRA (horário teórico da próxima entrega). Só segura
    // fontes acima de 30 fps; não impõe fase. O sono relativo ao envio derrubava
    // a cadência a ~29,7 fps, e um prazo absoluto travava numa fase arbitrária,
    // somando até um período de espera na fila a cada quadro (F4-T11/T12).
    let mut theoretical: Option<Instant> = None;
    while let Some(queued) = queue.wait_pop(&control.generation, expected_generation) {
        if !is_current(&control, expected_generation, queued.pause_epoch) {
            if control.generation.load(Ordering::Acquire) != expected_generation {
                break;
            }
            continue;
        }
        let frame = &queued.frame;
        // F6-T05: o ajuste da saída (Conter/Preencher) é local do PC; lê o
        // valor mais recente a cada quadro para aplicar na hora.
        let cover = control.cover.load(Ordering::Acquire);
        processor.set_fit(if cover { Fit::Cover } else { Fit::Contain });
        let (mut bytes, composed) = match processor.encode_frame_timed(frame, queued.timing) {
            Ok((bytes, composed)) => (bytes.to_vec(), composed),
            Err(error) => {
                tracing::debug!(
                    session_id = %frame.session_id,
                    stream = frame.stream,
                    pts_us = frame.frame.pts_us,
                    error = %error,
                    "preview frame skipped"
                );
                continue;
            }
        };
        if let Ok(rotation_total) =
            crate::compose::total_rotation(frame.rotation_hint, frame.user_rotation)
        {
            *lock_geometry(&control) = Some(PreviewGeometry {
                frame_width: frame.frame.width,
                frame_height: frame.frame.height,
                rotation_total,
                mirror: frame.mirror,
                cover,
            });
        }
        // Pace the completed encode against the previous delivery. Sleeping
        // before encoding added the full encode cost to every 33 ms interval.
        if let Some(remaining) = rate_limit_delay(theoretical, Instant::now()) {
            std::thread::sleep(remaining);
        }
        if !is_current(&control, expected_generation, queued.pause_epoch) {
            if control.generation.load(Ordering::Acquire) != expected_generation {
                break;
            }
            continue;
        }
        prepend_timing_header(
            &mut bytes,
            queued
                .timing
                .and_then(|(received, _)| crate::metrics::monotonic_micros(received)),
        );
        // Pace from dispatch, since the channel's return time is not a delivery timestamp.
        let sent_at = Instant::now();
        if channel.send(InvokeResponseBody::Raw(bytes)).is_err() {
            break;
        }
        theoretical = Some(rate_limit_advance(theoretical, sent_at));
        if let Some((received, decoded)) = queued.timing {
            lock_latency(&control).record(
                expected_generation,
                &frame.session_id,
                queue.dropped(),
                FrameTimes {
                    received,
                    decoded,
                    composed,
                    jpeg_sent: sent_at,
                },
            );
        }
    }
    let _gate = lock_gate(&control);
    if control.generation.load(Ordering::Acquire) == expected_generation {
        control.active.store(false, Ordering::Release);
    }
}

fn prepend_timing_header(bytes: &mut Vec<u8>, received_at_us: Option<u64>) {
    let jpeg_len = bytes.len();
    bytes.reserve(PREVIEW_FRAME_HEADER_BYTES);
    bytes.resize(jpeg_len + PREVIEW_FRAME_HEADER_BYTES, 0);
    bytes.copy_within(0..jpeg_len, PREVIEW_FRAME_HEADER_BYTES);
    bytes[..4].copy_from_slice(PREVIEW_FRAME_HEADER_MAGIC);
    bytes[4..PREVIEW_FRAME_HEADER_BYTES]
        .copy_from_slice(&received_at_us.unwrap_or(u64::MAX).to_le_bytes());
}

fn is_current(control: &PreviewControl, generation: u64, pause_epoch: u64) -> bool {
    let _gate = lock_gate(control);
    control.active.load(Ordering::Acquire)
        && !control.paused.load(Ordering::Acquire)
        && control.generation.load(Ordering::Acquire) == generation
        && control.pause_epoch.load(Ordering::Acquire) == pause_epoch
}

/// Tolerância do GCRA: aceita um quadro adiantado em até um período (jitter da
/// fonte) sem dormir; a taxa média continua limitada a 1/`MIN_FRAME_INTERVAL`.
const RATE_LIMIT_TOLERANCE: Duration = MIN_FRAME_INTERVAL;

/// Espera necessária antes de entregar, ou `None` se o quadro pode sair já.
fn rate_limit_delay(theoretical: Option<Instant>, now: Instant) -> Option<Duration> {
    let earliest = theoretical?.checked_sub(RATE_LIMIT_TOLERANCE)?;
    let wait = earliest.saturating_duration_since(now);
    (!wait.is_zero()).then_some(wait)
}

/// Novo horário teórico depois de uma entrega em `sent_at`.
fn rate_limit_advance(theoretical: Option<Instant>, sent_at: Instant) -> Instant {
    theoretical.map_or(sent_at, |t| t.max(sent_at)) + MIN_FRAME_INTERVAL
}

#[tauri::command(rename_all = "camelCase")]
pub(crate) fn start_preview(
    on_frame: Channel<InvokeResponseBody>,
    state: State<'_, PreviewState>,
) -> Result<(), String> {
    state.start(on_frame);
    Ok(())
}

#[tauri::command]
pub(crate) fn pause_preview(state: State<'_, PreviewState>) {
    state.pause();
}

#[tauri::command]
pub(crate) fn resume_preview(state: State<'_, PreviewState>) {
    state.resume();
}

#[tauri::command]
pub(crate) fn stop_preview(state: State<'_, PreviewState>) {
    state.stop();
}

#[tauri::command(rename_all = "camelCase")]
pub(crate) fn set_preview_presentation(
    mirror: bool,
    rotation: u16,
    state: State<'_, PreviewState>,
) -> Result<(), String> {
    state
        .set_presentation(mirror, rotation)
        .then_some(())
        .ok_or_else(|| "invalid preview presentation".to_owned())
}

#[tauri::command]
pub(crate) fn clear_preview_presentation(state: State<'_, PreviewState>) {
    state.clear_presentation();
}

/// F6-T05: ajuste da saída da prévia no PC (`contain`/`cover`); não vai ao celular.
#[tauri::command(rename_all = "camelCase")]
pub(crate) fn set_output_fit(fit: String, state: State<'_, PreviewState>) -> Result<(), String> {
    match fit.as_str() {
        "contain" => state.set_cover(false),
        "cover" => state.set_cover(true),
        _ => return Err("invalid".to_owned()),
    }
    Ok(())
}

/// F10-T11: geometria do último quadro da prévia (None se não há quadro atual).
#[tauri::command]
pub(crate) fn get_preview_geometry(state: State<'_, PreviewState>) -> Option<PreviewGeometry> {
    state.geometry()
}
