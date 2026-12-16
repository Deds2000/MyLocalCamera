use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

const MIN_INTERVAL: Duration = Duration::from_secs(1);

/// Um horário por stream (0..=2). Lógica pura: o "agora" entra por parâmetro.
pub(crate) struct KeyframeLimiter {
    last: Mutex<[Option<Instant>; 3]>,
    sent: AtomicU64,
    suppressed: AtomicU64,
}

impl KeyframeLimiter {
    pub(crate) const fn new() -> Self {
        Self {
            last: Mutex::new([None; 3]),
            sent: AtomicU64::new(0),
            suppressed: AtomicU64::new(0),
        }
    }

    pub(crate) fn try_acquire(&self, stream: u8, now: Instant) -> bool {
        let mut last = self.last.lock().unwrap_or_else(|p| p.into_inner());
        let slot = &mut last[usize::from(stream).min(2)];
        if slot.is_some_and(|previous| now.saturating_duration_since(previous) < MIN_INTERVAL) {
            self.suppressed.fetch_add(1, Ordering::Relaxed);
            return false;
        }
        *slot = Some(now);
        self.sent.fetch_add(1, Ordering::Relaxed);
        true
    }

    /// `(enviados, suprimidos)` desde o início do processo; usado no diagnóstico (F6-T09).
    #[allow(dead_code)] // ainda sem chamador: o diagnóstico que consome os contadores é o F6-T09.
    pub(crate) fn counts(&self) -> (u64, u64) {
        (self.sent.load(Ordering::Relaxed), self.suppressed.load(Ordering::Relaxed))
    }
}

pub(crate) static LIMITER: KeyframeLimiter = KeyframeLimiter::new();

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ut_6_11_one_per_second_per_stream() {
        let limiter = KeyframeLimiter::new();
        let start = Instant::now();
        assert!(limiter.try_acquire(1, start));
        assert!(!limiter.try_acquire(1, start + Duration::from_millis(300)));
        assert!(limiter.try_acquire(2, start + Duration::from_millis(300)));
        assert!(limiter.try_acquire(1, start + Duration::from_millis(1_000)));
        assert_eq!(limiter.counts(), (3, 1));
    }
}