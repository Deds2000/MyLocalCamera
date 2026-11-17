use std::collections::VecDeque;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Condvar, Mutex};

pub const PREVIEW_QUEUE_CAPACITY: usize = 4;

pub struct PreviewQueue<T> {
    frames: Mutex<VecDeque<T>>,
    ready: Condvar,
    capacity: usize,
    dropped: AtomicU64,
}

impl<T> PreviewQueue<T> {
    pub fn new(capacity: usize) -> Self {
        let capacity = capacity.max(1);
        Self {
            frames: Mutex::new(VecDeque::with_capacity(capacity)),
            ready: Condvar::new(),
            capacity,
            dropped: AtomicU64::new(0),
        }
    }

    pub fn push(&self, frame: T) {
        let mut frames = self.lock();
        if frames.len() == self.capacity {
            frames.pop_front();
            self.dropped.fetch_add(1, Ordering::Relaxed);
        }
        frames.push_back(frame);
        drop(frames);
        // A generation restart can leave an obsolete waiter and a new pump
        // sharing this queue; wake all so the stale waiter cannot consume the
        // only notification while the current generation stays asleep.
        self.ready.notify_all();
    }

    pub(crate) fn wait_pop(&self, generation: &AtomicU64, expected_generation: u64) -> Option<T> {
        let mut frames = self.lock();
        while frames.is_empty() && generation.load(Ordering::Acquire) == expected_generation {
            frames = self
                .ready
                .wait(frames)
                .unwrap_or_else(|poison| poison.into_inner());
        }
        if generation.load(Ordering::Acquire) != expected_generation {
            return None;
        }
        frames.pop_front()
    }

    pub fn try_pop(&self) -> Option<T> {
        self.lock().pop_front()
    }

    pub fn clear(&self) {
        let mut frames = self.lock();
        let count = frames.len() as u64;
        frames.clear();
        self.dropped.fetch_add(count, Ordering::Relaxed);
    }

    pub(crate) fn wake(&self) {
        self.ready.notify_all();
    }

    pub fn len(&self) -> usize {
        self.lock().len()
    }

    pub fn is_empty(&self) -> bool {
        self.lock().is_empty()
    }

    pub fn dropped(&self) -> u64 {
        self.dropped.load(Ordering::Relaxed)
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, VecDeque<T>> {
        self.frames
            .lock()
            .unwrap_or_else(|poison| poison.into_inner())
    }
}
