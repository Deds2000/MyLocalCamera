mod frame;
mod queue;
#[cfg(test)]
mod tests;

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use tauri::State;
use tauri::ipc::{Channel, InvokeResponseBody};

use crate::decode::DecodedFrame;

pub use frame::PreviewProcessor;
pub use queue::{PREVIEW_QUEUE_CAPACITY, PreviewQueue};

pub const PREVIEW_WIDTH: usize = 960;
pub const PREVIEW_HEIGHT: usize = 540;
const MIN_FRAME_INTERVAL: Duration = Duration::from_micros(33_333);

pub struct PreviewFrame {
    pub session_id: String,
    pub stream: u8,
    pub rotation_hint: u16,
    pub user_rotation: u16,
    pub mirror: bool,
    pub frame: DecodedFrame,
}

struct PreviewControl {
    gate: Mutex<()>,
    active: AtomicBool,
    paused: AtomicBool,
    generation: AtomicU64,
    pause_epoch: AtomicU64,
    user_rotation: AtomicU64,
    mirror: AtomicBool,
}

struct QueuedPreviewFrame {
    frame: Arc<PreviewFrame>,
    pause_epoch: u64,
}

/// Owns the Rust preview pump and serializes publication with lifecycle changes.
pub struct PreviewState {
    queue: Arc<PreviewQueue<QueuedPreviewFrame>>,
    control: Arc<PreviewControl>,
}

impl PreviewState {
    pub fn new() -> Self {
        Self {
            queue: Arc::new(PreviewQueue::new(PREVIEW_QUEUE_CAPACITY)),
            control: Arc::new(PreviewControl {
                gate: Mutex::new(()),
                active: AtomicBool::new(false),
                paused: AtomicBool::new(false),
                generation: AtomicU64::new(0),
                pause_epoch: AtomicU64::new(0),
                user_rotation: AtomicU64::new(0),
                mirror: AtomicBool::new(false),
            }),
        }
    }

    pub fn publish(&self, frame: PreviewFrame) {
        let _gate = lock_gate(&self.control);
        if !self.control.active.load(Ordering::Acquire)
            || self.control.paused.load(Ordering::Acquire)
        {
            return;
        }
        let mut frame = frame;
        let local_rotation = self.control.user_rotation.load(Ordering::Acquire) as u16;
        let local_mirror = self.control.mirror.load(Ordering::Acquire);
        frame.user_rotation = (frame.user_rotation + local_rotation) % 360;
        frame.mirror ^= local_mirror;
        let pause_epoch = self.control.pause_epoch.load(Ordering::Acquire);
        self.queue.push(QueuedPreviewFrame {
            frame: Arc::new(frame),
            pause_epoch,
        });
    }

    pub fn set_presentation(&self, mirror: bool, rotation: u16) -> bool {
        if !matches!(rotation, 0 | 90 | 180 | 270) {
            return false;
        }
        let _gate = lock_gate(&self.control);
        let changed = self.control.mirror.load(Ordering::Acquire) != mirror
            || self.control.user_rotation.load(Ordering::Acquire) != u64::from(rotation);
        self.control.mirror.store(mirror, Ordering::Release);
        self.control
            .user_rotation
            .store(u64::from(rotation), Ordering::Release);
        if changed {
            self.control.pause_epoch.fetch_add(1, Ordering::AcqRel);
            self.queue.clear();
        }
        true
    }

    pub fn start(&self, channel: Channel<InvokeResponseBody>) {
        let generation;
        {
            let _gate = lock_gate(&self.control);
            self.control.active.store(false, Ordering::Release);
            generation = self.control.generation.fetch_add(1, Ordering::AcqRel) + 1;
            self.queue.clear();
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
        self.queue.clear();
        self.queue.wake();
    }

    /// Number of preview frames discarded by the bounded pump queue.
    pub fn dropped_frames(&self) -> u64 {
        self.queue.dropped()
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

fn preview_loop(
    channel: Channel<InvokeResponseBody>,
    queue: Arc<PreviewQueue<QueuedPreviewFrame>>,
    control: Arc<PreviewControl>,
    expected_generation: u64,
) {
    let mut processor = PreviewProcessor::new();
    let mut last_sent: Option<Instant> = None;
    while let Some(queued) = queue.wait_pop(&control.generation, expected_generation) {
        if !is_current(&control, expected_generation, queued.pause_epoch) {
            if control.generation.load(Ordering::Acquire) != expected_generation {
                break;
            }
            continue;
        }
        let frame = &queued.frame;
        let bytes = match processor.encode_frame(frame) {
            Ok(bytes) => bytes.to_vec(),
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
        // Pace the completed encode against the previous delivery. Sleeping
        // before encoding added the full encode cost to every 33 ms interval.
        if let Some(last) = last_sent
            && let Some(remaining) = remaining_frame_delay(last, Instant::now())
        {
            std::thread::sleep(remaining);
        }
        if !is_current(&control, expected_generation, queued.pause_epoch) {
            if control.generation.load(Ordering::Acquire) != expected_generation {
                break;
            }
            continue;
        }
        if channel.send(InvokeResponseBody::Raw(bytes)).is_err() {
            break;
        }
        last_sent = Some(Instant::now());
    }
    let _gate = lock_gate(&control);
    if control.generation.load(Ordering::Acquire) == expected_generation {
        control.active.store(false, Ordering::Release);
    }
}

fn is_current(control: &PreviewControl, generation: u64, pause_epoch: u64) -> bool {
    let _gate = lock_gate(control);
    control.active.load(Ordering::Acquire)
        && !control.paused.load(Ordering::Acquire)
        && control.generation.load(Ordering::Acquire) == generation
        && control.pause_epoch.load(Ordering::Acquire) == pause_epoch
}

fn remaining_frame_delay(last_sent: Instant, now: Instant) -> Option<Duration> {
    MIN_FRAME_INTERVAL
        .checked_sub(now.saturating_duration_since(last_sent))
        .filter(|remaining| !remaining.is_zero())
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
