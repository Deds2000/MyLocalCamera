use std::collections::VecDeque;
use std::sync::OnceLock;
use std::time::{Duration, Instant};

pub const DEFAULT_CAPACITY: usize = 18_000;
pub const DEFAULT_WINDOW: Duration = Duration::from_secs(10 * 60);

static MONOTONIC_ORIGIN: OnceLock<Instant> = OnceLock::new();

pub(crate) fn initialize_clock() {
    let _ = MONOTONIC_ORIGIN.get_or_init(Instant::now);
}

pub(crate) fn monotonic_micros(at: Instant) -> Option<u64> {
    let origin = *MONOTONIC_ORIGIN.get_or_init(Instant::now);
    at.checked_duration_since(origin)
        .map(|elapsed| elapsed.as_micros().min(u64::MAX as u128) as u64)
}

#[derive(Clone, Copy, Debug)]
pub struct FrameTimes {
    pub received: Instant,
    pub decoded: Instant,
    pub composed: Instant,
    pub jpeg_sent: Instant,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Deserialize, serde::Serialize)]
pub struct DurationMicros {
    pub p50: u64,
    pub p95: u64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, serde::Serialize)]
pub struct LatencyReport {
    pub receive_to_decode: Option<DurationMicros>,
    pub decode_to_compose: Option<DurationMicros>,
    pub receive_to_compose: Option<DurationMicros>,
    pub compose_to_send: Option<DurationMicros>,
    pub receive_to_send: Option<DurationMicros>,
    /// `None` means the retained sends do not span a positive time interval.
    pub fps: Option<f64>,
    /// Supplied by the caller; tracker never infers drops from missing/capacity.
    pub drops: u64,
    pub samples: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PushError {
    InvalidOrder,
}

/// Bounded monotonic timestamp window. Percentiles use nearest-rank: ceil(p*n), 1-indexed.
#[derive(Clone)]
pub struct LatencyTracker {
    samples: VecDeque<FrameTimes>,
    capacity: usize,
    window: Duration,
}

impl Default for LatencyTracker {
    fn default() -> Self {
        Self::new(DEFAULT_CAPACITY, DEFAULT_WINDOW)
    }
}

impl LatencyTracker {
    pub fn new(capacity: usize, window: Duration) -> Self {
        Self {
            samples: VecDeque::with_capacity(capacity),
            capacity,
            window,
        }
    }

    pub fn push(&mut self, times: FrameTimes) -> Result<(), PushError> {
        if !(times.received <= times.decoded
            && times.decoded <= times.composed
            && times.composed <= times.jpeg_sent)
        {
            return Err(PushError::InvalidOrder);
        }
        if self
            .samples
            .back()
            .is_some_and(|last| times.jpeg_sent < last.jpeg_sent)
        {
            return Err(PushError::InvalidOrder);
        }
        self.samples.push_back(times);
        while self.samples.len() > self.capacity {
            self.samples.pop_front();
        }
        self.prune(times.jpeg_sent);
        Ok(())
    }

    pub(crate) fn clear(&mut self) {
        self.samples.clear();
    }

    fn prune(&mut self, now: Instant) {
        while self
            .samples
            .front()
            .is_some_and(|s| now.duration_since(s.jpeg_sent) > self.window)
        {
            self.samples.pop_front();
        }
    }

    /// Calculate against the caller's monotonic `now`; drops are supplied by the caller.
    pub fn report(&mut self, now: Instant, drops: u64) -> LatencyReport {
        self.prune(now);
        let mut receive_decode = Vec::with_capacity(self.samples.len());
        let mut decode_compose = Vec::with_capacity(self.samples.len());
        let mut receive_compose = Vec::with_capacity(self.samples.len());
        let mut compose_send = Vec::with_capacity(self.samples.len());
        let mut total = Vec::with_capacity(self.samples.len());
        for s in &self.samples {
            receive_decode.push(micros(s.decoded.duration_since(s.received)));
            decode_compose.push(micros(s.composed.duration_since(s.decoded)));
            receive_compose.push(micros(s.composed.duration_since(s.received)));
            compose_send.push(micros(s.jpeg_sent.duration_since(s.composed)));
            total.push(micros(s.jpeg_sent.duration_since(s.received)));
        }
        let fps = self
            .samples
            .front()
            .zip(self.samples.back())
            .and_then(|(first, last)| {
                let span = last.jpeg_sent.duration_since(first.jpeg_sent).as_secs_f64();
                (span > 0.0).then(|| (self.samples.len() - 1) as f64 / span)
            });
        LatencyReport {
            receive_to_decode: percentiles(&mut receive_decode),
            decode_to_compose: percentiles(&mut decode_compose),
            receive_to_compose: percentiles(&mut receive_compose),
            compose_to_send: percentiles(&mut compose_send),
            receive_to_send: percentiles(&mut total),
            fps,
            drops,
            samples: self.samples.len(),
        }
    }
}

fn micros(duration: Duration) -> u64 {
    duration.as_micros().min(u64::MAX as u128) as u64
}

pub(crate) fn percentiles(values: &mut [u64]) -> Option<DurationMicros> {
    if values.is_empty() {
        return None;
    }
    values.sort_unstable();
    let nearest = |p: usize| values[(p * values.len()).div_ceil(100) - 1];
    Some(DurationMicros {
        p50: nearest(50),
        p95: nearest(95),
    })
}
